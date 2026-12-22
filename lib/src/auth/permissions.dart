/// Granular RBAC & Permission Objects Engine for lyn-dart (.lynd).
/// Full parity with phpeir's `Lyn\Permissions`:
///   - 7 SQL tables (`lyn_permission_objects`, `lyn_roles`, `lyn_role_permissions`,
///     `lyn_user_groups`, `lyn_user_group_members`, `lyn_group_roles`, `lyn_user_roles`)
///   - In-memory fallback when no DB is configured
///   - Wildcard grants (`*`, `prefix.*`, `prefix:*`) and OR checks (`a|b`, `a,b`)
///   - Effective access inspector for `/_lyn/admin#rbac/*`
library;

import 'dart:async';
import '../db/db.dart';
import '../db/schema.dart';
import '../runtime/lyn_base.dart';
import 'auth.dart';

class _Grants {
  bool set = false;
  List<String>? keys;
}

typedef PermissionResolver = List<String> Function(dynamic user);

class PermissionObjectDef {
  final String key;
  final String label;
  final String category;
  final String description;
  final String source;

  /// Where it is used: `kind` (jsx_tag, jsx_component, jsx_flow, component_body, component_attr, custom), and `tag`,
  /// `component`, `file` and `line` where there are any.
  final List<Map<String, dynamic>> sources;

  const PermissionObjectDef({
    required this.key,
    required this.label,
    required this.category,
    this.description = '',
    this.source = 'programmatic',
    this.sources = const [],
  });

  bool get isCustom => source == Permissions.customSource;

  Map<String, dynamic> toMap() => {
        'key': key,
        'label': label,
        'category': category,
        'description': description,
        'isCustom': isCustom,
        'sources': sources,
      };
}

class Permissions {
  static const String tablePermissions = 'lyn_permission_objects';
  static const String tableRoles = 'lyn_roles';
  static const String tableRolePermissions = 'lyn_role_permissions';
  static const String tableGroups = 'lyn_user_groups';
  static const String tableGroupMembers = 'lyn_user_group_members';
  static const String tableGroupRoles = 'lyn_group_roles';
  static const String tableUserRoles = 'lyn_user_roles';

  static final Map<String, PermissionObjectDef> _defined = {};
  static PermissionResolver? _resolver;
  static List<String>? _grantedToAll;
  static final _requestKey = Object();

  /// What [grant] gave: in this request, or to all.
  static List<String>? get _grantedOverride {
    final request = Zone.current[_requestKey] as _Grants?;
    return request != null && request.set ? request.keys : _grantedToAll;
  }

  /// Runs a request: what it grants with [grant] ends with it.
  static R runScoped<R>(R Function() fn) => runZoned(fn, zoneValues: {_requestKey: _Grants()});
  static final Map<String, List<String>> _cache = {};
  static bool _tablesEnsured = false;

  // In-memory RBAC fallback store (when no SQLite/DB connection is open)
  static int _memSeq = 1;
  static final Map<int, Map<String, dynamic>> _memRoles = {};
  static final Map<int, Set<String>> _memRolePerms = {};
  static final Map<int, Map<String, dynamic>> _memGroups = {};
  static final Map<int, Set<int>> _memGroupRoles = {};
  static final Map<int, Set<String>> _memGroupMembers = {};
  static final Map<String, Set<int>> _memUserRoles = {};

  static void wireHooks() {
    LynRuntimeHooks.isAllowedFn = (perm) => allowed(perm);
  }

