/// Hardened Session store with Secure-in-production cookies (H-11), CSRF protection,
/// ID/token rotation on login, server-side invalidation on logout, and flash storage.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../config/env.dart';
import '../core/crypto.dart';
import '../core/error_log.dart';
import '../db/db.dart';
import '../http/request.dart';
import '../http/response.dart';
import 'session_stores.dart';

export 'session_stores.dart';

class SessionData {
  String id;
  final Map<String, dynamic> data;
  DateTime lastAccess;
  bool dirty = false;
  bool destroyed = false;

  /// With a [SessionStore]: the keys this request changed, and ids it had before, which end with it.
  final Set<String> _changed = {};
  final List<String> _ended = [];

  /// Whether the store has it under its present id.
  bool _stored = false;

  SessionData(this.id, this.data) : lastAccess = DateTime.now().toUtc();
}

class Session {
  static const String cookieName = 'lyn_session';
  static const String _csrfKey = '_lyn_csrf';
  static const String _flashKey = '_lyn_flash';
  static const String _flashOldKey = '_lyn_flash_old';
  static final Object _zoneKey = Object();

  static final Map<String, SessionData> _store = {};
  static int maxLifetimeSeconds = 7200; // 2 hours
  static Directory? _directory;

  /// V-09: hard cap on resident sessions. Every anonymous SSR page load mints a
  /// CSRF-only session, so a flood of cookie-less `GET /` requests would
  /// otherwise grow `_store` (and the session directory) without bound. We
  /// sweep expired sessions at runtime (not only at startup) and evict the
  /// oldest-inserted once over the cap (disk-persisted ones remain reloadable).
  static int maxSessions = 50000;
  static int _lastSweepMs = 0;

  static void _sweepAndCap() {
    final cutoff =
        DateTime.now().toUtc().subtract(Duration(seconds: maxLifetimeSeconds));
    // Cheap, every call (as the old _pruneExpired did).
    _store.removeWhere((_, s) => s.lastAccess.isBefore(cutoff));
    // Disk scan is throttled to at most once per 30s.
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    if (nowMs - _lastSweepMs >= 30000) {
      _lastSweepMs = nowMs;
      final dir = _directory;
      if (dir != null && dir.existsSync()) {
        for (final f in dir.listSync().whereType<File>()) {
          if (f.path.endsWith('.session') &&
              f.lastModifiedSync().isBefore(cutoff)) {
            try {
              f.deleteSync();
            } catch (_) {}
          }
        }
      }
    }
    // Hard cap: evict oldest-inserted once over the limit.
    while (_store.length > maxSessions && _store.isNotEmpty) {
      _store.remove(_store.keys.first);
    }
  }
  static SessionStore? _shared;
  static const String _atKey = '_lyn_at';

  /// Keeps sessions where every process of the app finds them: `Session.use(DatabaseSessions())`, or
  /// `Session.use(RedisSessions(...))`. Null is the memory of this process. Values must be ones that JSON can hold.
  static void use(SessionStore? store) {
    _shared = store;
    if (store == null) _directory = null;
    _isChosen = true;
    _store.clear();
  }

  static bool _isChosen = false;

  /// For an app whose bootstrap file chose nothing: its database, so that a restart doesn't sign everybody out.
  static void useDefault() {
    if (!_isChosen && Db.hasConnection) _shared = DatabaseSessions();
  }

