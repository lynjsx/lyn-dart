/// `lynd make:crud Product title price:float`: a page that lists, adds, changes and deletes the rows of a table, and the
/// migration that makes the table. Studio writes the same.
library;

import 'dart:io';
import '../config/env.dart';

class _Field {
  final String name;
  final String type;
  final bool optional;
  _Field(this.name, this.type, this.optional);

  String get label => '${name[0].toUpperCase()}${name.substring(1).replaceAll('_', ' ')}';

  String get rules => [
        optional ? 'nullable' : (type == 'bool' ? 'boolean' : 'required'),
        ...switch (type) {
          'int' => ['integer'],
          'float' => ['numeric'],
          'string' => ['string', 'max:255'],
          'date' => [r'regex:^\d{4}-\d\d-\d\d$'],
          'text' => ['string', 'max:20000'],
          _ => const <String>[],
        },
      ].join('|');

  String get column {
    final c = switch (type) {
      'int' => "t.integer('$name')",
      'float' => "t.float('$name')",
      'bool' => "t.boolean('$name').defaultValue(false)",
      'text' => "t.text('$name')",
      'date' => "t.string('$name', 10)",
      _ => "t.string('$name')",
    };
    return '$c${optional ? '.nullable()' : ''};';
  }

  String get empty => type == 'bool' ? 'false' : "''";

  String get input {
    final set = "draft = withKey(draft, '$name', e.target.${type == 'bool' ? 'checked' : 'value'});";
    final need = optional ? '' : ' required';
    return switch (type) {
      'bool' => '<label><input type="checkbox" checked={truthy(draft[\'$name\'])} onChange={(e) { $set }} /> $label</label>',
      'text' => '<label>$label<textarea rows="4"$need value={str(draft[\'$name\'])} onInput={(e) { $set }}></textarea></label>',
      _ => '<label>$label<input${switch (type) { 'int' => ' type="number"', 'float' => ' type="number" step="any"', 'date' => ' type="date"', _ => '' }}$need '
          'value={str(draft[\'$name\'])} onInput={(e) { $set }} /></label>',
    };
  }

  String get cell => type == 'bool' ? "<td>{truthy(row['$name']) ? 'yes' : 'no'}</td>" : "<td>{str(row['$name'])}</td>";
}

class Crud {
  static const types = ['string', 'text', 'int', 'float', 'bool', 'date'];

  /// Words of Dart, and names that the page uses itself.
  static const _taken = {
    'id', 'created_at', 'updated_at', 'deleted_at', //
    'assert', 'await', 'break', 'case', 'catch', 'class', 'const', 'continue', 'default', 'do', 'else', 'enum', 'extends', 'false', 'final',
    'finally', 'for', 'if', 'in', 'is', 'new', 'null', 'rethrow', 'return', 'super', 'switch', 'this', 'throw', 'true', 'try', 'var', 'void',
    'while', 'with', 'yield',
  };

  final String name;
  final String table;
  final bool auth;

  /// Columns of a table that is there which the page leaves out, though a new row needs a value for them.
  final List<String> needed;
  final List<_Field> _fields;

  /// [fields] as `title`, `price:float` or `note:text?`. [table] is for one that exists by another name.
  Crud(String name, List<String> fields, {this.auth = false, String? table, this.needed = const []})
      : name = _pascal(name),
        table = table ?? '${_pascal(name).toLowerCase()}s',
        _fields = [for (final f in fields.isEmpty ? const ['name'] : fields) _field(f)] {
    final names = <String>{};
    for (final f in _fields) {
      if (!names.add(f.name)) throw ArgumentError('The field ${f.name} is there twice');
    }
  }

  /// Whether a page made from a table leaves this column out: it holds a secret by its name, or decides who may do what, which
  /// a form for everybody mustn't change. A page can name it among its fields.
  static bool isKeptOff(String column) =>
      Env.isSecretName(column) ||
      RegExp(r'(?:^|_)(?:salt|otp|pwd|pin|ssn|cvv|session_?id|credit_?card|card_?number)(?:_|$)|^roles?$|^is_(?:admin|staff|superuser)$|^admin$|permissions?$', caseSensitive: false)
          .hasMatch(column);

  static String _pascal(String name) {
    if (!RegExp(r'^[A-Za-z][A-Za-z0-9_]{0,39}$').hasMatch(name)) throw ArgumentError('"$name" can\'t be the name: use letters, digits and _');
    return name.split('_').where((p) => p.isNotEmpty).map((p) => '${p[0].toUpperCase()}${p.substring(1)}').join();
  }

  static _Field _field(String text) {
    final m = RegExp(r'^([a-z][a-z0-9_]{0,39})(?::([a-z]+)(\?)?)?$').firstMatch(text.trim());
    if (m == null || _taken.contains(m[1])) {
      throw ArgumentError('"$text" can\'t be a field: write name, or name:type, in small letters, digits and _, and no word of Dart');
    }
    final type = const {'integer': 'int', 'double': 'float', 'boolean': 'bool'}[m[2]] ?? m[2] ?? 'string';
    if (!types.contains(type)) throw ArgumentError('There is no type "$type" for ${m[1]}: ${types.join(', ')}');
    if (m[3] != null && type == 'bool') throw ArgumentError('${m[1]}: a bool is never empty');
    return _Field(m[1]!, type, m[3] != null);
  }

