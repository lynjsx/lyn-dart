/// What the Admin Console shows: the endpoints and functions marked `@Admin`, those whose path or name says that they are
/// for administrators, and what the app registered. Each is described for the console's page: its tab, its type, and an
/// input for every parameter.
library;

import '../compiler/analyzer.dart';
import '../dev/studio.dart';
import '../http/router.dart';
import '../runtime/server_registry.dart';
import 'admin_registry.dart';

class AdminItem {
  static const views = {'table', 'stats', 'chart', 'log', 'detail', 'form', 'import', 'action', 'custom'};
  static const _reads = {'table', 'stats', 'chart', 'log', 'detail'};

  /// What `invoke` takes: `endpoint:GET:/path`, `rpc:<function>`, `admin_rpc:<function>` or `registered:<id>`.
  final String id;

  /// `endpoint` (called at its own URL), `rpc` (a public function), or `admin_rpc` (called through the console).
  final String kind;

  /// `attribute`, `convention` or `registered`.
  final String discovery;

  /// The function's name, or the id of a registered item.
  final String name;
  final AdminAnn meta;
  final List<ParamDef> params;
  final AuthAnn? auth;
  final List<PermissionAnn> permissions;
  final List<String> attributes;
  final String docSummary;
  final String file;
  final int line;
  final EndpointRoute? endpoint;

  const AdminItem._(this.id, this.kind, this.discovery, this.name, this.meta, this.params,
      {this.auth, this.permissions = const [], this.attributes = const [], this.docSummary = '', this.file = '', this.line = 0, this.endpoint});

  /// With [autoDiscover], also what isn't marked but [looksLikeAdmin]; with [includeAll], every endpoint and public function.
  static List<AdminItem> all(LynRouter router, ServerRegistry rpc, {bool autoDiscover = true, bool includeAll = false}) {
    bool looksIt(String name, String path, AuthAnn? auth) => autoDiscover && looksLikeAdmin(name, path: path, auth: auth);
    AdminAnn? found(String name, String path, AuthAnn? auth, String Function() group) =>
        includeAll || looksIt(name, path, auth) ? AdminAnn(group: group()) : null;
    return [
      for (final e in router.endpoints)
        if (e.admin ?? found(e.name, e.pattern, e.auth, () => _groupOfPath(e.pattern)) case final meta?)
          AdminItem._('endpoint:${_methodOf(e)}:${e.pattern}', 'endpoint', _by(e.admin, looksIt(e.name, e.pattern, e.auth)), e.name, meta, e.params,
              auth: e.auth, permissions: e.permissions, attributes: LynStudio.endpointGuards(e), docSummary: e.docSummary, //
              file: e.file, line: e.line, endpoint: e),
      for (final f in rpc.all.values)
        // (what only runs for another node of the app isn't for a page)
        if (!f.serviceOnly)
          if (f.admin ?? found(f.name, '', f.auth, () => _groupOfFile(f.file)) case final meta?)
            AdminItem._('${f.admin == null ? 'rpc' : 'admin_rpc'}:${f.name}', f.admin == null ? 'rpc' : 'admin_rpc', _by(f.admin, looksIt(f.name, '', f.auth)), f.name, meta,
                f.params,
                auth: f.auth, permissions: f.permissions, attributes: LynStudio.functionGuards(f), docSummary: f.docSummary, //
                file: f.file, line: f.line),
      for (final r in AdminRegistry.items.values)
        AdminItem._('registered:${r.id}', 'admin_rpc', 'registered', r.id, r.meta, r.params, file: 'AdminRegistry.register()'),
    ]..removeWhere((i) => i.meta.hidden);
  }

  static String _by(AdminAnn? marked, bool looksIt) => marked != null ? 'attribute' : (looksIt ? 'convention' : 'all');
  static String _methodOf(EndpointRoute e) => e.methods.contains('GET') ? 'GET' : e.methods.first;

  /// `/admin`, `/api/admin/...`, `admin_x`, `adminX`, or `@Auth('...admin...')`.
  static bool looksLikeAdmin(String name, {String path = '', AuthAnn? auth}) =>
      RegExp(r'^/(?:api/)?admin(?:/|$)|/admin/').hasMatch(path.toLowerCase()) ||
      RegExp(r'^admin(?:_|[A-Z])').hasMatch(name) ||
      (auth?.ability ?? '').toLowerCase().contains('admin');

