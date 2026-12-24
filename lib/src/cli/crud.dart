/// `lynd make:crud Product title price:float`: a page that lists, adds, changes and deletes the rows of a table, and the
/// migration that makes the table. For a table that is there already it takes that one as it is. Studio writes the same.
library;

import 'dart:io';
import '../compiler/source_file.dart';
import '../config/lyn_config.dart';
import '../db/db.dart';
import '../db/migration_files.dart';
import '../db/schema.dart';
import '../dev/redactor.dart';
import '../project.dart';
import '../ui/uikit.dart';
import 'command_line.dart';

/// Who may open a page of [Crud], and change its rows.
enum CrudAccess { everyone, signedIn, admins }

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
          'email' => ['email', 'max:255'],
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
      _ => '<label>$label<input${switch (type) { 'int' => ' type="number"', 'float' => ' type="number" step="any"', 'date' => ' type="date"', 'email' => ' type="email"', _ => '' }}$need '
          'value={str(draft[\'$name\'])} onInput={(e) { $set }} /></label>',
    };
  }

  String get cell => type == 'bool' ? "<td>{truthy(row['$name']) ? 'yes' : 'no'}</td>" : "<td>{str(row['$name'])}</td>";
}

class Crud {
  static const types = ['string', 'text', 'int', 'float', 'bool', 'date', 'email'];
  static const _typeNames = {'integer': 'int', 'double': 'float', 'number': 'float', 'decimal': 'float', 'boolean': 'bool'};

  /// Columns that aren't typed in.
  static const _own = {'id', 'created_at', 'updated_at', 'deleted_at'};

  /// The longest name of a table or column (SQL Server's; the others allow fewer), and the most fields of a page.
  static const _maxName = 128;
  static const _maxFields = 200;

  final String name;
  final String table;

  /// Whether visitors have to sign in. A page of the accounts (`users`) is for admins then.
  final bool auth;

  /// With all rows at once, of which the page shows the ones in view.
  final bool virtual;

  /// Whether the table is there already: then it gets no migration.
  final bool exists;

  /// Whether ids are texts, which whoever adds a row types in.
  final bool textIds;

  /// Whether the database says of an UPDATE that wrote the values that were there already that it changed 0 rows.
  final bool _countsChangesOnly;
  final bool _timestamps;
  final List<_Field> _fields;

  /// What the page leaves out of a table that is there, and whether a new row needs it.
  final Map<String, bool> leftOut;

  Crud._(this.name, this.table, this._fields,
      {required this.auth, required this.virtual, this.exists = false, this.textIds = false, bool timestamps = true, bool countsChangesOnly = false, this.leftOut = const {}})
      : _timestamps = timestamps,
        _countsChangesOnly = countsChangesOnly {
    if (_fields.isEmpty) throw ArgumentError('The table "$table" has no column to show besides its id');
    if (_fields.length > _maxFields) throw ArgumentError('A page takes at most $_maxFields fields');
    final names = <String>{};
    for (final f in _fields) {
      if (!names.add(f.name)) throw ArgumentError('The field ${f.name} is there twice');
    }
  }

  /// [fields] as `title`, `price:float`, `note:text?` or `note:text:nullable`.
  factory Crud(String name, List<String> fields, {bool auth = true, bool virtual = false, String? table}) => Crud._(
        _pascal(name), table ?? tableFor(name), [for (final f in fields.isEmpty ? const ['name'] : fields) _field(f)], //
        auth: auth, virtual: virtual,
      );

