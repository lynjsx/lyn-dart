/// Stateless token revocation store (finding #16, H-30: 0700 directory permissions).
library;

import 'dart:convert';
import 'dart:io';
import '../core/crypto.dart';
import '../core/private_files.dart';

abstract class TokenRevocationStore {
  void revokeJti(String jti, int expiresAtEpochSec);
  bool isJtiRevoked(String jti);
  void revokeUserBefore(String userId, int issuedBeforeMicros);
  int? userRevokedBeforeMicros(String userId);
}

class MemoryTokenRevocations implements TokenRevocationStore {
  final Map<String, int> _jtis = {};
  final Map<String, int> _users = {};

  @override
  void revokeJti(String jti, int expiresAtEpochSec) {
    _prune();
    _jtis[jti] = expiresAtEpochSec;
  }

  @override
  bool isJtiRevoked(String jti) {
    _prune();
    final exp = _jtis[jti];
    if (exp == null) return false;
    return exp >= DateTime.now().millisecondsSinceEpoch ~/ 1000;
  }

  @override
  void revokeUserBefore(String userId, int issuedBeforeMicros) {
    final prev = _users[userId] ?? 0;
    if (issuedBeforeMicros > prev) _users[userId] = issuedBeforeMicros;
  }

  @override
  int? userRevokedBeforeMicros(String userId) => _users[userId];

  void _prune() {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _jtis.removeWhere((_, exp) => exp < now);
  }
}

class FileTokenRevocations implements TokenRevocationStore {
  final String directory;

  FileTokenRevocations(this.directory) {
    final d = Directory(directory);
    if (!d.existsSync()) {
      d.createSync(recursive: true);
      if (!Platform.isWindows) {
        try {
          Process.runSync('chmod', ['700', d.path]);
        } catch (_) {}
      }
    }
  }

  File _jtiFile(String jti) =>
      File('$directory${Platform.pathSeparator}jti_${sha256Hex(jti)}.json');

  File _userFile(String userId) =>
      File('$directory${Platform.pathSeparator}usr_${sha256Hex(userId)}.json');

  static int _now() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  /// Nobody sees half of the file, and a sign-out that can't be written down is an error: the token would go on working.
  static void _write(File file, Map<String, int> content) {
    if (!PrivateFiles.write(file.path, utf8.encode(jsonEncode(content)))) {
      throw FileSystemException("The revoked token can't be written down", file.path);
    }
  }

  /// The number by this name in the file. Null when there is no such file, and [_unreadable] when it can't be read: what is
  /// in it may be that the token is revoked.
  static int? _read(File file, String name) {
    if (!file.existsSync()) return null;
    try {
      final number = (jsonDecode(file.readAsStringSync()) as Map)[name];
      return number is num ? number.toInt() : _unreadable;
    } on PathNotFoundException {
      return null; // (deleted in between)
    } catch (_) {
      return _unreadable;
    }
  }

  static const _unreadable = -1;

  @override
  void revokeJti(String jti, int expiresAtEpochSec) => _write(_jtiFile(jti), {'exp': expiresAtEpochSec});

  @override
  bool isJtiRevoked(String jti) {
    final file = _jtiFile(jti);
    final exp = _read(file, 'exp');
    if (exp == null || exp == _unreadable) return exp != null;
    if (exp >= _now()) return true;
    PrivateFiles.delete(file.path);
    return false;
  }

  @override
  void revokeUserBefore(String userId, int issuedBeforeMicros) {
    final file = _userFile(userId);
    if (issuedBeforeMicros > (_read(file, 'before') ?? 0)) _write(file, {'before': issuedBeforeMicros});
  }

  /// (when the file can't be read: every token issued until now, so that the user signs in again)
  @override
  int? userRevokedBeforeMicros(String userId) => switch (_read(_userFile(userId), 'before')) {
        _unreadable => DateTime.now().microsecondsSinceEpoch,
        final before => before,
      };
}