  static void define(
    String key, {
    String label = '',
    String category = '',
    String description = '',
    String source = 'programmatic',
    List<Map<String, dynamic>>? sources,
  }) {
    final clean = normalizeKey(key);
    if (clean.isEmpty) throw ArgumentError('Permission key cannot be empty');
    final known = _defined[clean];
    final uses = {
      for (final s in [
        ...?known?.sources,
        ...sources ?? [source == customSource ? const {'kind': 'custom', 'tag': 'Admin Custom'} : const {'kind': 'defined', 'tag': 'Permissions.define()'}],
      ])
        '$s': s,
    };
    _defined[clean] = PermissionObjectDef(
      key: clean,
      label: label.trim().isNotEmpty ? label.trim() : humanizeKey(clean),
      category: category.trim().isNotEmpty ? category.trim() : categoryOf(clean),
      description: description.trim(),
      source: source,
      sources: uses.values.toList(),
    );
  }

  /// The source of keys that were added in the admin console. They are kept in the database, if there is one.
  static const String customSource = 'admin';

  /// The keys that the code defines, and those added in the console, sorted.
  static List<PermissionObjectDef> catalog() {
    if (Db.hasConnection && hasTables()) {
      for (final r in Db.table(tablePermissions).where('source', customSource).get()) {
        final key = '${r['perm_key']}';
        if (_defined.containsKey(key)) continue;
        define(key, label: '${r['label'] ?? ''}', category: '${r['category'] ?? ''}', description: '${r['description'] ?? ''}', source: customSource);
      }
    }
    return _defined.values.toList()..sort((a, b) => a.key.compareTo(b.key));
  }

  static void _refuseCodeKey(String key) {
    final known = _defined[key];
    if (known != null && known.source != customSource) throw ArgumentError('"$key" is defined in the code (${known.source})');
  }

  static PermissionObjectDef saveCustom(String key, {String label = '', String category = '', String description = ''}) {
    final clean = normalizeKey(key);
    if (!RegExp(r'^[a-z0-9][a-z0-9._:*-]{0,188}$').hasMatch(clean)) {
      throw ArgumentError("Invalid permission key '$key'. Use lowercase letters, numbers, dots, colons, underscores, or hyphens (e.g. 'tasks.delete')");
    }
    _refuseCodeKey(clean);
    define(clean, label: label, category: category, description: description, source: customSource);
    final saved = _defined[clean]!;
    if (Db.hasConnection) {
      ensureTables();
      Db.table(tablePermissions).where('perm_key', clean).delete();
      Db.table(tablePermissions).insert({
        'perm_key': clean,
        'label': saved.label,
        'category': saved.category,
        'description': saved.description,
        'source': customSource,
      });
    }
    return saved;
  }

  /// Takes it from the roles that have it, too. False when there was none.
  static bool deleteCustom(String key) {
    final clean = normalizeKey(key);
    _refuseCodeKey(clean);
    catalog(); // (those of the database)
    final had = _defined.remove(clean) != null;
    if (!had) return false;
    clearCache();
    if (Db.hasConnection && hasTables()) {
      Db.table(tablePermissions).where('perm_key', clean).delete();
      Db.table(tableRolePermissions).where('permission_key', clean).delete();
    }
    for (final keys in _memRolePerms.values) {
      keys.remove(clean);
    }
    return true;
  }

  static Map<String, PermissionObjectDef> get defined => Map.unmodifiable(_defined);

  static void resolveUsing(PermissionResolver? resolver) {
    _resolver = resolver;
    clearCache();
  }

  /// Gives whoever asks these permissions instead of their own: during a request for the rest of it, else (in a test, or a
  /// program without users) to all. Null takes that back.
  static void grant(List<String>? permissions) {
    final keys = permissions == null ? null : normalizeList(permissions);
    final request = Zone.current[_requestKey] as _Grants?;
    if (request == null) {
      _grantedToAll = keys;
    } else {
      request
        ..set = keys != null
        ..keys = keys;
    }
    clearCache();
  }

  static void clearCache() => _cache.clear();

  static void reset() {
    _defined.clear();
    _resolver = null;
    _grantedToAll = null;
    _cache.clear();
    _tablesEnsured = false;
    _memSeq = 1;
    _memRoles.clear();
    _memRolePerms.clear();
    _memGroups.clear();
    _memGroupRoles.clear();
    _memGroupMembers.clear();
    _memUserRoles.clear();
  }

