/// Hardened ActiveRecord ORM Model with fail-closed mass assignment (H-21, #9, #20),
/// strict relation dispatch (#21), casts, hidden columns, dirty tracking, soft deletes,
/// and N+1-free batched eager loading (`with(...)`).
library;

import 'dart:convert';
import '../core/errors.dart';
import 'db.dart';
import 'query.dart';

enum RelationKind { hasOne, hasMany, belongsTo, belongsToMany }

class RelationDef<R extends Model> {
  final RelationKind kind;
  final R Function() factory;
  final String foreignKey;
  final String localKey;
  final String? pivotTable;
  final String? relatedPivotKey;

  const RelationDef({
    required this.kind,
    required this.factory,
    required this.foreignKey,
    required this.localKey,
    this.pivotTable,
    this.relatedPivotKey,
  });
}

abstract class Model {
  String get table;
  String get primaryKey => 'id';
  List<String> get fillable => const [];

  /// H-21 & #20: Mass assignment is CLOSED by default (`['*']`).
  List<String> get guarded => const ['*'];
  List<String> get hidden => const [];
  Map<String, String> get casts => const {};
  bool get softDeletes => false;
  bool get timestamps => false;

  /// Finding #21: ONLY explicitly declared typed relations can be eager-loaded or resolved!
  Map<String, RelationDef> get relations => const {};

  final Map<String, dynamic> _attributes = {};
  final Map<String, dynamic> _original = {};
  final Map<String, dynamic> _loadedRelations = {};
  bool exists = false;

  dynamic get id => _attributes[primaryKey];

  /// Strict, case-insensitive, trimmed mass-assignment guard (H-21 & finding #9).
  bool isFillable(String rawKey) {
    // Reject keys with leading/trailing whitespace or non-identifier characters (#9)
    if (rawKey != rawKey.trim() || !Db.validIdentifier(rawKey)) return false;
    final lower = rawKey.toLowerCase();
    final fillSet = fillable.map((e) => e.trim().toLowerCase()).toSet();
    if (fillSet.isNotEmpty) {
      return fillSet.contains(lower);
    }
    final guardSet = guarded.map((e) => e.trim().toLowerCase()).toSet();
    if (guardSet.contains('*') || guardSet.contains(lower)) return false;
    return true;
  }

  void fill(Map<String, dynamic> data) {
    data.forEach((k, v) {
      if (isFillable(k)) {
        _attributes[k] = _castIn(k, v);
      }
    });
  }

  void hydrate(Map<String, dynamic> row) {
    _attributes
      ..clear()
      ..addAll(row.map((k, v) => MapEntry(k, _castOut(k, v))));
    _original
      ..clear()
      ..addAll(_attributes);
    exists = true;
  }

  dynamic operator [](String key) {
    if (_attributes.containsKey(key)) return _attributes[key];
    if (_loadedRelations.containsKey(key)) return _loadedRelations[key];
    return null;
  }

  void operator []=(String key, dynamic value) {
    if (!Db.validIdentifier(key)) {
      throw ArgumentError('Invalid column name "$key"');
    }
    _attributes[key] = value;
  }

  Map<String, dynamic> get dirty {
    final out = <String, dynamic>{};
    _attributes.forEach((k, v) {
      if (!_original.containsKey(k) || _original[k] != v) {
        out[k] = v;
      }
    });
    return out;
  }

  bool get isDirty => dirty.isNotEmpty;

  void save() {
    final now = DateTime.now().toUtc().toIso8601String();
    if (timestamps) {
      _attributes['updated_at'] = now;
      if (!exists && !_attributes.containsKey('created_at')) {
        _attributes['created_at'] = now;
      }
    }
    if (!exists) {
      final payload = _serializeMap(_attributes);
      final newId = Db.table(table).insertGetId(payload);
      if (!_attributes.containsKey(primaryKey) || _attributes[primaryKey] == null) {
        _attributes[primaryKey] = newId;
      }
      exists = true;
    } else if (isDirty) {
      final payload = _serializeMap(dirty);
      Db.table(table).where(primaryKey, id).update(payload);
    }
    _original
      ..clear()
      ..addAll(_attributes);
  }