  /// For a model or a table by [name]: the table that is there, with its own name and columns, or a new one.
  factory Crud.of(String name, List<String> fields, {bool auth = true, bool virtual = false}) {
    final pascal = _pascal(name);
    final table = Db.hasConnection ? _tableOf(name) : null;
    if (table == null) return Crud(name, fields, auth: auth, virtual: virtual);
    _checkName(table);
    final columns = {for (final c in Schema.describe(table)) c.name: c};
    final id = columns['id'];
    if (id == null) throw ArgumentError('The table "$table" has no column "id", by which the page changes and deletes rows');
    final chosen = <_Field>[];
    final leftOut = <String, bool>{};
    if (fields.isEmpty) {
      for (final c in columns.values) {
        final type = _typeOf(c);
        if (_own.contains(c.name) || type == null || !_isName(c.name)) continue;
        if (_isKeptOff(c.name)) {
          leftOut[c.name] = !c.nullable && c.defaultValue == null;
          continue;
        }
        chosen.add(_Field(c.name, type, type != 'bool' && c.nullable)); // (an empty field is a NULL, also where the column has a default)
      }
      if (chosen.isEmpty && leftOut.isNotEmpty) {
        throw ArgumentError('The columns of "$table" hold secrets or rights by their names (${leftOut.keys.join(', ')}): name the ones that the page shows');
      }
    } else {
      for (final f in fields.map(_field)) {
        if (!columns.containsKey(f.name)) throw ArgumentError('The table "$table" has no column "${f.name}". It has: ${columns.keys.join(', ')}');
        chosen.add(f);
      }
    }
    return Crud._(pascal, table, chosen,
        auth: auth, virtual: virtual, exists: true, //
        textIds: id.type.isNotEmpty && !RegExp('INT|SERIAL|NUMERIC').hasMatch(id.type.toUpperCase()),
        timestamps: columns.containsKey('created_at') && columns.containsKey('updated_at'), countsChangesOnly: Db.connection().dialect == 'mysql', leftOut: leftOut);
  }

  /// The name of a new table for the model [name]: LogEntry is `log_entries`. With a folder of [migrations] in which an
  /// earlier version made `logentrys`, it is that one.
  static String tableFor(String name, [String? migrations]) {
    final pascal = _pascal(name), earlier = '${pascal.toLowerCase()}s';
    final word = pascal.replaceAllMapped(RegExp('([a-z0-9])([A-Z])'), (m) => '${m[1]}_${m[2]}').toLowerCase();
    final table = RegExp('[^aeiou_0-9]y\$').hasMatch(word)
        ? '${word.substring(0, word.length - 1)}ies'
        : RegExp('(?:ss|x|z|ch|sh)\$').hasMatch(word)
            ? '${word}es'
            : word.endsWith('s') ? word : '${word}s';
    return migrations != null && MigrationFiles.making(migrations, table) == null && MigrationFiles.making(migrations, earlier) != null ? earlier : table;
  }

  CrudAccess get access => !auth ? CrudAccess.everyone : (table.toLowerCase() == 'users' ? CrudAccess.admins : CrudAccess.signedIn);

  /// The table that [name] means: by that name, or that of the model (Person: person, persons), in any case.
  static String? _tableOf(String name) {
    final tables = Schema.tables();
    final snake = name.replaceAllMapped(RegExp('([a-z0-9])([A-Z])'), (m) => '${m[1]}_${m[2]}').toLowerCase();
    for (final wanted in {name, name.toLowerCase(), snake, '${name.toLowerCase()}s', '${snake}s', tableFor(name)}) {
      if (tables.contains(wanted)) return wanted;
      final same = tables.where((t) => t.toLowerCase() == wanted.toLowerCase()).firstOrNull;
      if (same != null) return same;
    }
    return null;
  }

  /// Whether a page made from a table leaves this column out: it holds a secret by its name (the names that Studio masks
  /// by), or decides who may do what, which a form for everybody mustn't change. A page can name it among its fields.
  static bool _isKeptOff(String column) =>
      Redactor.isSecret(column) ||
      RegExp(r'(?:^|_)(?:salt|otp)(?:_|$)|^roles?$|^is_(?:admin|staff|superuser)$|^admin$|permissions?$', caseSensitive: false).hasMatch(column);

  static String? _typeOf(ColumnInfo column) {
    final type = column.type.toUpperCase();
    if (RegExp('BLOB|BYTEA|BINARY').hasMatch(type)) return null;
    if (type.contains('BOOL') || type == 'TINYINT(1)') return 'bool';
    if (type.contains('INT') || type.contains('SERIAL')) return 'int';
    if (RegExp('REAL|FLOA|DOUB|NUMERIC|DECIMAL').hasMatch(type)) return 'float';
    if (type == 'DATE') return 'date';
    return type == 'TEXT' || type.contains('JSON') ? 'text' : 'string';
  }