  static bool get isActive =>
      _resolver != null ||
      _grantedOverride != null ||
      _defined.isNotEmpty ||
      _memRoles.isNotEmpty ||
      (Db.hasConnection && hasTables());

  static bool allowed(String permission, {dynamic user}) {
    final wanted = splitKeys(permission);
    if (wanted.isEmpty) return false;
    final effective = effectivePermissions(user: user);
    if (effective.isEmpty) return false;
    for (final needle in wanted) {
      for (final g in effective) {
        if (matches(g, needle)) return true;
      }
    }
    return false;
  }

  static bool allowedAll(List<String> permissions, {dynamic user}) {
    if (permissions.isEmpty) return false;
    for (final p in permissions) {
      if (!allowed(p, user: user)) return false;
    }
    return true;
  }

  static List<String> effectivePermissions({dynamic user}) {
    if (_grantedOverride != null && user == null) {
      return _grantedOverride!;
    }
    final target = user ?? Auth.user();
    if (_resolver != null) {
      return normalizeList(_resolver!(target));
    }
    if (_grantedOverride != null) return _grantedOverride!;
    if (target == null) return const [];

    final uid = _userIdOf(target);
    // A list that a user map brings along holds for that map only: another one may have the same id
    final cached = target is! Map || target['permissions'] is! List;
    if (cached && _cache.containsKey(uid)) return _cache[uid]!;

    final perms = <String>[];
    if (target is Map && target['permissions'] is List) {
      for (final p in target['permissions'] as List) {
        final k = normalizeKey(p.toString());
        if (k.isNotEmpty) perms.add(k);
      }
    }

    if (Db.hasConnection && hasTables() && uid != null) {
      final roleIds = _dbUserRoleIds(uid);
      if (roleIds.isNotEmpty) {
        final rows = Db.table(tableRolePermissions)
            .whereIn('role_id', roleIds)
            .get();
        for (final row in rows) {
          final k = normalizeKey(row['permission_key']?.toString() ?? '');
          if (k.isNotEmpty) perms.add(k);
        }
      }
    } else if (uid != null) {
      final roleIds = _memUserRoleIds(uid);
      for (final rid in roleIds) {
        perms.addAll(_memRolePerms[rid] ?? const <String>{});
      }
    }

    final result = normalizeList(perms);
    if (cached && uid != null) _cache[uid] = result;
    return result;
  }

  // ---- SQL Schema & Persistence (7 tables) ----

  static bool hasTables() {
    if (!Db.hasConnection) return false;
    try {
      return Schema.hasTable(tableRoles) && Schema.hasTable(tableRolePermissions);
    } catch (_) {
      return false;
    }
  }

  static void ensureTables() {
    if (!Db.hasConnection) return;
    if (_tablesEnsured && hasTables()) return;

    Schema.create(tablePermissions, (t) {
      t.id();
      t.string('perm_key', 190).unique();
      t.string('label', 190).defaultValue('');
      t.string('category', 120).defaultValue('General');
      t.text('description').nullable();
      t.string('source', 60).defaultValue('discovered');
      t.timestamps();
    });
    Schema.create(tableRoles, (t) {
      t.id();
      t.string('slug', 120).unique();
      t.string('name', 160);
      t.text('description').nullable();
      t.timestamps();
    });
    Schema.create(tableRolePermissions, (t) {
      t.id();
      t.integer('role_id').index();
      t.string('permission_key', 190).index();
    });
    Schema.create(tableGroups, (t) {
      t.id();
      t.string('slug', 120).unique();
      t.string('name', 160);
      t.text('description').nullable();
      t.timestamps();
    });
    Schema.create(tableGroupMembers, (t) {
      t.id();
      t.integer('group_id').index();
      t.string('user_id', 190).index();
    });
    Schema.create(tableGroupRoles, (t) {
      t.id();
      t.integer('group_id').index();
      t.integer('role_id').index();
    });
    Schema.create(tableUserRoles, (t) {
      t.id();
      t.string('user_id', 190).index();
      t.integer('role_id').index();
    });

    _tablesEnsured = true;
  }

