/// The items of the admin console, described for its page: titles, types, and an input for each parameter.
library;

import '../compiler/analyzer.dart';
import '../http/router.dart';
import '../runtime/server_registry.dart';
import 'admin_registry.dart';

class AdminItem {
  static const views = {'table', 'stats', 'chart', 'log', 'detail', 'form', 'import', 'action', 'custom'};
  static const _reads = {'table', 'stats', 'chart', 'log', 'detail'};

  /// What `invoke` takes: `rpc:<function>`, `ep:<endpoint function>`, or the id of a registered item.
  final String id;
  final String kind;
  final String name;
  final AdminAnn meta;
  final List<ParamDef> params;
  final AuthAnn? auth;
  final List<PermissionAnn> permissions;
  final String docSummary;
  final EndpointRoute? endpoint;

  const AdminItem._(this.id, this.kind, this.name, this.meta, this.params,
      {this.auth, this.permissions = const [], this.docSummary = '', this.endpoint});

  static List<AdminItem> all(LynRouter router, ServerRegistry rpc) => [
        for (final e in router.endpoints)
          if (e.admin != null)
            AdminItem._('ep:${e.name}', 'endpoint', e.name, e.admin!, e.params,
                auth: e.auth, permissions: e.permissions, docSummary: e.docSummary, endpoint: e),
        for (final f in rpc.all.values)
          if (f.admin != null)
            AdminItem._('rpc:${f.name}', 'rpc', f.name, f.admin!, f.params,
                auth: f.auth, permissions: f.permissions, docSummary: f.docSummary),
        for (final r in AdminRegistry.items.values) AdminItem._(r.id, 'registered', r.name, r.meta, r.params),
      ]..removeWhere((i) => i.meta.hidden);

  /// Abilities and permissions that its user needs. Null stands for "signed in".
  List<String?> get needs => [
        if (meta.ability.isNotEmpty) meta.ability,
        if (auth != null) auth!.ability,
        for (final p in permissions) if (p.enforce) p.key,
      ];

  static String slug(String text) {
    final s = text.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
    return const {'', 'overview', 'rbac', 'docs'}.contains(s) ? 'group-$s' : s;
  }

  static String humanize(String name) {
    final words = name.replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]} ${m[2]}').replaceAll(RegExp(r'[_.:-]+'), ' ').trim();
    return words.isEmpty ? name : words[0].toUpperCase() + words.substring(1);
  }

  Map<String, dynamic> toMap() {
    final inputs = [for (final p in params) if (p.type != 'LynRequest') _input(p)];
    final type = views.contains(meta.view) ? meta.view : 'custom';
    final method = endpoint == null || endpoint!.methods.contains('GET') ? 'GET' : endpoint!.methods.first;
    final waits = inputs.any((i) => i['required'] == true && (i['default'] == null || i['default'] == ''));
    return {
      'id': id,
      'kind': kind,
      'name': name,
      if (endpoint != null) ...{
        'pattern': endpoint!.pattern,
        'methods': endpoint!.methods,
        'method': method,
        'placeholders': endpoint!.paramNames,
      },
      'group': meta.group,
      'groupSlug': slug(meta.group),
      'label': meta.label.isNotEmpty ? meta.label : humanize(name),
      'view': meta.view,
      'type': type,
      'description': meta.description.isNotEmpty ? meta.description : docSummary,
      'needs': needs.map((n) => n ?? 'signed in').toSet().toList(),
      'ability': meta.ability,
      'icon': meta.icon,
      'order': meta.order,
      'confirm': meta.confirm,
      'confirmMessage': meta.confirmMessage,
      'columns': meta.columns,
      'sampleHeaders': meta.sampleHeaders,
      'submitLabel': meta.submitLabel,
      'exportCsv': meta.exportCsv,
      'doc': meta.doc,
      // Only what reads, and has all it needs, runs by itself when its tab opens
      'autoLoad': _reads.contains(type) && method == 'GET' && !waits,
      'hasUpload': inputs.any((i) => i['input'] == 'file'),
      'params': inputs,
    };
  }

  Map<String, dynamic> _input(ParamDef p) {
    final field = meta.fields[p.name] ?? const <String, dynamic>{};
    final optional = p.defaultExpr != null || p.isOptionalPositional || (p.isNamed && !p.isRequired) || p.type.endsWith('?') || p.type == 'dynamic';
    final options = [for (final o in field['options'] is List ? field['options'] as List : const []) '$o'];
    return {
      'label': humanize(p.name),
      'required': !optional,
      ...field,
      'name': p.name,
      'type': p.type,
      'input': options.isNotEmpty ? 'select' : _inputType(p, field['type']),
      'options': options,
      'default': field['default'] ?? _literal(p.defaultExpr),
      'nullable': p.type.endsWith('?') || p.type == 'dynamic',
    };
  }

  static const _inputTypes = {
    'text', 'number', 'email', 'password', 'url', 'tel', 'date', 'time', 'datetime-local', 'color', 'checkbox', 'textarea', 'json', 'file',
  };

  static String _inputType(ParamDef p, Object? wanted) {
    if (_inputTypes.contains(wanted)) return wanted as String;
    final type = p.type.replaceAll('?', '');
    if (type == 'bool') return 'checkbox';
    if (const {'int', 'double', 'num'}.contains(type)) return 'number';
    if (type == 'UploadedFile') return 'file';
    if (type != 'String' && type != 'dynamic') return 'json';
    final name = p.name.replaceAllMapped(RegExp('([a-z])([A-Z])'), (m) => '${m[1]}_${m[2]}').toLowerCase();
    if (RegExp('password|secret|token').hasMatch(name)) return 'password';
    if (name.contains('email')) return 'email';
    if (RegExp(r'(^|_)date$').hasMatch(name)) return 'date';
    if (RegExp(r'(^|_)(body|content|description|notes|bio|message|reason)$').hasMatch(name)) return 'textarea';
    return 'text';
  }

  /// The value of a simple Dart literal. Any other default is the function's own business.
  static Object? _literal(String? code) {
    final c = code?.trim() ?? '';
    if (c == 'true') return true;
    if (c == 'false') return false;
    final string = RegExp(r'''^(?:'([^'\\$]*)'|"([^"\\$]*)")$''').firstMatch(c);
    return string == null ? num.tryParse(c) : string[1] ?? string[2];
  }
}
