/// Realtime `live()` Subscriptions Engine (H-19, finding #23, H-31):
/// - Deny-by-default channel authorization via `Live.channel(pattern, guard)`
/// - Max 32 channels per request; HTTP 400 on empty channel list; guards rechecked every poll
/// - Auto-tracking of DB reads during SSR (`Live.trackReads`) + table-write watching (`Live.watch`)
/// - Cursor store in memory + ETag 304 + native SSE (`?stream=1`), which pages use after `Live.push()`
/// - Events for every process of the app through Redis (`Live.useRedis`), or to a hub with Mercure (`Live.useMercure`)
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' show max;
import '../auth/session.dart';
import '../cache/redis.dart';
import '../core/error_log.dart';
import '../core/json_util.dart';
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

/// Carries events between the processes of an app. Redis gives each its id, so that a page may ask any process for what came
/// after the last one it knows, and keeps the newest 2000 for a process that starts or lost its connection.
class RedisLiveTransport implements LiveTransport {
  final RedisRespClient client;

  /// Before the names of the channels and keys; another one for each app that shares the Redis.
  final String prefix;
  RedisSubscription? _subscription;

  RedisLiveTransport({String host = '127.0.0.1', int port = 6379, String? password, RedisRespClient? client, this.prefix = 'lyn:live:'})
      : client = client ?? RedisRespClient(host: host, port: port, password: password);

  @override
  String? get hubUrl => null;

  // The id, the list and the message in one step: no process hears of 6 before 5. An id is at least the time, so that it goes
  // on rising when Redis lost its data.
  static const script = """
local id = math.max(tonumber(redis.call('GET', KEYS[1]) or '0') + 1, tonumber(ARGV[1]))
local text = string.format('%.0f', id)
local event = '{"id":' .. text .. ',' .. ARGV[3]
redis.call('SET', KEYS[1], text)
redis.call('RPUSH', KEYS[2], event)
redis.call('LTRIM', KEYS[2], -tonumber(ARGV[4]), -1)
redis.call('EXPIRE', KEYS[2], 86400)
redis.call('PUBLISH', ARGV[2], event)
return text
""";

  @override
  Future<void> publish(LiveEvent event) async {
    final rest = LynJson.encode(event.toMap()..remove('id')).substring(1);
    await client.command([
      'EVAL', script, '2', '{$prefix}id', '{$prefix}events', //
      '${DateTime.now().millisecondsSinceEpoch}', '$prefix${event.channel}', rest, '${Live.maxMemoryEvents}',
    ]);
  }

  static LiveEvent _read(String text) {
    final m = jsonDecode(text) as Map<String, dynamic>;
    return LiveEvent(id: m['id'] as int, channel: m['channel'] as String, payload: m['payload'], at: DateTime.parse(m['at'] as String));
  }

  /// The newest [limit] events that Redis keeps, of every process, oldest first.
  Future<List<LiveEvent>> recent(int limit) async =>
      [for (final text in await client.command(['LRANGE', '{$prefix}events', '-$limit', '-1']) as List) _read('$text')];

  void _listen(void Function(LiveEvent event, {required bool old}) onEvent) {
    var last = 0;
    var first = true;
    void take(String text, {bool old = false}) {
      try {
        final event = _read(text);
        if (event.id <= last) return;
        last = event.id;
        onEvent(event, old: old);
      } catch (e) {
        ErrorLog.report('A live event of Redis', e);
      }
    }

    final like = prefix.replaceAllMapped(RegExp(r'[\\*?\[\]]'), (m) => '\\${m[0]}');
    _subscription = client.subscribe('$like*', (_, text) => take(text), onReady: () async {
      for (final text in await client.command(['LRANGE', '{$prefix}events', '0', '-1']) as List) {
        take('$text', old: first);
      }
      first = false;
    }, onError: (e) => ErrorLog.report('Live events of other processes', e));
  }