  void delete() {
    if (!exists || id == null) return;
    if (softDeletes) {
      final now = DateTime.now().toUtc().toIso8601String();
      _attributes['deleted_at'] = now;
      Db.table(table).where(primaryKey, id).update({'deleted_at': now});
    } else {
      Db.table(table).where(primaryKey, id).delete();
      exists = false;
    }
  }

  void restore() {
    if (!softDeletes || id == null) return;
    _attributes['deleted_at'] = null;
    Db.table(table).where(primaryKey, id).update({'deleted_at': null});
    exists = true;
  }

  void forceDelete() {
    if (id == null) return;
    Db.table(table).where(primaryKey, id).delete();
    exists = false;
  }

  Map<String, dynamic> toMap() {
    final hiddenSet = hidden.map((e) => e.toLowerCase()).toSet();
    final out = <String, dynamic>{};
    _attributes.forEach((k, v) {
      if (!hiddenSet.contains(k.toLowerCase())) out[k] = v;
    });
    _loadedRelations.forEach((k, v) {
      if (v is Model) {
        out[k] = v.toMap();
      } else if (v is List<Model>) {
        out[k] = v.map((m) => m.toMap()).toList();
      } else {
        out[k] = v;
      }
    });
    return out;
  }

  Map<String, dynamic> toJson() => toMap();

  dynamic _castIn(String key, dynamic v) => _castOut(key, v);

  dynamic _castOut(String key, dynamic v) {
    if (v == null) return null;
    final c = casts[key];
    if (c == null) return v;
    switch (c) {
      case 'int':
      case 'integer':
        return v is int ? v : int.tryParse(v.toString()) ?? 0;
      case 'double':
      case 'float':
        return v is num ? v.toDouble() : double.tryParse(v.toString()) ?? 0.0;
      case 'bool':
      case 'boolean':
        return v == true || v == 1 || v == '1' || v == 'true';
      case 'json':
        return v is String ? jsonDecode(v) : v;
      default:
        return v;
    }
  }

  Map<String, dynamic> _serializeMap(Map<String, dynamic> src) {
    final out = <String, dynamic>{};
    src.forEach((k, v) {
      if (casts[k] == 'json' && v != null && v is! String) {
        out[k] = jsonEncode(v);
      } else {
        out[k] = v;
      }
    });
    return out;
  }

  static ModelQuery<T> query<T extends Model>(T Function() factory) =>
      ModelQuery<T>(factory);

  static T create<T extends Model>(
    T Function() factory,
    Map<String, dynamic> attributes,
  ) {
    final m = factory();
    m.fill(attributes);
    m.save();
    return m;
  }

  static T? find<T extends Model>(T Function() factory, dynamic id) {
    final proto = factory();
    return ModelQuery<T>(factory).where(proto.primaryKey, id).first();
  }

  static T findOrFail<T extends Model>(T Function() factory, dynamic id) {
    final found = find<T>(factory, id);
    if (found == null) {
      throw RpcError('${factory().table} #$id not found', 404);
    }
    return found;
  }
}

class ModelQuery<T extends Model> {
  final T Function() _factory;
  final T _proto;
  late final Query _query;
  final List<String> _withRelations = [];
  bool _includeTrashed = false;

  ModelQuery(this._factory) : _proto = _factory() {
    _query = Db.table(_proto.table);
  }

  ModelQuery<T> where(String col, dynamic opOrVal, [dynamic val = WhereValue.notGiven]) {
    _query.where(col, opOrVal, val);
    return this;
  }

  ModelQuery<T> whereIn(String col, List<dynamic> vals) {
    _query.whereIn(col, vals);
    return this;
  }

  ModelQuery<T> orderBy(String col, [String dir = 'ASC']) {
    _query.orderBy(col, dir);
    return this;
  }

  ModelQuery<T> limit(int n) {
    _query.limit(n);
    return this;
  }