  // ---- Role Management ----

  static Map<String, dynamic> createRole(
    String slug,
    String name, {
    String description = '',
    List<String> permissions = const [],
  }) {
    final cleanSlug = normalizeSlug(slug);
    if (cleanSlug.isEmpty) throw ArgumentError('Role slug cannot be empty');
    clearCache();

    if (Db.hasConnection) {
      ensureTables();
      final existing = Db.table(tableRoles).where('slug', cleanSlug).first();
      int id;
      if (existing != null) {
        id = (existing['id'] as num).toInt();
        Db.table(tableRoles).where('id', id).update({
          'name': name,
          'description': description,
        });
      } else {
        id = Db.table(tableRoles).insertGetId({
          'slug': cleanSlug,
          'name': name,
          'description': description,
        });
      }
      if (permissions.isNotEmpty) {
        setRolePermissions(id, permissions);
      }
      return {
        'id': id,
        'slug': cleanSlug,
        'name': name,
        'description': description,
        'permissions': rolePermissions(id),
      };
    }

    // In-memory fallback
    final existing = _memRoles.values.where((r) => r['slug'] == cleanSlug).firstOrNull;
    final id = existing != null ? existing['id'] as int : _memSeq++;
    _memRoles[id] = {
      'id': id,
      'slug': cleanSlug,
      'name': name,
      'description': description,
    };
    if (permissions.isNotEmpty) {
      _memRolePerms[id] = normalizeList(permissions).toSet();
    } else {
      _memRolePerms.putIfAbsent(id, () => <String>{});
    }
    return {
      ..._memRoles[id]!,
      'permissions': (_memRolePerms[id] ?? const <String>{}).toList()..sort(),
    };
  }

  /// Changes what is given, and leaves the rest.
  static Map<String, dynamic> updateRole(int roleId, {String? name, String? description, List<String>? permissions, String? slug}) {
    clearCache();
    final changes = {if (name != null) 'name': name, if (description != null) 'description': description, if (slug != null) 'slug': normalizeSlug(slug)};
    if (!listRoles().any((r) => r['id'] == roleId)) throw ArgumentError('There is no role with the id $roleId');
    if (changes.isNotEmpty) {
      Db.hasConnection ? Db.table(tableRoles).where('id', roleId).update(changes) : _memRoles[roleId]!.addAll(changes);
    }
    if (permissions != null) setRolePermissions(roleId, permissions);
    return listRoles().firstWhere((r) => r['id'] == roleId);
  }

  /// False when there was none.
  static bool deleteRole(int roleId) {
    clearCache();
    if (!listRoles().any((r) => r['id'] == roleId)) return false;
    if (Db.hasConnection) {
      ensureTables();
      Db.table(tableRolePermissions).where('role_id', roleId).delete();
      Db.table(tableGroupRoles).where('role_id', roleId).delete();
      Db.table(tableUserRoles).where('role_id', roleId).delete();
      Db.table(tableRoles).where('id', roleId).delete();
      return true;
    }
    _memRoles.remove(roleId);
    _memRolePerms.remove(roleId);
    for (final s in _memGroupRoles.values) {
      s.remove(roleId);
    }
    for (final s in _memUserRoles.values) {
      s.remove(roleId);
    }
    return true;
  }

  static void setRolePermissions(int roleId, List<String> permissions) {
    final clean = normalizeList(permissions);
    clearCache();
    if (Db.hasConnection) {
      ensureTables();
      Db.table(tableRolePermissions).where('role_id', roleId).delete();
      for (final k in clean) {
        Db.table(tableRolePermissions).insert({
          'role_id': roleId,
          'permission_key': k,
        });
      }
      return;
    }
    _memRolePerms[roleId] = clean.toSet();
  }