  /// Keeps sessions in files under [path] as well, so they outlive the process. They are still one process's: it reads a file
  /// only for a session it doesn't know. Values that JSON can't hold are kept in memory only. Null turns it off.
  static void useDirectory(String? path) {
    _isChosen = path != null;
    _shared = null;
    _directory = path == null ? null : Directory(path);
    final dir = _directory;
    if (dir == null) return;
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
      if (!Platform.isWindows) Process.runSync('chmod', ['700', dir.path]);
    }
    final cutoff = DateTime.now().subtract(Duration(seconds: maxLifetimeSeconds));
    for (final f in dir.listSync().whereType<File>()) {
      if (f.path.endsWith('.session') && f.lastModifiedSync().isBefore(cutoff)) f.deleteSync();
    }
  }

  // (the name doesn't give the id away)
  static File? _file(String id) => _directory == null ? null : File('${_directory!.path}/${sha256Hex(id)}.session');

  static void _save(SessionData sess) {
    final file = _file(sess.id);
    if (file == null) return;
    final tmp = File('${file.path}.${randomHex(4)}')..writeAsStringSync(jsonEncode(_plain(sess.data)), flush: true);
    tmp.renameSync(file.path);
  }

  /// What JSON can hold of [data]. The rest is there for this request, or in memory, only.
  static Map<String, dynamic> _plain(Map<String, dynamic> data) {
    final out = <String, dynamic>{};
    data.forEach((key, value) {
      try {
        out[key] = jsonDecode(jsonEncode(value));
      } on JsonUnsupportedObjectError {
        // left out
      }
    });
    return out;
  }

  static SessionData? _load(String id) {
    final file = _file(id);
    if (file == null || !file.existsSync()) return null;
    if (DateTime.now().difference(file.lastModifiedSync()).inSeconds > maxLifetimeSeconds) {
      file.deleteSync();
      return null;
    }
    try {
      return _store[id] = SessionData(id, jsonDecode(file.readAsStringSync()) as Map<String, dynamic>);
    } on FormatException {
      return null;
    }
  }

  static void _remove(String id) {
    _store.remove(id);
    final file = _file(id);
    if (file != null && file.existsSync()) file.deleteSync();
  }

  static SessionData? _fallback;

  static SessionData get current =>
      (Zone.current[_zoneKey] as SessionData?) ??
      (_fallback ??= _createNew());

  static Future<LynResponse> withSession(
    LynRequest request,
    Future<LynResponse> Function() fn,
  ) =>
      runForRequest(request, fn);

  /// Loads or creates the session for [request], runs [fn], and attaches the Set-Cookie header.
  static Future<LynResponse> runForRequest(
    LynRequest request,
    Future<LynResponse> Function() fn,
  ) async {
    final shared = _shared;
    if (shared != null) return _runShared(shared, request, fn);
    _sweepAndCap();
    final rawId = request.cookie(cookieName);
    SessionData? existing;
    if (rawId != null && _validId(rawId)) {
      existing = _store[rawId] ?? _load(rawId);
      if (existing != null) {
        existing.lastAccess = DateTime.now().toUtc();
      }
    }
    final isNew = existing == null;
    final sess = existing ?? _createNew();

    _ageFlash(sess);

    final response = await runZoned(fn, zoneValues: {_zoneKey: sess});

    if (sess.destroyed) {
      _remove(sess.id);
      return response.withCookie(_cookie('', 0, request));
    }

    // A new session with nothing but the token of the page in it isn't worth one in an answer that caches may share: they
    // would hand out its cookie to everybody
    final cacheable = RegExp(r'\bpublic\b|\bs-maxage\b', caseSensitive: false)
        .hasMatch(response.header('cache-control') ?? '');
    if (isNew && cacheable && sess.data.keys.every((k) => k == _csrfKey)) {
      _store.remove(sess.id);
      return response;
    }
    if (sess.dirty || !isNew) {
      _store[sess.id] = sess;
      if (sess.dirty) {
        _save(sess);
        sess.dirty = false;
        return (cacheable ? response.withHeader('Cache-Control', 'private, no-cache') : response).withCookie(_cookie(sess.id, maxLifetimeSeconds, request));
      }
    }
    return response;
  }

  static LynCookie _cookie(String value, int maxAge, LynRequest request) =>
      LynCookie(name: cookieName, value: value, maxAge: maxAge, httpOnly: true, secure: _shouldBeSecure(request), sameSite: 'Lax');

  /// What was flashed before this request is there in it, and gone after it. Says whether there was something.
  static bool _ageFlash(SessionData sess) {
    final had = sess.data.containsKey(_flashKey) || sess.data.containsKey(_flashOldKey);
    final fresh = sess.data.remove(_flashKey);
    sess.data.remove(_flashOldKey);
    if (fresh is Map) sess.data[_flashOldKey] = Map<String, dynamic>.from(fresh);
    return had;
  }

  /// [runForRequest] with a store: each request has a copy of the session, and gives back only the keys it changed, so two
  /// requests at once don't undo one another.
  static Future<LynResponse> _runShared(SessionStore store, LynRequest request, Future<LynResponse> Function() fn) async {
    final rawId = request.cookie(cookieName);
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var sess = _createNew();
    if (rawId != null && _validId(rawId)) {
      try {
        final data = await store.load(sha256Hex(rawId));
        if (data != null) sess = SessionData(rawId, data).._stored = true;
      } catch (e, st) {
        // Not a new session: its cookie would sign the visitor out for good. They are a guest until the store answers again
        ErrorLog.report('Reading a session', e, st);
        return runZoned(fn, zoneValues: {_zoneKey: sess});
      }
    }
    if (_ageFlash(sess)) sess._changed.addAll([_flashKey, _flashOldKey]);

    final response = await runZoned(fn, zoneValues: {_zoneKey: sess});

    final cacheable = RegExp(r'\bpublic\b|\bs-maxage\b', caseSensitive: false)
        .hasMatch(response.header('cache-control') ?? '');
    try {
      for (final old in sess._ended) {
        await store.delete(sha256Hex(old));
      }
      if (sess.destroyed) return response.withCookie(_cookie('', 0, request));
      // A cache that visitors share would hand out the cookie to everybody
      if (!sess._stored && cacheable && sess.data.keys.every((k) => k == _csrfKey)) return response;
      // The session goes on with its use, and so does the browser's cookie: written now and then, not at every request
      final old = sess._stored && now - ((sess.data[_atKey] as num?) ?? 0) > maxLifetimeSeconds ~/ 12 && !cacheable;
      if (!sess.dirty && sess._changed.isEmpty && !old) return response;
      sess.data[_atKey] = now;
      final plain = _plain(sess.data);
      if (sess._stored) {
        final kept = await store.change(sha256Hex(sess.id), (there) {
          for (final key in {...sess._changed, _atKey}) {
            plain.containsKey(key) ? there[key] = plain[key] : there.remove(key);
          }
        }, maxLifetimeSeconds);
        if (kept == null) return response; // (signed out meanwhile: it stays so)
      } else {
        await store.create(sha256Hex(sess.id), plain, maxLifetimeSeconds);
      }
    } catch (e, st) {
      ErrorLog.report('Saving a session', e, st);
      // Somebody who signed out must not stay signed in without knowing
      if (sess.destroyed || sess._ended.isNotEmpty) rethrow;
      return response;
    }
    return (cacheable ? response.withHeader('Cache-Control', 'private, no-cache') : response).withCookie(_cookie(sess.id, maxLifetimeSeconds, request));
  }

  /// For an answer that lasts: reads the session again, and says whether it is still one.
  static Future<bool> refresh() async {
    final sess = current;
    if (sess.destroyed) return false;
    final store = _shared;
    if (store == null || !sess._stored) return true;
    final data = await store.load(sha256Hex(sess.id));
    if (data == null || sess.destroyed) return false;
    for (final key in {...sess.data.keys, ...data.keys}) {
      if (sess._changed.contains(key)) continue;
      data.containsKey(key) ? sess.data[key] = data[key] : sess.data.remove(key);
    }
    return true;
  }

  static void _touched(String key) {
    current.dirty = true;
    current._changed.add(key);
    if (_shared == null && !current.destroyed) _store[current.id] = current;
  }

  /// H-11: Secure cookie is ALWAYS true in production unless SESSION_SECURE_COOKIE=false.
  static bool _shouldBeSecure(LynRequest req) {
    final override = Env.get('SESSION_SECURE_COOKIE')?.trim().toLowerCase();
    if (override == 'false' || override == '0') return false;
    if (override == 'true' || override == '1') return true;
    if (Env.isProduction()) return true;
    return req.isHttps;
  }

  static SessionData _createNew() {
    final id = randomHex(24);
    return SessionData(id, <String, dynamic>{});
  }

  static bool _validId(String id) =>
      id.length >= 32 && id.length <= 128 && RegExp(r'^[a-fA-F0-9]+$').hasMatch(id);

  static String get id => current.id;

  static dynamic get(String key, [dynamic defaultValue]) =>
      current.data.containsKey(key) ? current.data[key] : defaultValue;

  static void put(String key, dynamic value) {
    current.data[key] = value;
    _touched(key);
  }

  static void set(String key, dynamic value) => put(key, value);

  static void forget(String key) {
    current.data.remove(key);
    _touched(key);
  }

  static void remove(String key) => forget(key);

  static bool has(String key) => current.data.containsKey(key);

  static void flash(String key, dynamic value) {
    final map = (current.data[_flashKey] as Map<String, dynamic>?) ??
        <String, dynamic>{};
    map[key] = value;
    current.data[_flashKey] = map;
    _touched(_flashKey);
  }

  static dynamic getFlash(String key, [dynamic defaultValue]) {
    final old = current.data[_flashOldKey] as Map<String, dynamic>?;
    if (old != null && old.containsKey(key)) return old[key];
    final cur = current.data[_flashKey] as Map<String, dynamic>?;
    if (cur != null && cur.containsKey(key)) return cur[key];
    return defaultValue;
  }

  static String csrfToken() {
    var tok = current.data[_csrfKey] as String?;
    if (tok == null || tok.isEmpty) {
      tok = randomHex(32);
      current.data[_csrfKey] = tok;
      _touched(_csrfKey);
    }
    return tok;
  }

  static bool verifyCsrf(String? candidate) {
    if (candidate == null || candidate.isEmpty) return false;
    return timingSafeEquals(csrfToken(), candidate);
  }

  /// Rotates session ID and CSRF token (called on login to prevent session fixation — H-11).
  static void regenerate() {
    _end();
    current.id = randomHex(24);
    current.data[_csrfKey] = randomHex(32);
    _touched(_csrfKey);
  }

  /// The present id is of no use any more: at once, or with a [SessionStore] before the answer goes out.
  static void _end() {
    if (current._stored) current._ended.add(current.id);
    current._stored = false;
    _remove(current.id);
  }

  /// Destroys session server-side and marks cookie for expiration (called on logout — H-11).
  static void invalidate() {
    _end();
    current.data.clear();
    current.destroyed = true;
    current.dirty = true;
  }

  static void reset() {
    _store.clear();
    _directory = null;
    _shared = null;
    _isChosen = false;
    _fallback = null;
  }
}
