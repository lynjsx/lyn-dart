/// Who may call an `@Admin` function at `/_lyn/rpc`, or an `@Admin` endpoint at its own URL.
library;

import '../auth/auth.dart';
import '../auth/permissions.dart';
import '../compiler/analyzer.dart';
import '../core/errors.dart';
import '../http/request.dart';

/// The console's own rule: null when [request] may use the console, or the status that refuses it.
typedef ConsoleAccess = int? Function(LynRequest request);

/// Whether the console's user may do what a guard names, for functions that the console runs. Null stands for "signed in".
typedef ConsoleUser = bool Function(String? ability);

class AdminAccess {
  /// Null while no console is mounted.
  final ConsoleAccess console;
  final bool Function(LynRequest request, String ability) hasAbility;

  /// Who signed in to the console, for the guards of its endpoints, which its page calls at their own URL. Null when nobody
  /// did, or when another site makes the browser call.
  final ConsoleUser? Function(LynRequest request) session;

  const AdminAccess({required this.console, required this.hasAbility, required this.session});

  /// A function marked `@Admin` is the console's: without a guard of its own (`@Auth`, `@Permission`) only who may use the
  /// console may call it, and no other site may make their browser do so. Its `ability` counts either way. Returns the
  /// console's user, for those guards.
  static ConsoleUser? check(
    AdminAccess? access,
    LynRequest request,
    AdminAnn admin, {
    AuthAnn? auth,
    List<PermissionAnn> permissions = const [],
  }) {
    final ownGuard = auth != null || permissions.any((p) => p.enforce);
    if (!ownGuard) {
      if (access == null) throw const RpcError('Forbidden: this belongs to the admin console, which is off', 403);
      if (request.isCrossSite()) throw const RpcError('Cross-site requests to admin functions are forbidden', 403);
      final refused = access.console(request);
      if (refused != null) throw RpcError(refused == 401 ? 'Authentication required' : 'Forbidden', refused);
    }
    if (admin.ability.isNotEmpty) {
      final has = access != null
          ? access.hasAbility(request, admin.ability)
          : Auth.can(admin.ability) || Permissions.allowed(admin.ability);
      if (!has) throw RpcError(Auth.check() ? 'Forbidden' : 'Authentication required', Auth.check() ? 403 : 401);
    }
    return access?.session(request);
  }
}
