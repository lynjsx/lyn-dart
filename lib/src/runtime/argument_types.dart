/// Values that come from a browser or another program, as the types that a function's parameters name.
library;

import '../compiler/analyzer.dart';
import '../core/errors.dart';
import '../http/request.dart';

class ArgumentTypes {
  /// [value] as the parameter type [rawType], or an [RpcError] (400) that says what it must be. Types of the app's own are
  /// left to Dart.
  static dynamic convert(String name, String rawType, dynamic value) {
    final type = rawType.replaceAll(RegExp(r'\s+'), '');
    final base = type.endsWith('?') ? type.substring(0, type.length - 1) : type;
    if (value == null) {
      if (type.endsWith('?') || type == 'dynamic') return null;
      throw RpcError('Argument "$name" cannot be null (expected $base)', 400);
    }
    Never refuse(String wanted) => throw RpcError('Argument "$name" must be $wanted', 400);
    List<T> list<T>() {
      if (value is! List) refuse('a JSON array');
      final item = base.substring(5, base.length - 1);
      return [for (final (i, v) in value.indexed) convert('$name[$i]', item, v) as T];
    }

    switch (base) {
      case 'int':
        if (value is int) return value;
        if (value is double && value == value.truncateToDouble() && value.abs() <= 9007199254740992) return value.toInt();
        if (value is String && RegExp(r'^-?\d+$').hasMatch(value.trim())) return int.tryParse(value.trim()) ?? refuse('int');
        return refuse('int');
      case 'double' || 'num':
        final n = value is num ? value : (value is String ? num.tryParse(value.trim()) : null);
        if (n == null || !n.isFinite) return refuse(base);
        return base == 'double' ? n.toDouble() : n;
      case 'bool':
        return switch (value) {
          true || 1 || 'true' || '1' => true,
          false || 0 || 'false' || '0' => false,
          _ => refuse('bool'),
        };
      case 'String':
        return value is String || value is num || value is bool ? '$value' : refuse('String');
      case 'Dict' || 'Map<String,dynamic>' || 'Map<String,Object?>' || 'Map':
        return value is Map ? Map<String, dynamic>.from(value) : refuse('a JSON object');
      case 'List<String>':
        return list<String>();
      case 'List<int>':
        return list<int>();
      case 'List<double>':
        return list<double>();
      case 'List<num>':
        return list<num>();
      case 'List<bool>':
        return list<bool>();
      case 'List<Dict>' || 'List<Map<String,dynamic>>':
        return list<Map<String, dynamic>>();
      default:
        if (base.startsWith('List') && value is! List) return refuse('a JSON array');
        return value;
    }
  }
}

List<String>? _allOf(LynRequest req, String name) =>
    Uri(query: req.rawUri.split('?').skip(1).join('?').split('#').first).queryParametersAll[name];

/// The props of a page, from its path and the query string, as the types that its parameters name.
class PageArgs {
  static final _fromUrl = RegExp(r'^(?:(?:String|int|double|num|bool)\??|List<(?:String|int|double|num|bool)>\??|dynamic)$');

  /// What doesn't fit in the path is a page that doesn't exist, and in the query string a wrong request (400). With [lenient]
  /// it is as good as none. A parameter of another type (markup, a map) is never taken from a URL.
  static Map<String, dynamic> bind(LynRequest req, Map<String, String> path, List<ParamDef> params, {bool lenient = false}) {
    final out = <String, dynamic>{...req.query, ...path};
    for (final p in params) {
      if (!out.containsKey(p.name) || (params.length == 1 && p.name == 'props')) continue;
      final inPath = path.containsKey(p.name);
      final type = p.type.replaceAll(' ', '');
      if (!_fromUrl.hasMatch(type) || (!inPath && out[p.name] == '' && !type.startsWith('String'))) {
        out.remove(p.name);
        continue;
      }
      try {
        out[p.name] = ArgumentTypes.convert(p.name, type, type.startsWith('List') && !inPath ? _allOf(req, p.name) : out[p.name]);
      } on RpcError {
        if (!lenient && inPath) throw const NotFoundException();
        if (!lenient) rethrow;
        out.remove(p.name);
      }
    }
    return out;
  }
}

/// The parameters of an `@Route` function, by name: from the path, the query string, then the body (JSON, or a form).
class EndpointArgs {
  static Map<String, dynamic> bind(LynRequest req, List<ParamDef> params) {
    final out = <String, dynamic>{};
    Map<String, dynamic>? json;
    for (final p in params) {
      if (p.type == 'LynRequest') continue;
      if (p.type == 'UploadedFile' || p.type == 'UploadedFile?') {
        final file = req.file(p.name);
        if (file == null && !p.type.endsWith('?')) throw RpcError('Missing file "${p.name}"', 400);
        out[p.name] = file;
        continue;
      }
      final isList = p.type.startsWith('List');
      dynamic value;
      var given = true;
      if (req.routeParams.containsKey(p.name)) {
        value = req.routeParams[p.name];
      } else if (req.query.containsKey(p.name)) {
        value = isList ? _allOf(req, p.name) : req.query[p.name];
      } else if (req.isJson) {
        json ??= req.jsonMap();
        given = json.containsKey(p.name);
        value = json[p.name];
      } else {
        given = req.formFields.containsKey(p.name);
        value = isList && given ? [req.formFields[p.name]] : req.formFields[p.name];
      }
      // `?page=` is no number, and as good as none
      final text = p.type.startsWith('String');
      if (given && value == '' && !text && !req.routeParams.containsKey(p.name)) given = false;
      if (!given) {
        if (p.defaultExpr != null) continue;
        if (p.type.endsWith('?') || p.type == 'dynamic') {
          out[p.name] = null;
          continue;
        }
        throw RpcError('Missing parameter "${p.name}"', 400);
      }
      if (value == null && p.defaultExpr != null && !p.type.endsWith('?')) continue;
      try {
        out[p.name] = ArgumentTypes.convert(p.name, p.type, value);
      } on RpcError {
        // A path that doesn't fit is another URL, not a wrong request
        if (req.routeParams.containsKey(p.name)) throw const NotFoundException();
        rethrow;
      }
    }
    return out;
  }
}
