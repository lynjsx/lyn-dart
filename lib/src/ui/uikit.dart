/// Pre-built zero-JS UI Kit catalog, portable JSON bundle export/install, and CRUD scaffold generator.
library;

import 'dart:convert';
import 'dart:io';

class UiComponentInfo {
  final String name;
  final String summary;
  final String category;

  const UiComponentInfo({
    required this.name,
    required this.summary,
    required this.category,
  });

  Map<String, dynamic> toMap() => {
        'name': name,
        'summary': summary,
        'category': category,
      };
}

class UiKit {
  static const List<UiComponentInfo> catalog = [
    UiComponentInfo(
      name: 'DataTable',
      summary: 'Live search, column sorting, row selection, per-page selector, and pagination.',
      category: 'Data',
    ),
    UiComponentInfo(
      name: 'VirtualList',
      summary: '60fps windowed virtual scroller for 10,000+ rows with zero custom JS.',
      category: 'Data',
    ),
    UiComponentInfo(
      name: 'Pagination',
      summary: 'Standalone reactive pagination control.',
      category: 'Navigation',
    ),
    UiComponentInfo(
      name: 'CrudPanel',
      summary: 'Search, create, inline edit, and delete list panel.',
      category: 'Forms',
    ),
  ];

  static String? resolveComponentsDir() {
    final candidates = <String>[
      '${Directory.current.path}/lib/src/ui/components',
      '${File.fromUri(Platform.script).parent.parent.path}/lib/src/ui/components',
    ];
    final home = Platform.environment['LYN_DART_HOME'];
    if (home != null && home.isNotEmpty) {
      candidates.add('$home/lib/src/ui/components');
    }
    var cur = Directory.current;
    for (var i = 0; i < 6; i++) {
      candidates.add('${cur.path}/lib/src/ui/components');
      final p = cur.parent;
      if (p.path == cur.path) break;
      cur = p;
    }
    for (final c in candidates) {
      if (File('$c/DataTable.lynd').existsSync()) return c;
    }
    return null;
  }

  static String? sourceOf(String name) {
    final clean = name.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '');
    final dir = resolveComponentsDir();
    if (dir == null) return null;
    final f = File('$dir/$clean.lynd');
    return f.existsSync() ? f.readAsStringSync() : null;
  }

  /// Copies a built-in UI Kit component into `<projectDir>/ui/components/<Name>.lynd`.
  static String addToProject(String name, String projectDir, {bool overwrite = false}) {
    final src = sourceOf(name);
    if (src == null) {
      throw ArgumentError('Unknown UI Kit component "$name"');
    }
    final clean = name.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '');
    final destDir = Directory('$projectDir/ui/components');
    if (!destDir.existsSync()) destDir.createSync(recursive: true);
    final dest = File('${destDir.path}/$clean.lynd');
    if (dest.existsSync() && !overwrite) {
      throw StateError('${dest.path} already exists (pass overwrite: true to replace)');
    }
    dest.writeAsStringSync(src, flush: true);
    return dest.path;
  }

  /// Generates a complete reactive CRUD page `.lynd` for [resourceName] and [fields].
  static String generateCrudPage(String resourceName, List<String> fields) {
    final cleanName = resourceName.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '');
    final pascal = cleanName.isEmpty
        ? 'Items'
        : '${cleanName[0].toUpperCase()}${cleanName.substring(1)}';
    final cols = fields.isEmpty ? ['name', 'status'] : fields;
    final colDefs = cols
        .map((c) => "dict('key', '$c', 'label', '${c[0].toUpperCase()}${c.substring(1)}')")
        .join(', ');
    final sampleRow = cols.map((c) => "'$c', 'Sample $c'").join(', ');

    return '''/// Auto-generated CRUD Page for $pascal (zero custom JS).
LynNode ${pascal}CrudPage() {
  var rows = state(<Dict>[dict('id', 1, $sampleRow)]);
  var draft = state('');
  var nextId = state(2);

  return (
    <main style="max-width:960px;margin:24px auto;font-family:system-ui,sans-serif">
      <h1>$pascal Manager</h1>
      <div style="display:flex;gap:8px;margin-bottom:16px">
        <input
          value={draft}
          placeholder="New $cleanName ${cols.first}..."
          onInput={(e) { draft = e.target.value; }}
          style="flex:1;padding:8px 12px;border:1px solid #cbd5e1;border-radius:6px"
        />
        <button
          onClick={() {
            if (size(trim(draft)) > 0) {
              rows = concat(rows, dict('id', nextId, '${cols.first}', trim(draft)));
              nextId = nextId + 1;
              draft = '';
            }
          }}
          style="padding:8px 16px;background:#0175c2;color:#fff;border:none;border-radius:6px;cursor:pointer"
        >Create</button>
      </div>
      <DataTable title="$pascal" rows={rows} columns={[$colDefs]} />
    </main>
  );
}
''';
  }

  /// Exports a `.lynd` component as a portable JSON bundle.
  static Map<String, dynamic> exportBundle(String componentFilePath) {
    final file = File(componentFilePath);
    if (!file.existsSync()) {
      throw ArgumentError('Component file not found: $componentFilePath');
    }
    final name = file.uri.pathSegments.last.replaceAll('.lynd', '');
    return {
      'format': 'lyn-dart-ui-bundle/v1',
      'name': name,
      'fileName': '$name.lynd',
      'source': file.readAsStringSync(),
    };
  }

  /// Installs a portable JSON bundle into `<projectDir>/ui/components/`.
  static String installBundle(Map<String, dynamic> bundle, String projectDir) {
    final rawName = bundle['name']?.toString() ?? '';
    final clean = rawName.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '');
    if (clean.isEmpty) throw ArgumentError('Invalid component bundle name');
    final source = bundle['source']?.toString() ?? '';
    if (source.trim().isEmpty) throw ArgumentError('Empty component bundle source');
    final destDir = Directory('$projectDir/ui/components');
    if (!destDir.existsSync()) destDir.createSync(recursive: true);
    final out = File('${destDir.path}/$clean.lynd');
    out.writeAsStringSync(source, flush: true);
    return out.path;
  }

  static String installBundleJson(String rawJson, String projectDir) {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map<String, dynamic>) {
      throw ArgumentError('Bundle JSON must be an object');
    }
    return installBundle(decoded, projectDir);
  }
}
