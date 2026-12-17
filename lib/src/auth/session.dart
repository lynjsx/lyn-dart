/// Hardened Session store with Secure-in-production cookies (H-11), CSRF protection,
/// ID/token rotation on login, server-side invalidation on logout, and flash storage.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../config/env.dart';
import '../core/crypto.dart';
import '../http/request.dart';
import '../http/response.dart';

class SessionData {
  String id;
  final Map<String, dynamic> data;
  DateTime lastAccess;
  bool dirty = false;
  bool destroyed = false;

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

  /// Keeps sessions in files under [path] as well, so they outlive the process. They are still one process's: it reads a file
  /// only for a session it doesn't know. Values that JSON can't hold are kept in memory only. Null turns it off.
  static void useDirectory(String? path) {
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
    final data = <String, dynamic>{};
    sess.data.forEach((key, value) {
      try {
        data[key] = jsonDecode(jsonEncode(value));
      } on JsonUnsupportedObjectError {
        // in memory only
      }
    });
    final tmp = File('${file.path}.${randomHex(4)}')..writeAsStringSync(jsonEncode(data), flush: true);
    tmp.renameSync(file.path);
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
    _pruneExpired();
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

    // Age flash messages
    if (sess.data.containsKey(_flashKey)) {
      sess.data[_flashOldKey] = Map<String, dynamic>.from(sess.data[_flashKey] as Map);
      sess.data.remove(_flashKey);
    } else {
      sess.data.remove(_flashOldKey);
    }

    final response = await runZoned(fn, zoneValues: {_zoneKey: sess});

    if (sess.destroyed) {
      _remove(sess.id);
      return response.withCookie(LynCookie(
        name: cookieName,
        value: '',
        maxAge: 0,
        httpOnly: true,
        secure: _shouldBeSecure(request),
        sameSite: 'Lax',
      ));
    }

    // A new session with nothing but the token of the page in it isn't worth one in an answer that caches may share: they
    // would hand out its cookie to everybody
    final shared = RegExp(r'\bpublic\b|\bs-maxage\b').hasMatch(response.header('cache-control') ?? '');
    if (isNew && shared && sess.data.keys.every((k) => k == _csrfKey)) {
      _store.remove(sess.id);
      return response;
    }
    if (sess.dirty || !isNew) {
      _store[sess.id] = sess;
      if (sess.dirty) {
        _save(sess);
        sess.dirty = false;
        return (shared ? response.withHeader('Cache-Control', 'private, no-cache') : response).withCookie(LynCookie(
          name: cookieName,
          value: sess.id,
          maxAge: maxLifetimeSeconds,
          httpOnly: true,
          secure: _shouldBeSecure(request),
          sameSite: 'Lax',
        ));
      }
    }
    return response;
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

  static void _pruneExpired() {
    final cutoff = DateTime.now()
        .toUtc()
        .subtract(Duration(seconds: maxLifetimeSeconds));
    _store.removeWhere((_, s) => s.lastAccess.isBefore(cutoff));
  }

  static String get id => current.id;

  static dynamic get(String key, [dynamic defaultValue]) =>
      current.data.containsKey(key) ? current.data[key] : defaultValue;

  static void put(String key, dynamic value) {
    current.data[key] = value;
    current.dirty = true;
    _store[current.id] = current;
  }

  static void set(String key, dynamic value) => put(key, value);

  static void forget(String key) {
    current.data.remove(key);
    current.dirty = true;
  }

  static void remove(String key) => forget(key);

  static bool has(String key) => current.data.containsKey(key);

  static void flash(String key, dynamic value) {
    final map = (current.data[_flashKey] as Map<String, dynamic>?) ??
        <String, dynamic>{};
    map[key] = value;
    current.data[_flashKey] = map;
    current.dirty = true;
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
      current.dirty = true;
    }
    return tok;
  }

  static bool verifyCsrf(String? candidate) {
    if (candidate == null || candidate.isEmpty) return false;
    return timingSafeEquals(csrfToken(), candidate);
  }

  /// Rotates session ID and CSRF token (called on login to prevent session fixation — H-11).
  static void regenerate() {
    _remove(current.id);
    current.id = randomHex(24);
    current.data[_csrfKey] = randomHex(32);
    current.dirty = true;
    _store[current.id] = current;
  }

  /// Destroys session server-side and marks cookie for expiration (called on logout — H-11).
  static void invalidate() {
    _remove(current.id);
    current.data.clear();
    current.destroyed = true;
    current.dirty = true;
  }

  static void reset() {
    _store.clear();
    _directory = null;
    _fallback = null;
  }
}
