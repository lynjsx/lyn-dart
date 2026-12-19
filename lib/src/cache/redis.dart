/// A Redis client in plain Dart (RESP2): one connection that its callers share, with or without TLS.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// What Redis answered instead of a value. Its text doesn't hold the command, which may have a password in it.
class RedisException implements Exception {
  final String message;
  const RedisException(this.message);

  @override
  String toString() => 'Redis: $message';
}

class RedisRespClient {
  final String host;
  final int port;
  final String? username;
  final String? password;
  final int dbIndex;

  /// Encrypts the connection. The certificate must be for [host], and one the system trusts or signed by [caFile].
  final bool tls;
  final String? caFile;

  Future<_Connection>? _open;

  RedisRespClient({
    this.host = '127.0.0.1',
    this.port = 6379,
    this.username,
    this.password,
    this.dbIndex = 0,
    this.tls = false,
    this.caFile,
  });

  /// `redis://:password@10.0.0.5:6379/2`, or `rediss://…` for an encrypted connection.
  factory RedisRespClient.url(String url, {String? caFile}) {
    // (nothing of the URL in the messages: it has the password)
    final u = Uri.tryParse(url.trim());
    if (u == null || (u.scheme != 'redis' && u.scheme != 'rediss') || u.host.isEmpty) {
      throw ArgumentError('A Redis URL looks like redis://:password@host:6379/0, or rediss://… for TLS');
    }
    final path = u.pathSegments.where((s) => s.isNotEmpty).toList();
    final db = path.isEmpty ? 0 : int.tryParse(path.join('/'));
    if (db == null || db < 0) throw ArgumentError('The path of a Redis URL is the number of the database');
    final colon = u.userInfo.indexOf(':');
    String? part(String s) => s.isEmpty ? null : Uri.decodeComponent(s);
    return RedisRespClient(
      host: u.host,
      port: u.hasPort ? u.port : 6379,
      username: colon < 0 ? null : part(u.userInfo.substring(0, colon)),
      password: part(colon < 0 ? u.userInfo : u.userInfo.substring(colon + 1)),
      dbIndex: db,
      tls: u.scheme == 'rediss',
      caFile: caFile,
    );
  }

  static Uint8List encodeCommand(List<String> args) {
    final out = BytesBuilder(copy: false)..add(utf8.encode('*${args.length}\r\n'));
    for (final a in args) {
      final bytes = utf8.encode(a);
      out
        ..add(utf8.encode('\$${bytes.length}\r\n'))
        ..add(bytes)
        ..add(const [13, 10]);
    }
    return out.takeBytes();
  }

  /// Sends a command, and completes with its answer: a String, an int, null or a List. An error of Redis is a
  /// [RedisException]; inside a list it is an element.
  Future<dynamic> command(List<String> args, {Duration timeout = const Duration(seconds: 5)}) async {
    final connection = await _connection(timeout);
    final answer = await connection.ask(args).timeout(timeout, onTimeout: () {
      // What comes later would be taken for the answer to the next command
      connection.close(const RedisException('no answer in time'));
      throw const RedisException('no answer in time');
    });
    if (answer is RedisException) throw answer;
    return answer;
  }

  Future<_Connection> _connection(Duration timeout) async {
    final open = _open;
    if (open != null) {
      final c = await open;
      if (!c.isClosed) return c;
      if (identical(_open, open)) _open = null;
      return _connection(timeout);
    }
    final next = _connect(timeout);
    _open = next;
    try {
      return await next;
    } catch (_) {
      if (identical(_open, next)) _open = null;
      rethrow;
    }
  }

  Future<_Connection> _connect(Duration timeout, {void Function(List<dynamic> push)? onPush, void Function()? onClosed}) async {
    final Socket socket;
    try {
      socket = tls
          ? await SecureSocket.connect(host, port, timeout: timeout, context: caFile == null ? null : (SecurityContext()..setTrustedCertificates(caFile!)))
          : await Socket.connect(host, port, timeout: timeout);
    } on TlsException catch (e) {
      throw RedisException('no encrypted connection to $host:$port: ${e.message}');
    } on SocketException catch (e) {
      throw RedisException('no connection to $host:$port: ${e.osError?.message ?? e.message}');
    }
    socket.setOption(SocketOption.tcpNoDelay, true);
    final c = _Connection(socket, onPush, onClosed);
    try {
      for (final hello in [
        if (password != null && password!.isNotEmpty) ['AUTH', if (username != null && username!.isNotEmpty) username!, password!],
        if (dbIndex > 0) ['SELECT', '$dbIndex'],
      ]) {
        final answer = await c.ask(hello).timeout(timeout, onTimeout: () => const RedisException('no answer in time'));
        if (answer is RedisException) throw answer;
      }
    } catch (e) {
      c.close(e is RedisException ? e : RedisException('$e'));
      rethrow;
    }
    return c;
  }