  static List<String> rolePermissions(int roleId) {
    if (Db.hasConnection && hasTables()) {
      return normalizeList(
        Db.table(tableRolePermissions)
            .where('role_id', roleId)
            .get()
            .map((r) => r['permission_key']?.toString() ?? '')
            .toList(),
      );
    }
    return (_memRolePerms[roleId] ?? const <String>{}).toList()..sort();
  }

  static List<Map<String, dynamic>> listRoles() {
    if (Db.hasConnection && hasTables()) {
      final rows = Db.table(tableRoles).orderBy('name').get();
      return rows.map((r) {
        final id = (r['id'] as num).toInt();
        return {
          ...r,
          'permissions': rolePermissions(id),
        };
      }).toList();
    }
    return _memRoles.values.map((r) {
      final id = r['id'] as int;
      return {
        ...r,
        'permissions': (_memRolePerms[id] ?? const <String>{}).toList()..sort(),
      };
    }).toList();
  }

  // ---- User Groups & Assignments ----

  static Map<String, dynamic> createUserGroup(
    String slug,
    String name, {
    String description = '',
  }) {
    final cleanSlug = normalizeSlug(slug);
    if (cleanSlug.isEmpty) throw ArgumentError('User group slug cannot be empty');
    clearCache();

    if (Db.hasConnection) {
      ensureTables();
      final existing = Db.table(tableGroups).where('slug', cleanSlug).first();
      int id;
      if (existing != null) {
        id = (existing['id'] as num).toInt();
        Db.table(tableGroups).where('id', id).update({
          'name': name,
          'description': description,
        });
      } else {
        id = Db.table(tableGroups).insertGetId({
          'slug': cleanSlug,
          'name': name,
          'description': description,
        });
      }
      return {'id': id, 'slug': cleanSlug, 'name': name, 'description': description};
    }

    final existing = _memGroups.values.where((g) => g['slug'] == cleanSlug).firstOrNull;
    final id = existing != null ? existing['id'] as int : _memSeq++;
    _memGroups[id] = {
      'id': id,
      'slug': cleanSlug,
      'name': name,
      'description': description,
    };
    return Map<String, dynamic>.from(_memGroups[id]!);
  }

  /// Changes what is given, and leaves the rest.
  static void updateUserGroup(int groupId, {String? name, String? description, String? slug}) {
    final changes = {if (name != null) 'name': name, if (description != null) 'description': description, if (slug != null) 'slug': normalizeSlug(slug)};
    if (!listUserGroups().any((g) => g['id'] == groupId)) throw ArgumentError('There is no group with the id $groupId');
    if (changes.isEmpty) return;
    Db.hasConnection ? Db.table(tableGroups).where('id', groupId).update(changes) : _memGroups[groupId]!.addAll(changes);
  }

  static void _requireRole(int roleId) {
    if (!listRoles().any((r) => r['id'] == roleId)) throw ArgumentError('There is no role with the id $roleId');
  }

  /// All or none: an id that no role has is refused before anything changes.
  static void setGroupRoles(int groupId, List<int> roleIds) {
    roleIds.forEach(_requireRole);
    final now = listUserGroups().firstWhere((g) => g['id'] == groupId)['role_ids'] as List<int>;
    for (final id in now) {
      if (!roleIds.contains(id)) removeRoleFromGroup(groupId, id);
    }
    for (final id in roleIds) {
      assignRoleToGroup(groupId, id);
    }
  }

  static void setGroupMembers(int groupId, List<String> userIds) {
    final now = listUserGroups().firstWhere((g) => g['id'] == groupId)['members'] as List<String>;
    for (final id in now) {
      if (!userIds.contains(id)) removeUserFromGroup(groupId, id);
    }
    for (final id in userIds) {
      addUserToGroup(groupId, id);
    }
  }