  ModelQuery<T> offset(int n) {
    _query.offset(n);
    return this;
  }

  ModelQuery<T> withTrashed() {
    _includeTrashed = true;
    return this;
  }

  /// Registers eager-loaded relation(s); validates every relation name strictly (#21).
  ModelQuery<T> withRelations(List<String> names) {
    for (final n in names) {
      final root = n.split('.').first;
      if (!_proto.relations.containsKey(root)) {
        throw ArgumentError('Unknown relation "$n" on model ${_proto.table} (#21)');
      }
      _withRelations.add(n);
    }
    return this;
  }

  List<T> get() {
    if (_proto.softDeletes && !_includeTrashed) {
      _query.whereNull('deleted_at');
    }
    final rows = _query.get();
    final models = rows.map((r) => _factory()..hydrate(r)).toList();
    if (models.isNotEmpty && _withRelations.isNotEmpty) {
      _eagerLoad(models);
    }
    return models;
  }

  T? first() {
    limit(1);
    final list = get();
    return list.isEmpty ? null : list.first;
  }

  int count() {
    if (_proto.softDeletes && !_includeTrashed) {
      _query.whereNull('deleted_at');
    }
    return _query.count();
  }

  /// N+1-free batched eager loading across hasOne / hasMany / belongsTo / belongsToMany.
  void _eagerLoad(List<T> models) {
    for (final relName in _withRelations) {
      final def = _proto.relations[relName];
      if (def == null) continue;
      final keys = models
          .map((m) => m[def.localKey])
          .where((k) => k != null)
          .toSet()
          .toList();
      if (keys.isEmpty) continue;

      if (def.kind == RelationKind.hasOne || def.kind == RelationKind.hasMany) {
        final relatedProto = def.factory();
        final relRows = Db.table(relatedProto.table)
            .whereIn(def.foreignKey, keys)
            .get();
        final grouped = <dynamic, List<Model>>{};
        for (final r in relRows) {
          final m = def.factory()..hydrate(r);
          grouped.putIfAbsent(m[def.foreignKey], () => []).add(m);
        }
        for (final parent in models) {
          final list = grouped[parent[def.localKey]] ?? <Model>[];
          parent._loadedRelations[relName] =
              def.kind == RelationKind.hasOne ? (list.isEmpty ? null : list.first) : list;
        }
      } else if (def.kind == RelationKind.belongsTo) {
        final relatedProto = def.factory();
        final relRows = Db.table(relatedProto.table)
            .whereIn(def.foreignKey, keys)
            .get();
        final byId = <dynamic, Model>{};
        for (final r in relRows) {
          final m = def.factory()..hydrate(r);
          byId[m[def.foreignKey]] = m;
        }
        for (final child in models) {
          child._loadedRelations[relName] = byId[child[def.localKey]];
        }
      } else if (def.kind == RelationKind.belongsToMany &&
          def.pivotTable != null &&
          def.relatedPivotKey != null) {
        final relatedProto = def.factory();
        final pivotRows = Db.table(def.pivotTable!)
            .whereIn(def.foreignKey, keys)
            .get();
        final relIds = pivotRows
            .map((p) => p[def.relatedPivotKey!])
            .where((k) => k != null)
            .toSet()
            .toList();
        final relRows = relIds.isEmpty
            ? <Map<String, dynamic>>[]
            : Db.table(relatedProto.table)
                .whereIn(relatedProto.primaryKey, relIds)
                .get();
        final byRelId = {
          for (final r in relRows)
            r[relatedProto.primaryKey]: def.factory()..hydrate(r),
        };
        final grouped = <dynamic, List<Model>>{};
        for (final p in pivotRows) {
          final relModel = byRelId[p[def.relatedPivotKey!]];
          if (relModel != null) {
            grouped.putIfAbsent(p[def.foreignKey], () => []).add(relModel);
          }
        }
        for (final parent in models) {
          parent._loadedRelations[relName] =
              grouped[parent[def.localKey]] ?? <Model>[];
        }
      }
    }
  }
}