  void close() {
    _subscription?.cancel();
    unawaited(client.close());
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

  /// The newest event of each channel that has none in [_events] any more: a busy channel must not hide that a quiet one changed.
  static final Map<String, LiveEvent> _older = {};

  /// Starts at the time, so it goes on rising over restarts: pages that are open ask for what came after the one they know.
  static int _cursor = DateTime.now().millisecondsSinceEpoch;
  static LiveTransport? _transport;
  static final Set<Future<void>> _sending = {};
  static bool _isDown = false;

  static bool _pushes = false;
  static int _maxStreams = 500;
  static int _streams = 0;

  /// A pushed answer ends after this time. The page opens the next one, which reads the session and asks the rules anew.
  static Duration streamLasts = const Duration(seconds: 60);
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

  /// Pages hear at once, over a connection that stays open, instead of asking every few seconds. The page that comes when
  /// [maxConnections] are open goes on asking.
  static void push({int maxConnections = 500}) {
    _pushes = maxConnections > 0;
    _maxStreams = maxConnections;
  }

  /// The names and patterns given to [channel] and [allow], in that order, each once.
  static List<String> get channels => {for (final r in _rules) r.pattern}.toList();

  /// Whether [name] stands for many channels: it has `*` or `{id}` in it.
  static bool isPattern(String name) => RegExp(r'\*|\{[^}]*\}').hasMatch(name);

  /// Whether a rule is there for [channelName], whatever it says about a visitor.
  static bool isRegistered(String channelName) => _rules.any((r) => r.regex.hasMatch(channelName));

  /// Which channels a pattern (or a name) stands for.
  static bool Function(String channelName) matcher(String pattern) {
    final rule = _rules.where((r) => r.pattern == pattern).firstOrNull;
    return rule == null ? (name) => name == pattern : rule.regex.hasMatch;
  }

  /// How often each channel is followed by a connection of this process that is open.
  static final Map<String, int> _followed = {};
  static Map<String, int> get followed => Map.unmodifiable(_followed);

  /// The newest [limit] events that are kept, oldest first: Redis has those of every process, else they are in memory.
  static Future<List<LiveEvent>> recent(int limit) async {
    final transport = _transport;
    if (transport is RedisLiveTransport) return transport.recent(limit);
    return _events.sublist(max(0, _events.length - limit));
  }

  static LiveTransport? get transport => _transport;

  /// How many pages have a connection open.
  static int get connections => _streams;

  /// Events reach the pages of every process that uses the same Redis and [prefix]: the replicas of the app, its services
  /// and `lynd queue:work`. While Redis can't be reached, those of this process get theirs.
  static void useRedis({String? url, String host = '127.0.0.1', int port = 6379, String? password, String? caFile, RedisRespClient? client, String prefix = 'lyn:live:'}) {
    useTransport(RedisLiveTransport(
      client: client ?? (url != null ? RedisRespClient.url(url, caFile: caFile) : RedisRespClient(host: host, port: port, password: password)),
      prefix: prefix,
    ));
  }

  /// Completes when the events that were published are on their way to the other processes.
  static Future<void> flush() async {
    while (_sending.isNotEmpty) {
      await Future.wait(_sending.toList());
    }
  }

  static void useMercure({required String hubUrl, required String publisherJwt}) {
    useTransport(MercureLiveTransport(hubEndpoint: hubUrl, publisherJwt: publisherJwt));
  }

  static void useTransport(LiveTransport? transport) {
    final before = _transport;
    if (before is RedisLiveTransport) before.close();
    _transport = transport;
    _isDown = false;
    if (transport is! RedisLiveTransport) return;
    transport._listen((ev, {required old}) {
      if (!identical(_transport, transport)) return;
      // What was published here while Redis was away may have a higher id, and pages know it already
      if (ev.id <= _cursor && !old) return _keep(LiveEvent(id: _cursor + 1, channel: ev.channel, payload: ev.payload, at: ev.at));
      _keep(ev);
    });
  }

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

  /// [publish] for who wants to know whether it worked: completes when the event is at the other processes, or fails. A hub
  /// (Mercure) gets it in the background.
  static Future<void> publishNow(String channelName, [dynamic payload]) async {
    final transport = _transport;
    if (transport == null || transport is MercureLiveTransport) {
      publish(channelName, payload);
      return;
    }
    final now = DateTime.now();
    final ev = LiveEvent(id: max(_cursor + 1, now.millisecondsSinceEpoch), channel: channelName, payload: payload, at: now.toUtc());
    await transport.publish(ev);
    if (transport is RedisLiveTransport) return;
    // Others may have come while the hub took this one: a page that has read them asks for what is after them
    _keep(ev.id > _cursor ? ev : LiveEvent(id: _cursor + 1, channel: ev.channel, payload: ev.payload, at: ev.at));
  }

  static LiveEvent publish(String channelName, [dynamic payload]) {
    final now = DateTime.now();
    final ev = LiveEvent(
      id: max(_cursor + 1, now.millisecondsSinceEpoch),
      channel: channelName,
      payload: payload,
      at: now.toUtc(),
    );
    final transport = _transport;
    final shared = transport is RedisLiveTransport;
    if (!shared) _keep(ev); // (Redis sends it back, with the id it has for everybody)
    if (transport != null) {
      // Never throws into the caller when the hub is down (finding #23)
      late final Future<void> sent;
      sent = Future(() => transport.publish(ev)).then((_) {
        _isDown = false;
      }, onError: (Object e, StackTrace st) {
        if (!_isDown) ErrorLog.report('Sending live events', e, st);
        _isDown = true;
        if (shared) _keep(LiveEvent(id: max(_cursor + 1, ev.id), channel: ev.channel, payload: ev.payload, at: ev.at));
      }).whenComplete(() => _sending.remove(sent));
      _sending.add(sent);
    }
    return ev;
  }

  static void _keep(LiveEvent ev) {
    if (ev.id > _cursor) _cursor = ev.id;
    _events.add(ev);
    if (_events.length > maxMemoryEvents) {
      final end = _events.length - maxMemoryEvents;
      for (final e in _events.take(end)) {
        _older
          ..remove(e.channel) // (so that the map is in the order of the events)
          ..[e.channel] = e;
        if (_older.length > maxMemoryEvents) _older.remove(_older.keys.first);
      }
      _events.removeRange(0, end);
    }
    _streamController.add(ev);
  }

  /// What happened on [channels] after [sinceCursor]: of the newest [maxMemoryEvents] events all, before them the last one of a
  /// channel.
  static List<LiveEvent> since(List<String> channels, int sinceCursor) {
    final wanted = channels.toSet();
    final kept = _events.where((e) => e.id > sinceCursor && wanted.contains(e.channel)).toList();
    final heard = {for (final e in kept) e.channel};
    final older = [
      for (final channel in wanted)
        if (_older[channel] case final e? when e.id > sinceCursor && !heard.contains(channel)) e,
    ]..sort((a, b) => a.id.compareTo(b.id));
    return [...older, ...kept];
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

    final hasRoom = _streams < _maxStreams;
    if (request.query['stream'] == '1') {
      if (!hasRoom) return LynResponse.json({'error': 'Too many live connections'}, status: 503, headers: {'Retry-After': '10'});
      return LynResponse.sse(_stream(request, channels, sinceCursor));
    }

    channels.forEach(beforePoll ?? (_) {});
    final events = since(channels, sinceCursor);
    final etag = 'W/"live-$_cursor"';
    final ifNoneMatch = request.header('if-none-match');
    final push = _pushes && hasRoom;
    if (!push && events.isEmpty && ifNoneMatch != null && ifNoneMatch.trim() == etag) {
      return LynResponse(status: 304, headers: {'ETag': etag, 'Cache-Control': 'no-store'});
    }

    return LynResponse.json(
      {
        'cursor': _cursor,
        'events': events.map((e) => e.toMap()).toList(),
        if (_transport?.hubUrl != null) 'hub': _transport!.hubUrl,
        if (push) 'hubUrl': '/_lyn/live?channels=${Uri.encodeQueryComponent(channels.join(','))}&since=$_cursor&stream=1',
      },
      headers: {'ETag': etag, 'Cache-Control': 'no-store'},
    );
  }

  /// The events of [channels] as they come. Before each, the session is read and the rules are asked again: who signed out,
  /// or lost a right, hears nothing more.
  static Stream<String> _stream(LynRequest request, List<String> channels, int cursor) {
    late final StreamController<String> out;
    StreamSubscription<LiveEvent>? events;
    Timer? end, look;
    var isOpen = false, isBusy = false, again = false;

    void close() {
      if (!isOpen) return;
      isOpen = false;
      _streams--;
      for (final c in channels) {
        final left = (_followed[c] ?? 0) - 1;
        left > 0 ? _followed[c] = left : _followed.remove(c);
      }
      events?.cancel();
      end?.cancel();
      look?.cancel();
      out.close();
    }

    Future<void> send() async {
      again = true;
      if (isBusy) return;
      isBusy = true;
      try {
        while (again && isOpen) {
          again = false;
          final news = since(channels, cursor);
          if (news.isEmpty) continue;
          if (!await Session.refresh() || !channels.every((c) => canSubscribe(c, request))) return close();
          if (!isOpen) return;
          cursor = news.last.id;
          out.add([for (final ev in news) 'id: ${ev.id}\ndata: ${LynJson.encode(ev.toMap())}\n\n'].join());
        }
      } catch (e, st) {
        ErrorLog.report('Pushing live events', e, st);
        close();
      } finally {
        isBusy = false;
      }
    }

    void open() {
      if (_streams >= _maxStreams) return unawaited(out.close());
      isOpen = true;
      _streams++;
      for (final c in channels) {
        _followed[c] = (_followed[c] ?? 0) + 1;
      }
      events = _streamController.stream.listen((ev) {
        if (channels.contains(ev.channel)) send();
      });
      end = Timer(streamLasts, close);
      final ask = beforePoll;
      if (ask != null) look = Timer.periodic(const Duration(seconds: 1), (_) => channels.forEach(ask));
      send();
    }

    // (what listens is outside of the request, and its session)
    out = StreamController<String>(onListen: Zone.current.bindCallback(open), onCancel: close);
    return out.stream;
  }

  static int prune(int olderThanSeconds) {
    final cutoff = DateTime.now().toUtc().subtract(Duration(seconds: olderThanSeconds));
    final before = _events.length;
    _events.removeWhere((e) => e.at.isBefore(cutoff));
    _older.removeWhere((_, e) => e.at.isBefore(cutoff));
    return before - _events.length;
  }

  static void reset() {
    _rules.clear();
    _watchedTables.clear();
    _events.clear();
    _older.clear();
    _cursor = DateTime.now().millisecondsSinceEpoch;
    useTransport(null);
    push(maxConnections: 500);
    _pushes = false;
  }
}