  /// False when there was none.
  static bool deleteUserGroup(int groupId) {
    clearCache();
    if (!listUserGroups().any((g) => g['id'] == groupId)) return false;
    if (Db.hasConnection) {
      ensureTables();
      Db.table(tableGroupMembers).where('group_id', groupId).delete();
      Db.table(tableGroupRoles).where('group_id', groupId).delete();
      Db.table(tableGroups).where('id', groupId).delete();
      return true;
    }
    _memGroups.remove(groupId);
    _memGroupMembers.remove(groupId);
    _memGroupRoles.remove(groupId);
    return true;
  }

  static void assignRoleToGroup(int groupId, int roleId) {
    clearCache();
    _requireRole(roleId);
    if (Db.hasConnection) {
      ensureTables();
      final exists = Db.table(tableGroupRoles)
          .where('group_id', groupId)
          .where('role_id', roleId)
          .exists();
      if (!exists) {
        Db.table(tableGroupRoles).insert({'group_id': groupId, 'role_id': roleId});
      }
      return;
    }
    _memGroupRoles.putIfAbsent(groupId, () => <int>{}).add(roleId);
  }

  static void removeRoleFromGroup(int groupId, int roleId) {
    clearCache();
    if (Db.hasConnection) {
      ensureTables();
      Db.table(tableGroupRoles)
          .where('group_id', groupId)
          .where('role_id', roleId)
          .delete();
      return;
    }
    _memGroupRoles[groupId]?.remove(roleId);
  }

  static void addUserToGroup(int groupId, dynamic userId) {
    final uid = userId.toString();
    clearCache();
    if (Db.hasConnection) {
      ensureTables();
      final exists = Db.table(tableGroupMembers)
          .where('group_id', groupId)
          .where('user_id', uid)
          .exists();
      if (!exists) {
        Db.table(tableGroupMembers).insert({'group_id': groupId, 'user_id': uid});
      }
      return;
    }
    _memGroupMembers.putIfAbsent(groupId, () => <String>{}).add(uid);
  }

  static void removeUserFromGroup(int groupId, dynamic userId) {
    final uid = userId.toString();
    clearCache();
    if (Db.hasConnection) {
      ensureTables();
      Db.table(tableGroupMembers)
          .where('group_id', groupId)
          .where('user_id', uid)
          .delete();
      return;
    }
    _memGroupMembers[groupId]?.remove(uid);
  }

  static void assignRoleToUser(dynamic userId, int roleId) {
    final uid = userId.toString();
    clearCache();
    _requireRole(roleId);
    if (Db.hasConnection) {
      ensureTables();
      final exists = Db.table(tableUserRoles)
          .where('user_id', uid)
          .where('role_id', roleId)
          .exists();
      if (!exists) {
        Db.table(tableUserRoles).insert({'user_id': uid, 'role_id': roleId});
      }
      return;
    }
    _memUserRoles.putIfAbsent(uid, () => <int>{}).add(roleId);
  }

  static List<Map<String, dynamic>> listUserGroups() {
    if (Db.hasConnection && hasTables()) {
      return Db.table(tableGroups).orderBy('name').get().map((g) {
        final gid = (g['id'] as num).toInt();
        final roleIds = Db.table(tableGroupRoles)
            .where('group_id', gid)
            .get()
            .map((r) => (r['role_id'] as num).toInt())
            .toList();
        final members = Db.table(tableGroupMembers)
            .where('group_id', gid)
            .get()
            .map((m) => m['user_id'].toString())
            .toList();
        return {...g, 'role_ids': roleIds, 'members': members};
      }).toList();
    }
    return _memGroups.values.map((g) {
      final gid = g['id'] as int;
      return {
        ...g,
        'role_ids': (_memGroupRoles[gid] ?? const <int>{}).toList(),
        'members': (_memGroupMembers[gid] ?? const <String>{}).toList()..sort(),
      };
    }).toList();
  }

