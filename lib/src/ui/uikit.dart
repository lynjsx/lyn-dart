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

  /// Not through a link, which could lead out of the project.
  static void _write(File file, String source) {
    if (FileSystemEntity.isLinkSync(file.path)) throw StateError('${file.path} is a link');
    file.writeAsStringSync(source, flush: true);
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
    _write(dest, src);
    return dest.path;
  }

  /// Generates a complete reactive CRUD page `.lynd` for [resourceName] and [fields].
  static String generateCrudPage(String resourceName, List<String> fieldNames) {
    final cleanName = resourceName.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '');
    final pascal = cleanName.isEmpty
        ? 'Items'
        : '${cleanName[0].toUpperCase()}${cleanName.substring(1)}';
    final cols = fieldNames.isEmpty ? ['name', 'status'] : fieldNames;
    String title(String name) => '${name[0].toUpperCase()}${name.substring(1)}';
    final fields = cols.map((c) => c.replaceAll(RegExp(r'[^A-Za-z0-9_]'), '')).where((c) => c.isNotEmpty).toList();
    final empty = '{${fields.map((c) => "'$c': ''").join(', ')}}';
    final inputs = fields.map((c) => '''
        <input value={str(get(draft, '$c'))} placeholder="${title(c)}" onInput={(e) { draft = withKey(draft, '$c', e.target.value); }} />''').join('\n');
    final heads = fields.map((c) => '<th>${title(c)}</th>').join();
    final cells = fields.map((c) => "<td>{str(get(row, '$c'))}</td>").join();

    return '''/// A list of ${pascal.toLowerCase()} rows to add to, change and delete from. Made by `lynd ui:crud`.
/// The rows are only in the page: read them from your database where `rows` starts, and save them in server functions that the
/// handlers call.
LynNode ${pascal}CrudPage() {
  Page.title('$pascal');
  List<dynamic> rows = state([{'id': 1, ${fields.map((c) => "'$c': 'Sample $c'").join(', ')}}]);
  Dict draft = state($empty);
  var editing = state(0);
  var nextId = state(2);

  return (
    <main>
      <h1>$pascal</h1>
      <form onSubmit={(e) {
        e.preventDefault();
        if (trim(get(draft, '${fields.first}')) == '') return;
        if (editing == 0) {
          rows = [...rows, withKey(draft, 'id', nextId)];
          nextId = nextId + 1;
        } else {
          rows = rows.map((r) => r['id'] == editing ? withKey(draft, 'id', editing) : r).toList();
        }
        draft = $empty;
        editing = 0;
      }}>
$inputs
        <button type="submit">{editing == 0 ? 'Add' : 'Save'}</button>
      </form>
      <table>
        <thead><tr>$heads<th></th></tr></thead>
        <tbody>
          {rows.map((row) => (
            <tr key={row['id']}>
              $cells
              <td>
                <button type="button" onClick={() { draft = row; editing = row['id']; }}>Edit</button>
                <button type="button" onClick={() { rows = rows.where((r) => r['id'] != row['id']).toList(); }}>Delete</button>
              </td>
            </tr>
          )).toList()}
        </tbody>
      </table>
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
    _write(out, source);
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
