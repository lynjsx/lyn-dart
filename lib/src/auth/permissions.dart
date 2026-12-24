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

  /// What the users of this request may do. Only for its length: another process may take a role away meanwhile.
  final Map<String, List<String>> effective = {};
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
  static Map<String, List<String>>? get _cache => (Zone.current[_requestKey] as _Grants?)?.effective;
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
    if (hasTables()) {
      final rows = Db.table(tablePermissions).where('source', customSource).get();
      final kept = {for (final r in rows) '${r['perm_key']}'};
      _defined.removeWhere((key, known) => known.isCustom && !kept.contains(key)); // (another process deleted it)
      for (final r in rows) {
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
    final before = _defined[clean];
    define(clean, label: label, category: category, description: description, source: customSource);
    final saved = _defined[clean]!;
    try {
      atomically(() {
        if (!Db.hasConnection) return;
        Db.table(tablePermissions).where('perm_key', clean).delete();
        Db.table(tablePermissions).insert({
          'perm_key': clean,
          'label': saved.label,
          'category': saved.category,
          'description': saved.description,
          'source': customSource,
        });
      });
    } catch (_) {
      before == null ? _defined.remove(clean) : _defined[clean] = before;
      rethrow;
    }
    return saved;
  }

  /// Takes it from the roles that have it, too. False when there was none.
  static bool deleteCustom(String key) {
    final clean = normalizeKey(key);
    _refuseCodeKey(clean);
    catalog(); // (those of the database)
    if (!_defined.containsKey(clean)) return false;
    atomically(() {
      if (Db.hasConnection) {
        Db.table(tablePermissions).where('perm_key', clean).delete();
        Db.table(tableRolePermissions).where('permission_key', clean).delete();
      }
      for (final keys in _memRolePerms.values) {
        keys.remove(clean);
      }
    });
    _defined.remove(clean);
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

  static void clearCache() => _cache?.clear();

  static void reset() {
    _defined.clear();
    _resolver = null;
    _grantedToAll = null;
    clearCache();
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
      _isStoredQuietly;

  /// (asked for every page, also those that show something else than a database that can't be reached)
  static bool get _isStoredQuietly {
    try {
      return hasTables();
    } catch (_) {
      return false;
    }
  }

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
    final cache = target is! Map || target['permissions'] is! List ? _cache : null;
    final known = uid == null ? null : cache?[uid];
    if (known != null) return known;

    final perms = <String>[];
    if (target is Map && target['permissions'] is List) {
      for (final p in target['permissions'] as List) {
        final k = normalizeKey(p.toString());
        if (k.isNotEmpty) perms.add(k);
      }
    }

    if (hasTables() && uid != null) {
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
    if (uid != null) cache?[uid] = result;
    return result;
  }

  // ---- SQL Schema & Persistence (7 tables) ----

  /// Throws when the database can't be reached: that isn't the same as nobody having a permission.
  static bool hasTables() => Db.hasConnection && Schema.hasTable(tableRoles) && Schema.hasTable(tableRolePermissions);

  /// Runs a change of roles and groups, with the checks it needs: all of it is stored or nothing, and nobody else changes
  /// anything in between.
  static T atomically<T>(T Function() act) {
    try {
      if (!Db.hasConnection) return act();
      ensureTables();
      return Db.transaction(act, immediate: true);
    } finally {
      clearCache(); // (also what was read in a transaction that is taken back)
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

  /// Makes a role, or changes the one that has this slug.
  static Map<String, dynamic> createRole(
    String slug,
    String name, {
    String description = '',
    List<String> permissions = const [],
  }) {
    final cleanSlug = normalizeSlug(slug);
    if (cleanSlug.isEmpty) throw ArgumentError('Role slug cannot be empty');
    return atomically(() {
      final id = _save(tableRoles, _memRoles, cleanSlug, name, description);
      if (permissions.isNotEmpty) setRolePermissions(id, permissions);
      return {'id': id, 'slug': cleanSlug, 'name': name, 'description': description, 'permissions': rolePermissions(id)};
    });
  }

  /// The id of the role or group with this slug, which is made or changed.
  static int _save(String table, Map<int, Map<String, dynamic>> inMemory, String slug, String name, String description) {
    if (!Db.hasConnection) {
      final id = inMemory.values.where((r) => r['slug'] == slug).firstOrNull?['id'] as int? ?? _memSeq++;
      inMemory[id] = {'id': id, 'slug': slug, 'name': name, 'description': description};
      return id;
    }
    final existing = Db.table(table).where('slug', slug).first();
    if (existing != null) {
      final id = (existing['id'] as num).toInt();
      Db.table(table).where('id', id).update({'name': name, 'description': description});
      return id;
    }
    final id = Db.table(table).insertGetId({'slug': slug, 'name': name, 'description': description});
    // What an earlier one with this id left behind isn't the new one's
    _forget(table, id);
    return id;
  }

  /// Deletes what belongs to a role or a group.
  static void _forget(String table, int id) {
    for (final (of, column) in table == tableRoles
        ? const [(tableRolePermissions, 'role_id'), (tableGroupRoles, 'role_id'), (tableUserRoles, 'role_id')]
        : const [(tableGroupMembers, 'group_id'), (tableGroupRoles, 'group_id')]) {
      Db.table(of).where(column, id).delete();
    }
  }

  static bool _exists(String table, Map<int, Map<String, dynamic>> inMemory, int id) =>
      Db.hasConnection ? hasTables() && Db.table(table).where('id', id).exists() : inMemory.containsKey(id);

  /// (An id that isn't there must not be stored: who gets it later would have what was meant for another.)
  static void _requireRole(int roleId) {
    if (!_exists(tableRoles, _memRoles, roleId)) throw ArgumentError('Role #$roleId not found.');
  }

  /// Throws for the first of [ids] that no role has.
  static void requireRoles(Iterable<int> ids) => ids.forEach(_requireRole);

  static void _requireGroup(int groupId) {
    if (!_exists(tableGroups, _memGroups, groupId)) throw ArgumentError('User group #$groupId not found.');
  }

  /// Changes what is given, and leaves the rest.
  static Map<String, dynamic> updateRole(int roleId, {String? name, String? description, List<String>? permissions, String? slug}) => atomically(() {
        _requireRole(roleId);
        final changes = {if (name != null) 'name': name, if (description != null) 'description': description, if (slug != null) 'slug': normalizeSlug(slug)};
        if (changes.isNotEmpty) {
          Db.hasConnection ? Db.table(tableRoles).where('id', roleId).update(changes) : _memRoles[roleId]!.addAll(changes);
        }
        if (permissions != null) setRolePermissions(roleId, permissions);
        return listRoles().firstWhere((r) => r['id'] == roleId);
      });

  /// False when there was none.
  static bool deleteRole(int roleId) => atomically(() {
        if (!_exists(tableRoles, _memRoles, roleId)) return false;
        if (Db.hasConnection) {
          _forget(tableRoles, roleId);
          Db.table(tableRoles).where('id', roleId).delete();
          return true;
        }
        _memRoles.remove(roleId);
        _memRolePerms.remove(roleId);
        for (final s in [..._memGroupRoles.values, ..._memUserRoles.values]) {
          s.remove(roleId);
        }
        return true;
      });

  static void setRolePermissions(int roleId, List<String> permissions) {
    final clean = normalizeList(permissions);
    atomically(() {
      _requireRole(roleId);
      if (!Db.hasConnection) {
        _memRolePerms[roleId] = clean.toSet();
        return;
      }
      Db.table(tableRolePermissions).where('role_id', roleId).delete();
      for (final k in clean) {
        Db.table(tableRolePermissions).insert({'role_id': roleId, 'permission_key': k});
      }
    });
  }

  static List<String> rolePermissions(int roleId) {
    if (hasTables()) {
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
    if (hasTables()) {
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

  /// Makes a group, or changes the one that has this slug.
  static Map<String, dynamic> createUserGroup(
    String slug,
    String name, {
    String description = '',
  }) {
    final cleanSlug = normalizeSlug(slug);
    if (cleanSlug.isEmpty) throw ArgumentError('User group slug cannot be empty');
    final id = atomically(() => _save(tableGroups, _memGroups, cleanSlug, name, description));
    return {'id': id, 'slug': cleanSlug, 'name': name, 'description': description};
  }

  /// Changes what is given, and leaves the rest.
  static void updateUserGroup(int groupId, {String? name, String? description, String? slug}) => atomically(() {
        _requireGroup(groupId);
        final changes = {if (name != null) 'name': name, if (description != null) 'description': description, if (slug != null) 'slug': normalizeSlug(slug)};
        if (changes.isEmpty) return;
        Db.hasConnection ? Db.table(tableGroups).where('id', groupId).update(changes) : _memGroups[groupId]!.addAll(changes);
      });

  /// All or none: an id that no role has is refused before anything changes.
  static void setGroupRoles(int groupId, List<int> roleIds) => atomically(() {
        _requireGroup(groupId);
        requireRoles(roleIds);
        if (!Db.hasConnection) {
          _memGroupRoles[groupId] = {...roleIds};
          return;
        }
        Db.table(tableGroupRoles).where('group_id', groupId).delete();
        for (final id in roleIds.toSet()) {
          Db.table(tableGroupRoles).insert({'group_id': groupId, 'role_id': id});
        }
      });

  static void setGroupMembers(int groupId, List<String> userIds) => atomically(() {
        _requireGroup(groupId);
        if (!Db.hasConnection) {
          _memGroupMembers[groupId] = {...userIds};
          return;
        }
        Db.table(tableGroupMembers).where('group_id', groupId).delete();
        for (final id in userIds.toSet()) {
          Db.table(tableGroupMembers).insert({'group_id': groupId, 'user_id': id});
        }
      });

  /// False when there was none.
  static bool deleteUserGroup(int groupId) => atomically(() {
        if (!_exists(tableGroups, _memGroups, groupId)) return false;
        if (Db.hasConnection) {
          _forget(tableGroups, groupId);
          Db.table(tableGroups).where('id', groupId).delete();
          return true;
        }
        _memGroups.remove(groupId);
        _memGroupMembers.remove(groupId);
        _memGroupRoles.remove(groupId);
        return true;
      });

  /// Puts a row in a table that says what belongs together, unless it is there.
  static void _link(String table, Map<String, Object> row) {
    final same = Db.table(table);
    row.forEach(same.where);
    if (!same.exists()) Db.table(table).insert(row);
  }

  static void _unlink(String table, Map<String, Object> row) {
    final same = Db.table(table);
    row.forEach(same.where);
    same.delete();
  }

  static void assignRoleToGroup(int groupId, int roleId) => atomically(() {
        _requireGroup(groupId);
        _requireRole(roleId);
        Db.hasConnection
            ? _link(tableGroupRoles, {'group_id': groupId, 'role_id': roleId})
            : _memGroupRoles.putIfAbsent(groupId, () => <int>{}).add(roleId);
      });

  static void removeRoleFromGroup(int groupId, int roleId) => atomically(() {
        Db.hasConnection ? _unlink(tableGroupRoles, {'group_id': groupId, 'role_id': roleId}) : _memGroupRoles[groupId]?.remove(roleId);
      });

  static void addUserToGroup(int groupId, dynamic userId) => atomically(() {
        _requireGroup(groupId);
        Db.hasConnection
            ? _link(tableGroupMembers, {'group_id': groupId, 'user_id': '$userId'})
            : _memGroupMembers.putIfAbsent(groupId, () => <String>{}).add('$userId');
      });

  static void removeUserFromGroup(int groupId, dynamic userId) => atomically(() {
        Db.hasConnection ? _unlink(tableGroupMembers, {'group_id': groupId, 'user_id': '$userId'}) : _memGroupMembers[groupId]?.remove('$userId');
      });

  static void assignRoleToUser(dynamic userId, int roleId) => atomically(() {
        _requireRole(roleId);
        Db.hasConnection ? _link(tableUserRoles, {'user_id': '$userId', 'role_id': roleId}) : _memUserRoles.putIfAbsent('$userId', () => <int>{}).add(roleId);
      });

  static List<Map<String, dynamic>> listUserGroups() {
    if (hasTables()) {
      final known = _ids(tableRoles);
      return Db.table(tableGroups).orderBy('name').get().map((g) {
        final gid = (g['id'] as num).toInt();
        final roleIds = Db.table(tableGroupRoles)
            .where('group_id', gid)
            .get()
            .map((r) => (r['role_id'] as num).toInt())
            .where(known.contains) // (not those of a role that is gone)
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
    final stored = hasTables();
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

  static Set<int> _ids(String table) => {for (final r in Db.table(table).select(['id']).get()) (r['id'] as num).toInt()};

  /// The roles somebody has, that exist: a row of a role or a group that is gone gives nobody a permission.
  static List<int> _dbUserRoleIds(String uid) {
    final ids = <int>{};
    for (final r in Db.table(tableUserRoles).where('user_id', uid).get()) {
      ids.add((r['role_id'] as num).toInt());
    }
    final groupIds = Db.table(tableGroupMembers)
        .where('user_id', uid)
        .get()
        .map((r) => (r['group_id'] as num).toInt())
        .where(_ids(tableGroups).contains)
        .toList();
    if (groupIds.isNotEmpty) {
      for (final gr in Db.table(tableGroupRoles).whereIn('group_id', groupIds).get()) {
        ids.add((gr['role_id'] as num).toInt());
      }
    }
    return ids.isEmpty ? const [] : ids.intersection(_ids(tableRoles)).toList();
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