  static String _groupOfPath(String path) {
    final parts = path.split('/').where((s) => s.isNotEmpty && !s.startsWith('{')).toList();
    while (parts.isNotEmpty && const {'api', 'admin'}.contains(parts.first.toLowerCase())) {
      parts.removeAt(0);
    }
    return parts.isEmpty ? 'General' : humanize(parts.first);
  }

  static String _groupOfFile(String file) {
    final name = file.split('/').last.split('.').first;
    return const {'', '<dart>', 'admin', 'api', 'actions', 'index'}.contains(name.toLowerCase()) ? 'General' : humanize(name);
  }

  /// Abilities and permissions that its user needs. Null stands for "signed in".
  List<String?> get needs => [
        if (meta.ability.isNotEmpty) meta.ability,
        if (auth != null) auth!.ability,
        for (final p in permissions) if (p.enforce) p.key,
      ];

  static String slug(String text) {
    final s = text.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
    return s.isEmpty ? 'general' : s;
  }

  /// `listAdminUsers` as `list_admin_users`.
  static String snake(String name) =>
      name.replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]}_${m[2]}').replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_').toLowerCase();

  static String humanize(String name) {
    final words = name.replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]} ${m[2]}').split(RegExp(r'[_.:\s-]+')).where((w) => w.isNotEmpty);
    return words.isEmpty ? name : words.map((w) => w[0].toUpperCase() + w.substring(1)).join(' ');
  }

  String get _method => endpoint == null ? 'POST' : _methodOf(endpoint!);
  Iterable<ParamDef> get _inputs => params.where((p) => _base(p) != 'LynRequest');
  static String _base(ParamDef p) => p.type.replaceAll(' ', '').replaceAll('?', '');

  /// The view of `@Admin`, or what the name and the method say.
  String get type {
    if (views.contains(meta.view)) return meta.view;
    final words = snake(name).split('_').toSet();
    final first = words.first;
    bool any(String list) => list.split(' ').any(words.contains);
    final upload = params.any((p) => _base(p) == 'UploadedFile');
    if (first == 'import' || (upload && RegExp('import|csv|bulk').hasMatch('${snake(name)} ${endpoint?.pattern}'.toLowerCase()))) return 'import';
    if (any('stats metrics kpi kpis summary overview counts')) return 'stats';
    if (any('audit log logs activity activities events feed history')) return 'log';
    if (any('chart breakdown series trend trends distribution')) return 'chart';
    if (any('health status info config detail details inspect') || first == 'get' || first == 'show') return 'detail';
    if (_method == 'GET' || 'list all search find browse fetch'.split(' ').contains(first)) return 'table';
    if (_method == 'DELETE' || 'delete remove purge prune clear reset flush run trigger dispatch revoke suspend ban'.split(' ').contains(first)) {
      return 'action';
    }
    return _inputs.isEmpty ? 'action' : 'form';
  }

  bool get danger =>
      meta.danger ||
      (!views.contains(meta.view) &&
          (_method == 'DELETE' ||
              'delete remove purge prune flush revoke reset drop destroy ban suspend'.split(' ').any(snake(name).split('_').contains)));

  Map<String, dynamic> toMap() {
    final inputs = [for (final p in _inputs) _input(p)];
    final type = this.type;
    final title = meta.label.isNotEmpty ? meta.label : humanize(name);
    final waits = inputs.any((i) => i['required'] == true && (i['default'] == null || i['default'] == ''));
    final label = meta.submitLabel.trim();
    return {
      'id': id,
      'kind': kind,
      'group': meta.group,
      'groupSlug': slug(meta.group),
      'groupOrder': meta.groupOrder,
      'type': type,
      'title': title,
      'description': [meta.description, meta.doc, docSummary].firstWhere((d) => d.isNotEmpty, orElse: () => ''),
      'icon': meta.icon,
      'order': meta.order,
      'ability': meta.ability.isNotEmpty ? meta.ability : auth?.ability,
      'method': _method,
      'path': endpoint?.pattern,
      'fn': name,
      'placeholders': endpoint?.paramNames ?? const <String>[],
      'hasUpload': inputs.any((i) => i['input'] == 'file'),
      'columns': meta.columns.isNotEmpty ? meta.columns : meta.sampleHeaders,
      'attributes': attributes,
      'source': line > 0 ? '$file:$line' : file,
      'confirm': meta.confirmMessage.isNotEmpty
          ? meta.confirmMessage
          : meta.confirm || danger
              ? 'Are you sure you want to run $title?'
              : null,
      'danger': danger,
      // Only what reads, and has all it needs, runs by itself when its tab opens. (The page's Refresh repeats what has this,
      // so what changes something never has it, whatever the app says)
      'autoLoad': _reads.contains(type) && (meta.autoLoad ?? ((endpoint == null || _method == 'GET') && !waits)),
      'submitLabel': label.isNotEmpty && label != 'Run'
          ? label
          : switch (type) {
              'table' || 'log' => 'Load',
              'stats' || 'chart' || 'detail' => 'Fetch',
              'form' => 'Submit',
              'action' => 'Run Action',
              'import' => 'Import CSV',
              _ => 'Execute',
            },
      'discovery': discovery,
      'params': inputs,
    };
  }

  Map<String, dynamic> _input(ParamDef p) {
    final field = meta.fields[p.name] ?? const <String, dynamic>{};
    final nullable = p.type.endsWith('?') || p.type == 'dynamic';
    final optional = p.defaultExpr != null || p.isOptionalPositional || (p.isNamed && !p.isRequired) || nullable;
    final options = [
      for (final o in field['options'] is List ? field['options'] as List : const <Object>[])
        o is Map ? {'value': '${o['value']}', 'label': '${o['label'] ?? o['value']}'} : {'value': '$o', 'label': '$o'},
    ];
    final base = _base(p);
    final valueType = switch (base) {
      'int' || 'bool' => base,
      'double' || 'num' => 'float',
      'String' => 'string',
      'dynamic' || 'Object' || 'UploadedFile' => 'mixed',
      _ => 'array',
    };
    final wanted = '${field['type'] ?? ''}'.trim().toLowerCase();
    String text(String key) => field[key] is String ? field[key] as String : '';
    return {
      'name': p.name,
      'label': text('label').isNotEmpty ? text('label') : humanize(p.name),
      'valueType': valueType,
      'input': _inputTypes.contains(wanted) ? wanted : (options.isNotEmpty ? 'select' : _inputType(p.name, base, valueType)),
      'source': endpoint == null
          ? 'arg'
          : endpoint!.paramNames.contains(p.name)
              ? 'path'
              : base == 'UploadedFile'
                  ? 'file'
                  : const {'POST', 'PUT', 'PATCH'}.contains(_method)
                      ? 'body'
                      : 'query',
      'required': field['required'] is bool ? field['required'] : !optional,
      'nullable': nullable,
      'default': field.containsKey('default') ? field['default'] : _literal(p.defaultExpr),
      'placeholder': text('placeholder'),
      'help': text('help'),
      'options': options,
      'min': field['min'],
      'max': field['max'],
      'step': field['step'] ?? const {'int': '1', 'float': 'any'}[valueType],
      'rows': int.tryParse('${field['rows']}') ?? 3,
    };
  }

  static const _inputTypes = {
    'text', 'number', 'checkbox', 'select', 'textarea', 'json', 'email', 'password', 'date', 'datetime-local', 'url', 'tel', 'color', 'file', //
  };

  static String _inputType(String name, String base, String valueType) {
    if (base == 'UploadedFile') return 'file';
    if (valueType == 'bool') return 'checkbox';
    if (valueType == 'int' || valueType == 'float') return 'number';
    if (valueType == 'array') return 'json';
    final words = snake(name);
    if (RegExp('password|passwd|secret|token').hasMatch(words)) return 'password';
    if (words.contains('email')) return 'email';
    if (RegExp(r'(^|_)date$').hasMatch(words)) return 'date';
    if (RegExp(r'(^|_)url$|website|endpoint|webhook').hasMatch(words)) return 'url';
    if (RegExp(r'(^|_)(body|content|description|notes|bio|message|reason|sql|json|payload|markdown|html)$').hasMatch(words)) return 'textarea';
    return 'text';
  }

  /// The value of a simple Dart literal. Any other default is the function's own business.
  static Object? _literal(String? code) {
    final c = (code?.trim() ?? '').replaceFirst(RegExp(r'^const\s+(?:<[^>]*>)?'), '');
    if (c == 'true') return true;
    if (c == 'false') return false;
    if (c == '[]') return const <Object>[];
    if (c == '{}') return const <String, Object>{};
    final string = RegExp(r'''^(?:'([^'\\$]*)'|"([^"\\$]*)")$''').firstMatch(c);
    return string == null ? num.tryParse(c) : string[1] ?? string[2];
  }
}
