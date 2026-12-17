/// Realtime `live()` Subscriptions Engine (H-19, finding #23, H-31):
/// - Deny-by-default channel authorization via `Live.channel(pattern, guard)`
/// - Max 32 channels per request; HTTP 400 on empty channel list; guards rechecked every poll
/// - Auto-tracking of DB reads during SSR (`Live.trackReads`) + table-write watching (`Live.watch`)
/// - Single-node memory/DB cursor store + ETag 304 + native SSE (`?stream=1`)
/// - Scale-out Redis (`RedisLiveTransport`) and Mercure (`MercureLiveTransport` via OutboundHttp)
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../db/db.dart';
import '../http/outbound.dart';
import '../http/request.dart';
import '../http/response.dart';
import '../runtime/lyn_base.dart';

typedef ChannelGuard = bool Function(String channel, Map<String, String> params, LynRequest? req);

class LiveEvent {
  final int id;
  final String channel;
  final dynamic payload;
  final DateTime at;

  const LiveEvent({
    required this.id,
    required this.channel,
    this.payload,
    required this.at,
  });

  Map<String, dynamic> toMap() => {
        'id': id,
        'channel': channel,
        'payload': payload,
        'at': at.toIso8601String(),
      };
}

abstract class LiveTransport {
  Future<void> publish(LiveEvent event);
  String? get hubUrl => null;
}

class RedisLiveTransport implements LiveTransport {
  final String host;
  final int port;
  final String? password;

  RedisLiveTransport({this.host = '127.0.0.1', this.port = 6379, this.password});

  @override
  String? get hubUrl => null;

  @override
  Future<void> publish(LiveEvent event) async {
    final sock = await Socket.connect(host, port, timeout: const Duration(seconds: 2));
    try {
      String encode(List<String> args) {
        final sb = StringBuffer('*${args.length}\r\n');
        for (final a in args) {
          final b = utf8.encode(a);
          sb.write('\$${b.length}\r\n$a\r\n');
        }
        return sb.toString();
      }
      if (password != null && password!.isNotEmpty) {
        sock.write(encode(['AUTH', password!]));
      }
      sock.write(encode(['PUBLISH', 'lyn:live:${event.channel}', jsonEncode(event.toMap())]));
      await sock.flush();
    } finally {
      sock.destroy();
    }
  }
}

class MercureLiveTransport implements LiveTransport {
  final String hubEndpoint;
  final String publisherJwt;

  MercureLiveTransport({required this.hubEndpoint, required this.publisherJwt});

  @override
  String? get hubUrl => hubEndpoint;

  @override
  Future<void> publish(LiveEvent event) async {
    final form = Uri(queryParameters: {
      'topic': 'lyn:${event.channel}',
      'data': jsonEncode(event.toMap()),
    }).query;
    await OutboundHttp.send(
      method: 'POST',
      url: hubEndpoint,
      headers: {
        'Authorization': 'Bearer $publisherJwt',
        'Content-Type': 'application/x-www-form-urlencoded',
      },
      body: utf8.encode(form),
    );
  }
}

class _ChannelRule {
  final String pattern;
  final RegExp regex;
  final List<String> paramNames;
  final ChannelGuard guard;

  _ChannelRule(this.pattern, this.regex, this.paramNames, this.guard);
}

class Live {
  static const int maxChannelsPerRequest = 32; // H-19
  static const int maxMemoryEvents = 2000;

  static final List<_ChannelRule> _rules = [];
  static final Set<String> _watchedTables = {};
  static final List<LiveEvent> _events = [];
  /// Starts at the time, so it goes on rising over restarts: pages that are open ask for what came after the one they know.
  static int _cursor = DateTime.now().millisecondsSinceEpoch;
  static LiveTransport? _transport;
  static final StreamController<LiveEvent> _streamController =
      StreamController<LiveEvent>.broadcast();

  /// Asked for each channel that a page polls, for events that another process caused.
  static void Function(String channel)? beforePoll;

  static final Object _trackZoneKey = Object();
  static bool _dbHooksWired = false;

  static void wireHooks() {
    LynRuntimeHooks.liveNotifyFn = (ch, [payload]) => publish(ch, payload);
    if (!_dbHooksWired) {
      _dbHooksWired = true;
      Db.onTableRead((table, [rowId]) {
        final tracked = Zone.current[_trackZoneKey] as Set<String>?;
        if (tracked == null) return;
        tracked.add('table:$table');
        if (rowId != null) tracked.add('table:$table:$rowId');
      });
      Db.onTableWrite((table, [rowId]) {
        if (!_watchedTables.contains(table) && !_watchedTables.contains('*')) return;
        // Finding #23: publish failures MUST never roll back / throw after DB commit
        try {
          publish('table:$table', {'table': table, if (rowId != null) 'id': rowId});
          if (rowId != null) {
            publish('table:$table:$rowId', {'table': table, 'id': rowId});
          }
        } catch (_) {}
      });
    }
  }

  /// Registers a channel pattern guard (e.g. `'orders'`, `'orders:{id}'`, `'table:tasks'`, `'job:*'`).
  /// Deny-by-default: any channel without a matching guard returning `true` is refused (H-19).
  static void channel(String pattern, ChannelGuard guard) {
    final names = <String>[];
    final buf = StringBuffer('^');
    var i = 0;
    while (i < pattern.length) {
      if (pattern[i] == '{') {
        final close = pattern.indexOf('}', i + 1);
        if (close > i) {
          names.add(pattern.substring(i + 1, close));
          buf.write('([^/:]+)');
          i = close + 1;
          continue;
        }
      } else if (pattern[i] == '*') {
        buf.write('.*');
        i++;
        continue;
      }
      buf.write(RegExp.escape(pattern[i]));
      i++;
    }
    buf.write(r'$');
    _rules.add(_ChannelRule(pattern, RegExp(buf.toString()), names, guard));
    if (pattern.startsWith('table:')) {
      final tbl = pattern.substring(6).split(':').first;
      if (tbl.isNotEmpty) _watchedTables.add(tbl);
    }
    wireHooks();
  }