  /// Follows the channels that match [pattern] on a connection of its own, and connects again when that breaks.
  /// [onReady] runs each time the subscription stands; messages that come meanwhile wait for it.
  RedisSubscription subscribe(
    String pattern,
    void Function(String channel, String message) onMessage, {
    Future<void> Function()? onReady,
    void Function(Object error)? onError,
  }) {
    final sub = RedisSubscription._();
    unawaited(() async {
      var told = false;
      while (!sub._stopped) {
        final closed = Completer<void>();
        final waiting = <List<dynamic>>[];
        var ready = false;
        void deliver(List<dynamic> m) => onMessage('${m[2]}', '${m[3]}');
        try {
          final c = await _connect(const Duration(seconds: 5), onPush: (m) {
            if (m.length == 4 && m[0] == 'pmessage') ready ? deliver(m) : waiting.add(m);
          }, onClosed: () => closed.isCompleted ? null : closed.complete());
          sub._connection = c;
          if (sub._stopped) return c.close(const RedisException('closed'));
          c.send(['PSUBSCRIBE', pattern]);
          await c.subscribed.future.timeout(const Duration(seconds: 5));
          await onReady?.call();
          ready = true;
          waiting.forEach(deliver);
          told = false;
          // Quiet channels say nothing for hours: this finds out that the other side has gone
          final ping = Timer.periodic(const Duration(seconds: 30), (_) => c.ping());
          await closed.future;
          ping.cancel();
        } catch (e) {
          sub._connection?.close(const RedisException('closed'));
          if (!told && !sub._stopped) onError?.call(e);
          told = true;
        }
        if (!sub._stopped) await Future<void>.delayed(const Duration(seconds: 1));
      }
    }());
    return sub;
  }

  /// Ends the connection. The next command opens another.
  Future<void> close() async {
    final open = _open;
    _open = null;
    try {
      (await open)?.close(const RedisException('closed'));
    } on RedisException catch (_) {
      // it never opened
    }
  }
}

class RedisSubscription {
  RedisSubscription._();
  bool _stopped = false;
  _Connection? _connection;

  void cancel() {
    _stopped = true;
    _connection?.close(const RedisException('closed'));
  }
}

/// Answers come in the order of the commands, so commands don't wait for one another.
class _Connection {
  final Socket _socket;
  final Queue<Completer<dynamic>> _waiting = Queue();
  final void Function(List<dynamic> push)? _onPush;
  final void Function()? _onClosed;
  final Completer<void> subscribed = Completer();
  final _Parser _parser = _Parser();
  bool isClosed = false;
  bool _pinged = false;

  _Connection(this._socket, this._onPush, this._onClosed) {
    subscribed.future.ignore();
    _socket.listen(_read,
        onError: (Object e) => close(RedisException('the connection broke: $e')), onDone: () => close(const RedisException('the connection was closed')));
    _socket.done.ignore(); // (its errors come to the listener too)
  }

  void send(List<String> args) => _socket.add(RedisRespClient.encodeCommand(args));

  Future<dynamic> ask(List<String> args) {
    final c = Completer<dynamic>();
    if (isClosed) return Future.error(const RedisException('the connection was closed'));
    _waiting.add(c);
    send(args);
    return c.future;
  }

  /// For a subscription: closes it when the last ping got no answer.
  void ping() {
    if (_pinged) return close(const RedisException('no answer in time'));
    _pinged = true;
    send(['PING']);
  }

  void _read(Uint8List bytes) {
    _pinged = false;
    try {
      for (final value in _parser.add(bytes)) {
        if (_onPush != null && _waiting.isEmpty) {
          if (value is List && value.isNotEmpty) value[0] == 'psubscribe' ? _ready() : _onPush(value);
          if (value is RedisException) return close(value);
        } else if (_waiting.isNotEmpty) {
          _waiting.removeFirst().complete(value);
        }
      }
    } on FormatException catch (e) {
      close(RedisException(e.message));
    }
  }

  void _ready() => subscribed.isCompleted ? null : subscribed.complete();

  void close(RedisException why) {
    if (isClosed) return;
    isClosed = true;
    _socket.destroy();
    while (_waiting.isNotEmpty) {
      _waiting.removeFirst().completeError(why);
    }
    if (!subscribed.isCompleted) subscribed.completeError(why);
    _onClosed?.call();
  }
}

/// Puts answers together from the pieces that arrive.
class _Parser {
  static const int _maxBytes = 512 * 1024 * 1024; // (the most that a value of Redis can have)
  Uint8List _buf = Uint8List(0);
  int _pos = 0;

  /// The buffer ends before the answer does.
  static const _more = FormatException('more');

  List<dynamic> add(Uint8List bytes) {
    final rest = _buf.length - _pos;
    _buf = rest == 0 ? bytes : (Uint8List(rest + bytes.length)..setRange(0, rest, _buf, _pos)..setRange(rest, rest + bytes.length, bytes));
    _pos = 0;
    final out = <dynamic>[];
    while (_pos < _buf.length) {
      final start = _pos;
      try {
        out.add(_value(0));
      } on FormatException catch (e) {
        if (!identical(e, _more)) rethrow;
        _pos = start;
        break;
      }
    }
    return out;
  }

  String _line() {
    for (var i = _pos; i + 1 < _buf.length; i++) {
      if (_buf[i] == 13 && _buf[i + 1] == 10) {
        final line = utf8.decode(Uint8List.sublistView(_buf, _pos, i), allowMalformed: true);
        _pos = i + 2;
        return line;
      }
    }
    throw _more;
  }

  dynamic _value(int depth) {
    final line = _line();
    final text = line.isEmpty ? '' : line.substring(1);
    int number() => int.tryParse(text) ?? (throw const FormatException('an answer that is not one of Redis'));
    switch (line.isEmpty ? '' : line[0]) {
      case '+':
        return text;
      case '-':
        return RedisException(text);
      case ':':
        return number();
      case r'$':
        final length = number();
        if (length < 0) return null;
        if (length > _maxBytes) throw const FormatException('an answer that is too long');
        if (_buf.length < _pos + length + 2) throw _more;
        final value = utf8.decode(Uint8List.sublistView(_buf, _pos, _pos + length), allowMalformed: true);
        _pos += length + 2;
        return value;
      case '*':
        final count = number();
        if (count < 0) return null;
        if (depth > 8) throw const FormatException('an answer that is too deep');
        return [for (var i = 0; i < count; i++) _value(depth + 1)];
      default:
        throw const FormatException('an answer that is not one of Redis');
    }
  }
}
