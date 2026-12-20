/// Hardened Validator returning only validated keys and throwing ValidationError (HTTP 422).
/// H-23: Numeric comparison for min/max/between with integer/numeric rules; unknown rules throw ArgumentError.
library;

import '../core/errors.dart';
import '../db/db.dart';

class Validator {
  static const Set<String> _knownRules = {
    'required', 'nullable', 'string', 'integer', 'int', 'numeric',
    'boolean', 'bool', 'array', 'list', 'email', 'url', 'min', 'max',
    'between', 'in', 'not_in', 'regex', 'alpha', 'alpha_num', 'confirmed',
    'uuid', 'date', 'same', 'different', 'unique', 'exists',
  };

  /// Validates [data] against [rules] (pipe-separated strings or lists of rule strings).
  /// Returns ONLY the validated keys; throws [ValidationError] (422) on failure.
  static Map<String, dynamic> validate(
    Map<String, dynamic> data,
    Map<String, dynamic> rules,
  ) {
    final errors = <String, List<String>>{};
    final validated = <String, dynamic>{};

    rules.forEach((field, rawRuleSpec) {
      final ruleList = rawRuleSpec is List
          ? rawRuleSpec.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList()
          : rawRuleSpec.toString().split('|').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

      // Pre-validate every rule name (H-23: unknown rules MUST throw)
      final ruleNames = <String>{};
      for (final r in ruleList) {
        final name = r.contains(':') ? r.substring(0, r.indexOf(':')).trim() : r;
        if (!_knownRules.contains(name)) {
          throw ArgumentError('Unknown validation rule "$name" on field "$field"');
        }
        ruleNames.add(name);
      }

      final isNumericField = ruleNames.contains('integer') ||
          ruleNames.contains('int') ||
          ruleNames.contains('numeric');
      final isNullable = ruleNames.contains('nullable');
      final isRequired = ruleNames.contains('required');

      final present = data.containsKey(field);
      final value = data[field];
      final isEmptyVal = value == null ||
          (value is String && value.trim().isEmpty) ||
          (value is List && value.isEmpty);

      if (isEmptyVal) {
        if (isRequired) {
          errors.putIfAbsent(field, () => []).add('The $field field is required.');
        } else if (present && isNullable) {
          validated[field] = null;
        }
        return;
      }

      final fieldErrors = <String>[];
      var coerced = value;

      for (final r in ruleList) {
        final colon = r.indexOf(':');
        final name = colon >= 0 ? r.substring(0, colon).trim() : r;
        final param = colon >= 0 ? r.substring(colon + 1).trim() : '';

        switch (name) {
          case 'required':
          case 'nullable':
            break;
          case 'string':
            if (value is! String) {
              fieldErrors.add('The $field field must be a string.');
            }
          case 'integer':
          case 'int':
            final parsed = _parseInt(value);
            if (parsed == null) {
              fieldErrors.add('The $field field must be an integer.');
            } else {
              coerced = parsed;
            }
          case 'numeric':
            final parsed = _parseNum(value);
            if (parsed == null) {
              fieldErrors.add('The $field field must be a number.');
            } else {
              coerced = parsed;
            }
          case 'boolean':
          case 'bool':
            if (value is bool) {
              coerced = value;
            } else if (value == 1 || value == '1' || value == 'true') {
              coerced = true;
            } else if (value == 0 || value == '0' || value == 'false') {
              coerced = false;
            } else {
              fieldErrors.add('The $field field must be a boolean.');
            }
          case 'array':
          case 'list':
            if (value is! List) {
              fieldErrors.add('The $field field must be a list.');
            }
          case 'email':
            if (value is! String ||
                !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(value.trim())) {
              fieldErrors.add('The $field field must be a valid email address.');
            }
          case 'url':
            final uri = value is String ? Uri.tryParse(value.trim()) : null;
            if (uri == null ||
                (uri.scheme != 'http' && uri.scheme != 'https') ||
                uri.host.isEmpty) {
              fieldErrors.add('The $field field must be a valid HTTP/HTTPS URL.');
            }
          case 'min':
            final minVal = double.tryParse(param);
            if (minVal == null) {
              throw ArgumentError('Invalid min parameter "$param"');
            }
            if (isNumericField) {
              final n = _parseNum(value);
              if (n == null || n < minVal) {
                fieldErrors.add('The $field field must be at least $param.');
              }
            } else if (value is String && value.length < minVal) {
              fieldErrors.add('The $field field must be at least $param characters.');
            } else if (value is List && value.length < minVal) {
              fieldErrors.add('The $field field must have at least $param items.');
            } else if (value is num && value < minVal) {
              fieldErrors.add('The $field field must be at least $param.');
            } else if (value is! String && value is! List && value is! num) {
              fieldErrors.add('The $field field has no size.');
            }
          case 'max':
            final maxVal = double.tryParse(param);
            if (maxVal == null) {
              throw ArgumentError('Invalid max parameter "$param"');
            }
            if (isNumericField) {
              final n = _parseNum(value);
              if (n == null || n > maxVal) {
                fieldErrors.add('The $field field may not be greater than $param.');
              }
            } else if (value is String && value.length > maxVal) {
              fieldErrors.add('The $field field may not exceed $param characters.');
            } else if (value is List && value.length > maxVal) {
              fieldErrors.add('The $field field may not have more than $param items.');
            } else if (value is num && value > maxVal) {
              fieldErrors.add('The $field field may not be greater than $param.');
            } else if (value is! String && value is! List && value is! num) {
              fieldErrors.add('The $field field has no size.');
            }
          case 'between':
            final bounds = param.split(',').map((s) => double.tryParse(s.trim())).toList();
            if (bounds.length != 2 || bounds[0] == null || bounds[1] == null) {
              throw ArgumentError('Invalid between parameter "$param"');
            }
            final lo = bounds[0]!;
            final hi = bounds[1]!;
            if (isNumericField) {
              final n = _parseNum(value);
              if (n == null || n < lo || n > hi) {
                fieldErrors.add('The $field field must be between ${bounds[0]} and ${bounds[1]}.');
              }
            } else if (value is String && (value.length < lo || value.length > hi)) {
              fieldErrors.add('The $field length must be between $lo and $hi.');
            } else if (value is List && (value.length < lo || value.length > hi)) {
              fieldErrors.add('The $field count must be between $lo and $hi.');
            } else if (value is num && (value < lo || value > hi)) {
              fieldErrors.add('The $field field must be between $lo and $hi.');
            } else if (value is! String && value is! List && value is! num) {
              fieldErrors.add('The $field field has no size.');
            }
          case 'in':
            final allowed = param.split(',').map((s) => s.trim()).toSet();
            if (!allowed.contains(value.toString())) {
              fieldErrors.add('The selected $field is invalid.');
            }
          case 'not_in':
            final banned = param.split(',').map((s) => s.trim()).toSet();
            if (banned.contains(value.toString())) {
              fieldErrors.add('The selected $field is invalid.');
            }
          case 'regex':
            if (value is! String || !RegExp(param).hasMatch(value)) {
              fieldErrors.add('The $field format is invalid.');
            }
          case 'alpha':
            if (value is! String || !RegExp(r'^[a-zA-Z]+$').hasMatch(value)) {
              fieldErrors.add('The $field field must contain only letters.');
            }
          case 'alpha_num':
            if (value is! String || !RegExp(r'^[a-zA-Z0-9]+$').hasMatch(value)) {
              fieldErrors.add('The $field field must be alphanumeric.');
            }
          case 'confirmed':
            if (data['${field}_confirmation'] != value) {
              fieldErrors.add('The $field confirmation does not match.');
            }
          case 'same':
            if (data[param] != value) {
              fieldErrors.add('The $field and $param must match.');
            }
          case 'different':
            if (data[param] == value) {
              fieldErrors.add('The $field and $param must be different.');
            }
          case 'uuid':
            if (value is! String ||
                !RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')
                    .hasMatch(value)) {
              fieldErrors.add('The $field field must be a valid UUID.');
            }
          case 'date':
            if (value is! String || DateTime.tryParse(value) == null) {
              fieldErrors.add('The $field field must be a valid date.');
            }
          case 'unique':
            final parts = param.split(',');
            final table = parts[0].trim();
            final col = parts.length > 1 ? parts[1].trim() : field;
            // V-24: fail closed — a DB rule must never silently pass when no
            // database is connected.
            if (!Db.hasConnection) {
              throw StateError('Validator rule "unique" requires an active database connection');
            }
            if (Db.table(table).where(col, value).exists()) {
              fieldErrors.add('The $field has already been taken.');
            }
          case 'exists':
            final parts = param.split(',');
            final table = parts[0].trim();
            final col = parts.length > 1 ? parts[1].trim() : field;
            if (!Db.hasConnection) {
              throw StateError('Validator rule "exists" requires an active database connection');
            }
            if (!Db.table(table).where(col, value).exists()) {
              fieldErrors.add('The selected $field does not exist.');
            }
        }
      }

      if (fieldErrors.isNotEmpty) {
        errors[field] = fieldErrors;
      } else {
        validated[field] = coerced;
      }
    });

    if (errors.isNotEmpty) {
      throw ValidationError(errors);
    }
    return validated;
  }

  static int? _parseInt(dynamic v) {
    if (v is int) return v;
    if (v is String && RegExp(r'^-?\d+$').hasMatch(v.trim())) {
      return int.tryParse(v.trim());
    }
    return null;
  }

  static num? _parseNum(dynamic v) {
    final n = v is num ? v : (v is String ? num.tryParse(v.trim()) : null);
    return n != null && n.isFinite ? n : null; // NaN is neither too small nor too large
  }
}

Map<String, dynamic> validate(
  Map<String, dynamic> data,
  Map<String, dynamic> rules,
) =>
    Validator.validate(data, rules);
