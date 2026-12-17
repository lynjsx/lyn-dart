/// Stateless token revocation store (finding #16, H-30: 0700 directory permissions).
library;

import 'dart:convert';
import 'dart:io';
import '../core/crypto.dart';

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

  @override
  void revokeJti(String jti, int expiresAtEpochSec) {
    final f = _jtiFile(jti);
    f.writeAsStringSync(jsonEncode({'exp': expiresAtEpochSec}), flush: true);
  }

  @override
  bool isJtiRevoked(String jti) {
    final f = _jtiFile(jti);
    if (!f.existsSync()) return false;
    try {
      final map = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      final exp = (map['exp'] as num?)?.toInt() ?? 0;
      if (exp < DateTime.now().millisecondsSinceEpoch ~/ 1000) {
        f.deleteSync();
        return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  void revokeUserBefore(String userId, int issuedBeforeMicros) {
    final prev = userRevokedBeforeMicros(userId) ?? 0;
    if (issuedBeforeMicros <= prev) return;
    _userFile(userId).writeAsStringSync(
      jsonEncode({'before': issuedBeforeMicros}),
      flush: true,
    );
  }

  @override
  int? userRevokedBeforeMicros(String userId) {
    final f = _userFile(userId);
    if (!f.existsSync()) return null;
    try {
      final map = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      return (map['before'] as num?)?.toInt();
    } catch (_) {
      return null;
    }
  }
}