  static void allow(String pattern, [bool Function(LynRequest? req)? guard]) {
    channel(pattern, (ch, params, req) => guard == null ? true : guard(req) == true);
  }

  static void watch(String table) {
    _watchedTables.add(table);
    wireHooks();
  }

  static void emit(String channel, [dynamic payload]) => publish(channel, payload);

  static void useRedis({String host = '127.0.0.1', int port = 6379, String? password}) {
    _transport = RedisLiveTransport(host: host, port: port, password: password);
  }

  static void useMercure({required String hubUrl, required String publisherJwt}) {
    _transport = MercureLiveTransport(hubEndpoint: hubUrl, publisherJwt: publisherJwt);
  }

  static void useTransport(LiveTransport? transport) => _transport = transport;

  static int latestCursor() => _cursor;

  /// Runs [loader] while recording all DB tables & row IDs queried during SSR.
  static (T, List<String>) trackReads<T>(T Function() loader) {
    wireHooks();
    final tracked = <String>{};
    final result = runZoned(loader, zoneValues: {_trackZoneKey: tracked});
    return (result, tracked.toList()..sort());
  }

  /// Authorizes [channelName] against registered guards (fail-closed — H-19).
  static bool canSubscribe(String channelName, [LynRequest? req]) {
    for (final r in _rules) {
      final m = r.regex.firstMatch(channelName);
      if (m == null) continue;
      final params = <String, String>{};
      for (var i = 0; i < r.paramNames.length; i++) {
        params[r.paramNames[i]] = m.group(i + 1) ?? '';
      }
      if (r.guard(channelName, params, req) == true) return true;
    }
    return false;
  }

  static LiveEvent publish(String channelName, [dynamic payload]) {
    final ev = LiveEvent(
      id: ++_cursor,
      channel: channelName,
      payload: payload,
      at: DateTime.now().toUtc(),
    );
    _events.add(ev);
    if (_events.length > maxMemoryEvents) {
      _events.removeRange(0, _events.length - maxMemoryEvents);
    }
    if (!_streamController.isClosed) {
      _streamController.add(ev);
    }
    if (_transport != null) {
      // Fire-and-forget; never throw into caller if external hub is down (finding #23)
      unawaited(Future(() => _transport!.publish(ev)).catchError((_) {}));
    }
    return ev;
  }

  static List<LiveEvent> since(List<String> channels, int sinceCursor) {
    final wanted = channels.toSet();
    return _events
        .where((e) => e.id > sinceCursor && wanted.contains(e.channel))
        .toList();
  }

  /// Handles `/_lyn/live` HTTP poll (with ETag 304) and SSE stream (`?stream=1`).
  static LynResponse handleRequest(LynRequest request) {
    final rawChannels = request.query['channels'] ?? '';
    final channels = rawChannels
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList();

    if (channels.isEmpty) {
      return LynResponse.json({'error': 'Missing channels query parameter'}, status: 400);
    }
    if (channels.length > maxChannelsPerRequest) {
      return LynResponse.json(
        {'error': 'At most $maxChannelsPerRequest live channels allowed per request'},
        status: 400,
      );
    }

    // H-19: Deny-by-default authorization checked on EVERY poll and SSE connect
    for (final ch in channels) {
      if (!canSubscribe(ch, request)) {
        return LynResponse.json(
          {'error': 'Forbidden channel "$ch"'},
          status: 403,
        );
      }
    }

    final sinceCursor = int.tryParse(request.query['since'] ?? '0') ?? 0;

    // Native Server-Sent Events stream (`?stream=1`)
    if (request.query['stream'] == '1') {
      final wanted = channels.toSet();
      final ctrl = StreamController<String>();
      // Flush backlog first
      for (final ev in since(channels, sinceCursor)) {
        ctrl.add('id: ${ev.id}\ndata: ${jsonEncode(ev.toMap())}\n\n');
      }
      final sub = _streamController.stream.listen((ev) {
        if (wanted.contains(ev.channel) && !ctrl.isClosed) {
          ctrl.add('id: ${ev.id}\ndata: ${jsonEncode(ev.toMap())}\n\n');
        }
      });
      ctrl.onCancel = () => sub.cancel();
      return LynResponse.sse(ctrl.stream);
    }

    channels.forEach(beforePoll ?? (_) {});
    final events = since(channels, sinceCursor);
    final etag = 'W/"live-$_cursor"';
    final ifNoneMatch = request.header('if-none-match');
    if (events.isEmpty && ifNoneMatch != null && ifNoneMatch.trim() == etag) {
      return LynResponse(status: 304, headers: {'ETag': etag, 'Cache-Control': 'no-store'});
    }

    return LynResponse.json(
      {
        'cursor': _cursor,
        'events': events.map((e) => e.toMap()).toList(),
        if (_transport?.hubUrl != null) 'hub': _transport!.hubUrl,
      },
      headers: {'ETag': etag, 'Cache-Control': 'no-store'},
    );
  }

  static int prune(int olderThanSeconds) {
    final cutoff = DateTime.now().toUtc().subtract(Duration(seconds: olderThanSeconds));
    final before = _events.length;
    _events.removeWhere((e) => e.at.isBefore(cutoff));
    return before - _events.length;
  }

  static void reset() {
    _rules.clear();
    _watchedTables.clear();
    _events.clear();
    _cursor = DateTime.now().millisecondsSinceEpoch;
    _transport = null;
  }
}