  /// Writes the page and, with [migration], the table's migration unless there is one. Returns the files.
  List<String> write(LynConfig cfg, {bool overwrite = false, bool migration = true}) {
    final page = File('${cfg.pagesDir ?? '${cfg.uiDir}/pages'}/$table.lynd');
    if (FileSystemEntity.typeSync(page.path, followLinks: false) != FileSystemEntityType.notFound && !overwrite) {
      throw ArgumentError('${page.path} exists already. --force replaces it');
    }
    if (FileSystemEntity.isLinkSync(page.path)) throw ArgumentError('${page.path} is a link');
    page
      ..createSync(recursive: true)
      ..writeAsStringSync(pageSource);
    final files = [page.path];
    final dir = Directory(cfg.migrationsDir);
    final there = dir.existsSync() && dir.listSync().whereType<File>().any((f) => f.path.endsWith('_create_$table.dart'));
    if (migration && !there) {
      final stamp = DateTime.now().toUtc().millisecondsSinceEpoch;
      final file = File('${dir.path}/${stamp}_create_$table.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync(_migration('${stamp}_create_$table'));
      files.add(file.path);
    }
    return files;
  }

  String _migration(String id) => '''
import 'package:lyn_dart/lyn_dart.dart';

final migration = Migration(
  name: '$id',
  up: () {
    Schema.create('$table', (t) {
      t.id();
${_fields.map((f) => '      ${f.column}').join('\n')}
      t.timestamps();
    });
  },
  down: () {
    Schema.dropIfExists('$table');
  },
);
''';

  String get pageSource {
    final guard = auth ? '@Auth()\n' : '';
    final texts = [for (final f in _fields) if (f.type == 'string' || f.type == 'text') f.name];
    final find = texts.isEmpty
        ? ''
        : """
  if (trim(search) != '') {
    q.whereGroup((g) {
${[for (final (i, t) in texts.indexed) "      g.${i == 0 ? 'where' : 'orWhere'}('$t', 'LIKE', '%\${trim(search)}%');"].join('\n')}
    });
  }
""";
    final empty = "{'id': 0, ${_fields.map((f) => "'${f.name}': ${f.empty}").join(', ')}}";
    final columns = ['id', ..._fields.map((f) => f.name)].map((c) => "'$c'").join(', ');
    final missing = needed.isEmpty ? '' : '// Left out, but the table wants a value in a new row, so set it in save$name(): ${needed.join(', ')}\n';
    return '''
/// The rows of `$table`: list, add, change and delete. Made by `lynd make:crud`, and yours to change.
/// The browser gets every column that is selected here. LynJson.exact: whole numbers that JavaScript would round (past
/// 9007199254740991) are texts there, an id too, and come back as they were.
$missing${guard}Dict list$name(String search, int page) {
  final q = Db.table('$table').select([$columns]).orderBy('id', 'DESC');
$find  return LynJson.exact(q.paginate(page: page, perPage: 20)) as Dict;
}

/// Adds a row when [id] is 0, or changes that one.
$guard@RateLimit(60, 60)
dynamic save$name(int id, Dict row) {
  final clean = validate(row, {
${_fields.map((f) => "    '${f.name}': r'${f.rules}',").join('\n')}
  });
  final now = DateTime.now().toUtc().toIso8601String();
  if (id == 0) {
    if (Db.table('$table').insert({...clean, 'created_at': now, 'updated_at': now}) == 0) throw RpcError("The database didn't take this row", 422);
    return LynJson.exact(Db.connection().lastInsertId);
  }
  if (Db.table('$table').where('id', id).update({...clean, 'updated_at': now}) == 0) throw RpcError('This row is gone, or the database keeps it', 404);
  return LynJson.exact(id);
}

$guard@RateLimit(60, 60)
void delete$name(int id) {
  if (Db.table('$table').where('id', id).delete() == 0) throw RpcError('This row is gone, or the database keeps it', 404);
}

${guard}LynNode ${name}Crud() {
  Page.title('$name');
  Dict list = state(list$name('', 1));
  Dict draft = state($empty);
  var search = state('');
  var error = state('');

  return (
    <main>
      <h1>$name</h1>
${texts.isEmpty ? '' : '''
      <input type="search" placeholder="Search" aria-label="Search" value={search} onInput={(e) {
        search = e.target.value;
        list = list$name(search, 1);
      }} />
'''}      <table>
        <thead><tr>${_fields.map((f) => '<th>${f.label}</th>').join()}<th></th></tr></thead>
        <tbody>
          {list['data'].map((row) => (
            <tr key={row['id']}>
              ${_fields.map((f) => f.cell).join('\n              ')}
              <td>
                <button type="button" onClick={() { draft = row; error = ''; }}>Edit</button>
                <button type="button" onClick={() {
                  if (!confirm('Delete this row?')) return;
                  try {
                    delete$name(row['id']);
                    error = '';
                  } catch (err) {
                    error = err.message;
                  }
                  list = list$name(search, list['current_page']);
                }}>Delete</button>
              </td>
            </tr>
          )).toList()}
        </tbody>
      </table>
      <p>
        <button type="button" disabled={list['current_page'] <= 1} onClick={() { list = list$name(search, list['current_page'] - 1); }}>Back</button>
        {' '}{list['total']} rows, page {list['current_page']}{' '}
        <button type="button" disabled={list['current_page'] >= list['last_page']} onClick={() { list = list$name(search, list['current_page'] + 1); }}>Next</button>
      </p>

      <h2>{draft['id'] == 0 ? 'Add' : 'Change'}</h2>
      <form onSubmit={(e) {
        e.preventDefault();
        try {
          save$name(draft['id'], draft);
          draft = $empty;
          error = '';
          list = list$name(search, list['current_page']);
        } catch (err) {
          final wrong = values(fieldErrors(err));
          error = isEmpty(wrong) ? err.message : join(' ', wrong);
        }
      }}>
        ${_fields.map((f) => f.input).join('\n        ')}
        <button type="submit">Save</button>
        <button type="button" onClick={() { draft = $empty; error = ''; }}>Cancel</button>
        {error != '' ? <p role="alert">{error}</p> : null}
      </form>
    </main>
  );
}
''';
  }
}