  /// What a user (an id, or a map with one) may do, and through which roles and groups.
  static Map<String, dynamic> inspectUser(dynamic user) {
    final uid = _userIdOf(user) ?? '$user';
    final stored = Db.hasConnection && hasTables();
    final roleIds = stored ? _dbUserRoleIds(uid) : _memUserRoleIds(uid);
    final direct = stored
        ? {for (final r in Db.table(tableUserRoles).where('user_id', uid).get()) (r['role_id'] as num).toInt()}
        : _memUserRoles[uid] ?? const <int>{};
    final groups = listUserGroups().where((g) => (g['members'] as List).contains(uid)).toList();
    return {
      'user_id': uid,
      'role_ids': roleIds,
      'groups': [for (final g in groups) {'id': g['id'], 'slug': g['slug'], 'name': g['name']}],
      'roles': [
        for (final r in listRoles().where((r) => roleIds.contains(r['id'])))
          {
            ...r,
            'sources': [
              if (direct.contains(r['id'])) 'direct assignment',
              for (final g in groups) if ((g['role_ids'] as List).contains(r['id'])) 'group: ${g['name']}',
            ],
          },
      ],
      'permissions': effectivePermissions(user: user is Map ? user : {'id': uid}),
      'defined_catalog': _defined.values.map((d) => d.toMap()).toList(),
    };
  }

  // ---- Internal Helpers ----

  static List<int> _dbUserRoleIds(String uid) {
    final ids = <int>{};
    for (final r in Db.table(tableUserRoles).where('user_id', uid).get()) {
      ids.add((r['role_id'] as num).toInt());
    }
    final groupIds = Db.table(tableGroupMembers)
        .where('user_id', uid)
        .get()
        .map((r) => (r['group_id'] as num).toInt())
        .toList();
    if (groupIds.isNotEmpty) {
      for (final gr in Db.table(tableGroupRoles).whereIn('group_id', groupIds).get()) {
        ids.add((gr['role_id'] as num).toInt());
      }
    }
    return ids.toList();
  }

  static List<int> _memUserRoleIds(String uid) {
    final ids = <int>{...(_memUserRoles[uid] ?? const <int>{})};
    _memGroupMembers.forEach((gid, members) {
      if (members.contains(uid)) {
        ids.addAll(_memGroupRoles[gid] ?? const <int>{});
      }
    });
    return ids.toList();
  }

  static String? _userIdOf(dynamic target) {
    if (target is Map) {
      final v = target['id'] ?? target['sub'] ?? target['email'];
      return v?.toString();
    }
    if (target is String || target is int) return target.toString();
    return null;
  }

  static String normalizeKey(String key) => key.trim().toLowerCase();

  static String normalizeSlug(String slug) => slug
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9_-]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');

  static List<String> splitKeys(String expr) => expr
      .split(RegExp(r'[|,]+'))
      .map(normalizeKey)
      .where((k) => k.isNotEmpty)
      .toList();

  static List<String> normalizeList(Iterable<String> list) {
    final set = <String>{};
    for (final k in list) {
      final clean = normalizeKey(k);
      if (clean.isNotEmpty) set.add(clean);
    }
    return set.toList()..sort();
  }

  static bool matches(String grant, String needle) {
    final g = normalizeKey(grant);
    final n = normalizeKey(needle);
    if (g.isEmpty || n.isEmpty) return false;
    if (g == '*' || g == n) return true;
    if (g.endsWith('.*') && n.startsWith(g.substring(0, g.length - 1))) return true;
    if (g.endsWith(':*') && n.startsWith(g.substring(0, g.length - 1))) return true;
    return false;
  }

  static String humanizeKey(String key) => key
      .split(RegExp(r'[.:_-]+'))
      .where((s) => s.isNotEmpty)
      .map((s) => '${s[0].toUpperCase()}${s.substring(1)}')
      .join(' ');

  static String categoryOf(String key) {
    final parts = key.split(RegExp(r'[.:]+'));
    return parts.length > 1 && parts.first.isNotEmpty
        ? humanizeKey(parts.first)
        : 'General';
  }
}