  static bool _isName(String name) => name.length <= _maxName && RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name);

  static void _checkName(String name) {
    if (!_isName(name)) throw ArgumentError('"$name" can\'t be the name: use letters, digits and _, at most $_maxName of them');
  }

  static String _pascal(String name) {
    _checkName(name);
    final pascal = name.split('_').where((p) => p.isNotEmpty).map((p) => '${p[0].toUpperCase()}${p.substring(1)}').join();
    return RegExp('^[A-Z]').hasMatch(pascal) ? pascal : throw ArgumentError('"$name" can\'t be the name: it must start with a letter');
  }

  static _Field _field(String text) {
    final m = RegExp(r'^([A-Za-z_][A-Za-z0-9_]*)(?::([A-Za-z]+)(\?|:nullable|:required)?)?$').firstMatch(text.trim());
    if (m == null || !_isName(m[1]!) || _own.contains(m[1])) {
      throw ArgumentError('"$text" can\'t be a field: write name, or name:type, in letters, digits and _ (${_own.join(', ')} come by themselves)');
    }
    final given = m[2]?.toLowerCase();
    final type = _typeNames[given] ?? given ?? 'string';
    if (!types.contains(type)) throw ArgumentError('There is no type "$given" for ${m[1]}: ${types.join(', ')}');
    if (m[3] == '?' && type == 'bool') throw ArgumentError('${m[1]}: a bool is never empty');
    return _Field(m[1]!, type, (m[3] == '?' || m[3] == ':nullable') && type != 'bool');
  }

  /// Writes the page and, for a table that isn't there, its migration unless there is one. Returns the files. A page that
  /// the project wouldn't compile with, or whose URL another page has, isn't written.
  List<String> write(LynConfig cfg, {bool overwrite = false}) {
    final page = SourceFile.target(cfg.pagesDir ?? '${cfg.uiDir}/pages', table, cfg.extension);
    if (!overwrite && File(page).existsSync()) throw ArgumentError('The page $page exists already. Choose to overwrite it (--force)');
    final wrong = LynProject(cfg).problemsWith(page, pageSource);
    if (wrong.isNotEmpty) throw ArgumentError('The page would not work here, so it was not written: ${wrong.first}');
    UiKit.writeNew(page, pageSource, overwrite: overwrite, what: 'page');
    final files = [page];
    if (!exists && MigrationFiles.making(cfg.migrationsDir, table) == null) {
      final id = MigrationFiles.next(cfg.migrationsDir, 'create_$table');
      final file = '${cfg.migrationsDir}/$id.dart';
      UiKit.writeNew(file, _migration(id), what: 'migration');
      files.add(file);
    }
    return files;
  }

  /// Who may open the page and how to get in, after `lynd make:crud` wrote [files].
  String nextSteps(LynConfig cfg, List<String> files, {String? lynd}) {
    final command = lynd ?? Shell.lynd(), at = 'http://127.0.0.1:${cfg.port}';
    final project = LynProject(cfg)..compileAll(writeToCache: false);
    final pages = {for (final p in project.pages) p.pattern};
    final path = project.pages.where((p) => p.file == files.first).firstOrNull?.pattern ?? '/$table';
    final own = MigrationFiles.making(cfg.migrationsDir, table);
    final access = switch (this.access) {
      CrudAccess.everyone => 'Everyone can open it and change the rows: put @Auth() on its functions and the page before others can reach the app.',
      CrudAccess.signedIn => 'Whoever is signed in can open it and change the rows.',
      CrudAccess.admins => "Only admins can open it (@Auth('admin')).",
    };
    final enter = !auth
        ? ''
        : !pages.contains('/login')
            ? ' This app has no sign-in page (/login), so nobody can yet: make one (docs/auth-and-middleware.md, "Signing in"), or open the page to everyone with --public --force.'
            : pages.contains('/register')
                ? ' Sign up at $at/register, or sign in at $at/login.'
                : ' Sign in at $at/login.';
    return [
      if (files.length < 2 && !exists && own != null) '$own makes the table "$table" already, so no other was written: its columns have to be those of the page.',
      'Next:',
      if (!AppFolder.isSame(cfg.root, Directory.current.path)) '  cd ${Shell.quote(cfg.root)}',
      if (own != null) '  $command migrate',
      '  $command serve',
      'Then open $at$path',
      '$access$enter',
      if (this.access == CrudAccess.admins && pages.contains('/login')) ...[
        'To make an account an admin, run this in Studio ($at/_lyn/studio, Database, with "Allow write queries"):',
        "  UPDATE users SET role = 'admin' WHERE email = 'you@example.com'",
        if (!_hasAdminGate(cfg)) ...[
          "This app doesn't say who is an admin yet. Put this into its bootstrap function (app/boot.dart):",
          "  Auth.defineGate('admin', (user, args) => Db.table('users').where('id', user['id']).first()?['role'] == 'admin');",
        ],
      ],
    ].join('\n');
  }

  static bool _hasAdminGate(LynConfig cfg) {
    final gate = RegExp('defineGate\\s*\\(\\s*["\']admin["\']');
    final app = Directory('${cfg.root}/app');
    return [
      if (cfg.bootstrap != null) File(cfg.bootstrap!),
      if (app.existsSync()) ...app.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart')),
    ].any((f) => f.existsSync() && gate.hasMatch(f.readAsStringSync()));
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

  String get _head => '<thead><tr>${_fields.map((f) => '<th>${f.label}</th>').join()}<th></th></tr></thead>';

  String get _guard => switch (access) { CrudAccess.everyone => '', CrudAccess.signedIn => '@Auth()\n', CrudAccess.admins => "@Auth('admin')\n" };

  /// The code of the page's server functions.
  String get _functions {
    final guard = _guard;
    final texts = [for (final f in _fields) if (const {'string', 'text', 'email'}.contains(f.type)) f.name];
    final find = texts.isEmpty
        ? ''
        : """
  if (trim(search) != '') {
    q.whereGroup((g) {
${[for (final (i, t) in texts.indexed) "      g.${i == 0 ? 'where' : 'orWhere'}('$t', 'LIKE', '%\${trim(search)}%');"].join('\n')}
    });
  }
""";
    final idType = textIds ? 'String' : 'int';
    final columns = ['id', ..._fields.map((f) => f.name)].map((c) => "'$c'").join(', ');
    final made = _timestamps ? ", 'created_at': now, 'updated_at': now" : '';
    final list = virtual
        ? """
${guard}Dict list$name(String search) {
  final q = Db.table('$table').select([$columns]).orderBy('id', 'DESC');
$find  return LynJson.exact({'data': q.limit(5000).get(), 'total': Db.table('$table').count()}) as Dict;
}"""
        : """
${guard}Dict list$name(String search, int page) {
  final q = Db.table('$table').select([$columns]).orderBy('id', 'DESC');
$find  return LynJson.exact(q.paginate(page: page, perPage: 20)) as Dict;
}""";
    final add = textIds
        ? """
  if (isNew) {
    if (trim(id) == '' || Db.table('$table').where('id', id).exists()) throw RpcError('Give the row an id that no other has', 422);
    if (Db.table('$table').insert({...clean, 'id': id$made}) == 0) throw RpcError("The database didn't take this row", 422);
    return id;
  }"""
        : """
  if (isNew) {
    if (Db.table('$table').insert({...clean$made}) == 0) throw RpcError("The database didn't take this row", 422);
    return LynJson.exact(Db.connection().lastInsertId);
  }""";
    final needed = [for (final MapEntry(:key, :value) in leftOut.entries) if (value) key];
    final notes = needed.isEmpty ? '' : '// Left out, but the table wants a value in a new row, so set it in save$name(): ${needed.join(', ')}\n';
    final change = "Db.table('$table').where('id', id).update({...clean${_timestamps ? ", 'updated_at': now" : ''}})";
    return """
/// The rows of `$table`: list, add, change and delete. Made by `lynd make:crud`, and yours to change.
/// (LynJson.exact: whole numbers that a browser would round are texts there, an id too. They come back as they were.)
$notes$list

/// Adds a row when [isNew], or changes the one with this [id].
$guard@RateLimit(max: 60, perSeconds: 60)
${textIds ? 'String' : 'dynamic'} save$name($idType id, Dict row, bool isNew) {
  final clean = validate(row, {
${_fields.map((f) => "    '${f.name}': r'${f.rules}',").join('\n')}
  });
${_timestamps ? '  final now = DateTime.now().toUtc().toIso8601String();\n' : ''}$add
  if (!Db.table('$table').where('id', id).exists()) throw RpcError('This row is gone', 404);
${_countsChangesOnly ? '  $change;' : "  if ($change == 0) throw RpcError(\"The database didn't take this change\", 422);"}
  return ${textIds ? 'id' : 'LynJson.exact(id)'};
}

$guard@RateLimit(max: 60, perSeconds: 60)
void delete$name($idType id) {
  if (Db.table('$table').where('id', id).delete() == 0) throw RpcError('This row is gone, or the database keeps it', 404);
}
""";
  }

  String get pageSource {
    final texts = _fields.any((f) => const {'string', 'text', 'email'}.contains(f.type));
    final empty = "{'id': ${textIds ? "''" : '0'}, ${_fields.map((f) => "'${f.name}': ${f.empty}").join(', ')}}";
    final again = virtual ? 'list$name(search)' : "list$name(search, list['current_page'])";
    final row = """
            <tr key={row['id']}${virtual ? ' style="height:44px"' : ''}>
              ${_fields.map((f) => f.cell).join('\n              ')}
              <td>
                <button type="button" onClick={() { draft = row; editing = true; error = ''; }}>Edit</button>
                <button type="button" onClick={() {
                  if (!confirm('Delete this row?')) return;
                  try {
                    delete$name(row['id']);
                    error = '';
                  } catch (err) {
                    error = err.message;
                  }
                  list = $again;
                }}>Delete</button>
              </td>
            </tr>""";
    final search = !texts
        ? ''
        : """
      <input type="search" placeholder="Search" aria-label="Search" value={search} onInput={(e) {
        search = e.target.value;
        list = list$name(search${virtual ? '' : ', 1'});
      }} />
""";
    final table = virtual
        ? """
      <div style="height:616px;overflow-y:auto" onScroll={(e) { scrollTop = toInt(e.target.scrollTop); }}>
        <table>
          $_head
          <tbody>
            <tr style={'height:\${first * 44}px'}></tr>
            {slice(list['data'], first, last).map((row) => (
$row
            )).toList()}
            <tr style={'height:\${(all - last) * 44}px'}></tr>
          </tbody>
        </table>
      </div>
      <p>{all} of {list['total']} rows</p>"""
        : """
      <table>
        $_head
        <tbody>
          {list['data'].map((row) => (
$row
          )).toList()}
        </tbody>
      </table>
      <p>
        <button type="button" disabled={list['current_page'] <= 1} onClick={() { list = list$name(search, list['current_page'] - 1); }}>Back</button>
        {' '}{list['total']} rows, page {list['current_page']}{' '}
        <button type="button" disabled={list['current_page'] >= list['last_page']} onClick={() { list = list$name(search, list['current_page'] + 1); }}>Next</button>
      </p>""";
    final window = """
  var scrollTop = state(0);
  final all = size(list['data']);
  final first = toInt(max(0, floor(scrollTop / 44) - 5));
  final last = toInt(min(all, first + 25));
""";
    return """
$_functions
${_guard}LynNode ${name}Crud() {
  Page.title('$name');
  Dict list = state(list$name(''${virtual ? '' : ', 1'}));
  Dict draft = state($empty);
  var editing = state(false);
  var search = state('');
  var error = state('');
${virtual ? window : ''}
  return (
    <main>
      <h1>$name</h1>
$search$table

      <h2>{editing ? 'Change' : 'Add'}</h2>
      <form onSubmit={(e) {
        e.preventDefault();
        try {
          save$name(draft['id'], draft, !editing);
          draft = $empty;
          editing = false;
          error = '';
          list = $again;
        } catch (err) {
          final wrong = values(fieldErrors(err));
          error = isEmpty(wrong) ? err.message : join(' ', wrong);
        }
      }}>
${textIds ? "        <label>Id<input required disabled={editing} value={str(draft['id'])} onInput={(e) { draft = withKey(draft, 'id', e.target.value); }} /></label>\n" : ''}        ${_fields.map((f) => f.input).join('\n        ')}
        <button type="submit">Save</button>
        <button type="button" onClick={() { draft = $empty; editing = false; error = ''; }}>Cancel</button>
        {error != '' ? <p role="alert">{error}</p> : null}
      </form>
    </main>
  );
}
""";
  }
}
