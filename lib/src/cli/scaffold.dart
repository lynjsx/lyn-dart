/// `lynd new`: the files of a new app, in the layout that every Lyn port has (docs/project-structure.md).
library;

import 'dart:convert';
import 'dart:io';
import '../compiler/source_file.dart';
import '../core/crypto.dart';
import '../core/json_util.dart';
import '../core/private_files.dart';
import 'command_line.dart';

class NewApp {
  static const presets = ['default', 'minimal', 'api', 'saas'];

  /// What a folder may have that a new app is put into: a new repository, and what the Finder leaves in a folder.
  static const _allowed = {'.git', '.DS_Store'};

  /// What keeps a new app from being made in [folder], or null.
  static String? problem(String folder) {
    final kind = FileSystemEntity.typeSync(folder);
    if (kind == FileSystemEntityType.notFound) return null;
    if (kind != FileSystemEntityType.directory) return '"$folder" is a file.';
    // (the files of an app, or anybody's: they would be mixed with those of the new one)
    final there = [for (final e in Directory(folder).listSync(followLinks: false)) e.uri.pathSegments.where((s) => s.isNotEmpty).last];
    return there.every(_allowed.contains) ? null : 'The folder "$folder" exists already and is not empty.';
  }

  /// `my-shop` is "My Shop".
  static String titleOf(String folder) {
    final last = Directory(folder).absolute.uri.normalizePath().pathSegments.where((s) => s.isNotEmpty).lastOrNull ?? 'app';
    final words = last.replaceAll(RegExp(r'[\x00-\x1f"\\]'), '').split(RegExp(r'[\s_\-]+')).where((w) => w.isNotEmpty);
    final title = words.map((w) => w[0].toUpperCase() + w.substring(1)).join(' ');
    return title.isEmpty ? 'App' : title;
  }

  static Map<String, dynamic> settings(String title, [String? extension]) => {
        'name': title,
        'sources': ['ui'],
        'pages': 'ui/pages',
        'components': 'ui/components',
        'extension': extension ?? SourceFile.extensions.first,
        'public': 'public',
        'cache': '.lyn-cache',
        'navigation': 'spa',
        'bootstrap': 'app/boot.dart',
        'database': 'database/app.sqlite',
        'migrations': 'database/migrations',
        'port': 8080,
      };

  /// The files of an app, by their paths in its folder. A path that ends in / is an empty folder.
  static Map<String, String> files(String title, String preset, [String? extension]) {
    final accounts = preset == 'default' || preset == 'saas';
    final ext = SourceFile.checked(extension ?? SourceFile.extensions.first);
    return {
      'lyn.json': '${const JsonEncoder.withIndent('  ').convert(settings(title, extension))}\n',
      '.env': _env(title, randomHex(32)),
      '.env.example': _env(title, ''),
      '.gitignore': _gitignore,
      'app/boot.dart': accounts ? _bootAccounts : _boot,
      'ui/pages/': '',
      'ui/components/': '',
      'public/': '',
      'database/migrations/': '',
      if (preset == 'api') ...{
        'ui/api/health.$ext': _health,
        'ui/api/items.$ext': _items,
        'database/migrations/001_create_items.dart': _itemsTable,
      } else ...{
        'ui/pages/layout.$ext': _layout(title, accounts, preset == 'saas'),
        'ui/pages/index.$ext': _index(title),
        'ui/components/Counter.$ext': _counter,
        'public/app.css': _css,
      },
      if (accounts) ...{
        'ui/pages/register.$ext': _register,
        'ui/pages/login.$ext': _login,
        'ui/pages/dashboard.$ext': _dashboard,
        'database/migrations/001_create_users.dart': _usersTable,
      },
      if (preset == 'saas') ...{
        'app/models/project.dart': _projectModel,
        'ui/pages/projects.$ext': _projects,
        'ui/pages/settings.$ext': _settings,
        'database/migrations/002_create_projects.dart': _projectsTable,
      },
    };
  }

  /// Writes [files] into [folder]. What is there already stays.
  static void write(String folder, String preset, {String? extension}) {
    final all = files(titleOf(folder), preset, extension);
    all.forEach((path, text) {
      if (path.endsWith('/')) {
        Directory('$folder/$path').createSync(recursive: true);
        // (git keeps no empty folders)
        if (!all.keys.any((p) => p != path && p.startsWith(path))) File('$folder/$path.gitkeep').writeAsStringSync('');
        return;
      }
      final file = File('$folder/$path');
      if (file.existsSync()) return;
      file.parent.createSync(recursive: true);
      // (.env holds APP_KEY: it is this user's alone from its first byte)
      if (path != '.env') return file.writeAsStringSync(text);
      if (!PrivateFiles.write(file.path, utf8.encode(text))) throw FileSystemException("Can't write the file", file.path);
    });
  }

  /// What to do after `lynd new`, in commands that work from the folder it ran in.
  static String nextSteps(String folder, String preset, {String? lynd, int port = 8080}) {
    final command = lynd ?? Shell.lynd(), at = 'http://127.0.0.1:$port';
    final accounts = preset == 'default' || preset == 'saas';
    return [
      'Next:',
      if (!AppFolder.isSame(folder, Directory.current.path)) '  cd ${Shell.quote(folder)}',
      if (preset != 'minimal') '  $command migrate',
      '  $command serve',
      'Then open ${preset == 'api' ? '$at/api/health' : '$at/'}, and Studio at $at/_lyn/studio.',
      if (accounts) 'Sign up at $at/register. While developing there is an admin too: admin@example.com with the password "password", at $at/login.',
    ].join('\n');
  }

  static String _env(String title, String key) => 'APP_NAME="$title"\nAPP_ENV=local\nAPP_KEY=$key\n';

  static const _gitignore = '''
.env
.lyn-cache/
.dart_tool/
database/*.sqlite
database/*.sqlite
*.sqlite
*.sqlite-*
*.db
*.db-*
storage/
dist/
build/
.DS_Store
''';

  static const _boot = '''
import 'package:lyn_dart/lyn_dart.dart';

/// Runs once when the app starts, before the first request: connections, sign-in, jobs, Admin groups.
/// The database is the one that lyn.json names ("database"), unless you connect another one here.
void bootstrap(LynApp app) {}
''';

  static const _bootAccounts = r'''
import 'package:lyn_dart/lyn_dart.dart';

/// Runs once when the app starts, before the first request: connections, sign-in, jobs, Admin groups.
/// The database is the one that lyn.json names ("database"), unless you connect another one here.
void bootstrap(LynApp app) {
  Auth.configure(
    credentialsResolver: (input) => Db.table('users').where('email', '=', input['email']).first(),
  );
  // Who is an admin, asked of the database: a role that changes counts at once
  Auth.defineGate('admin', (user, args) => Db.table('users').where('id', user['id']).first()?['role'] == 'admin');

  // While developing there is an account to sign in with: admin@example.com, password "password"
  if (!Env.isProduction() && Schema.hasTable('users') && Db.table('users').count() == 0) {
    Db.table('users').insert({
      'email': 'admin@example.com',
      'name': 'Admin',
      'role': 'admin',
      'password_hash': Auth.hashPassword('password'),
    });
  }
}
''';

  static String _layout(String title, bool accounts, bool projects) => '''
/// Goes around every page.
LynNode Layout(LynNode children) {
  Page.head('<link rel="stylesheet" href="/app.css">');
  return (
    <div class="site">
      <nav>
        <a href="/"><strong>{${_dart(title)}}</strong></a>${accounts ? '\n        {Auth.check() ? <a href="/dashboard">Dashboard</a> : <a href="/login">Sign in</a>}' : ''}${projects ? '\n        {Auth.check() ? <a href="/projects">Projects</a> : null}\n        {Auth.check() ? <a href="/settings">Settings</a> : null}' : ''}
      </nav>
      <main>{children}</main>
    </div>
  );
}
''';

  static String _index(String title) => '''
/// Runs on the server: the button below calls it like any function.
String greet(String name) {
  final clean = name.trim();
  return clean.isEmpty ? 'Hello from the server' : 'Hello, \$clean';
}

LynNode Index() {
  Page.title(${_dart(title)});
  var name = state('');
  var reply = state('');

  return (
    <section>
      <h1>{${_dart(title)}}</h1>
      <p>This page is ui/pages/index.lynd. Change it and save: the browser shows it at once.</p>
      <Counter />
      <p>
        <input value={name} placeholder="Your name" aria-label="Your name" onInput={(e) { name = e.target.value; }} />{' '}
        <button onClick={() { reply = greet(name); }}>Greet</button>
      </p>
      <p>{reply}</p>
    </section>
  );
}
''';

  /// [text] as a Dart string that markup may hold too.
  static String _dart(String text) => LynJson.dartQuote(text);

  static const _counter = '''
LynNode Counter({int start = 0}) {
  var count = state(start);
  return (
    <p class="counter">
      <button onClick={() { count = count - 1; }}>-</button>
      <strong>{count}</strong>
      <button onClick={() { count = count + 1; }}>+</button>
    </p>
  );
}
''';

  static const _css = '''
body { margin: 0; font: 16px/1.5 system-ui, sans-serif; color: #1f2937; }
nav { display: flex; gap: 20px; padding: 14px 24px; border-bottom: 1px solid #e5e7eb; }
nav a { color: inherit; text-decoration: none; }
main { max-width: 720px; margin: 32px auto; padding: 0 24px; }
.counter { display: flex; gap: 12px; align-items: center; }
label { display: block; margin: 12px 0; }
.error { color: #b91c1c; }
''';

  static const _register = r'''
@RateLimit(max: 5, perSeconds: 60)
void signUp(String name, String email, String password) {
  final clean = validate(
    {'name': name.trim(), 'email': email.trim().toLowerCase(), 'password': password},
    {'name': 'required|max:80', 'email': 'required|email|max:190', 'password': 'required|min:8|max:200'},
  );
  // Before the look for the address, so that the answer takes as long when there is an account with it
  final hash = Auth.hashPassword(password);
  if (Db.table('users').where('email', clean['email']).exists()) throw RpcError('There is an account with this email', 422);
  final now = DateTime.now().toUtc().toIso8601String();
  final id = Db.table('users').insertGetId({'name': clean['name'], 'email': clean['email'], 'password_hash': hash, 'created_at': now, 'updated_at': now});
  Auth.login({'id': id, 'name': clean['name'], 'email': clean['email']});
}

LynNode Register() {
  if (Auth.check()) Page.redirect('/dashboard');
  Page.title('Sign up');
  var name = state('');
  var email = state('');
  var password = state('');
  var error = state('');

  return (
    <form onSubmit={(e) {
      e.preventDefault();
      try {
        signUp(name, email, password);
        navigate('/dashboard', reload: true);
      } catch (err) {
        final wrong = values(fieldErrors(err));
        error = isEmpty(wrong) ? err.message : join(' ', wrong);
      }
    }}>
      <h1>Sign up</h1>
      <label>Name <input name="name" autocomplete="name" required value={name} onInput={(e) { name = e.target.value; }} /></label>
      <label>Email <input name="email" type="email" autocomplete="email" required value={email} onInput={(e) { email = e.target.value; }} /></label>
      <label>Password (8 characters or more) <input name="password" type="password" autocomplete="new-password" required value={password} onInput={(e) { password = e.target.value; }} /></label>
      <button>Sign up</button>
      <p class="error" role="alert">{error}</p>
      <p>You have an account? <a href="/login">Sign in</a></p>
    </form>
  );
}
''';

  static const _login = '''
@RateLimit(max: 5, perSeconds: 60)
@RateLimit(max: 5, perSeconds: 60, by: 'email')
void signIn(String email, String password) {
  // (it takes as long for an address without an account)
  if (password.length > 200 || !Auth.attempt({'email': email.trim().toLowerCase(), 'password': password})) {
    throw RpcError('Wrong email or password', 401);
  }
}

void signOut() => Auth.logout();

LynNode Login() {
  if (Auth.check()) Page.redirect('/dashboard');
  Page.title('Sign in');
  var email = state('');
  var password = state('');
  var error = state('');

  return (
    <form onSubmit={(e) {
      e.preventDefault();
      try {
        signIn(email, password);
        navigate('/dashboard', reload: true);
      } catch (err) {
        error = err.message;
      }
    }}>
      <h1>Sign in</h1>
      <label>Email <input name="email" type="email" autocomplete="email" required value={email} onInput={(e) { email = e.target.value; }} /></label>
      <label>Password <input name="password" type="password" autocomplete="current-password" required value={password} onInput={(e) { password = e.target.value; }} /></label>
      <button>Sign in</button>
      <p class="error" role="alert">{error}</p>
      <p>No account yet? <a href="/register">Sign up</a></p>
    </form>
  );
}
''';

  static const _dashboard = '''
LynNode Dashboard() {
  if (!Auth.check()) Page.redirect('/login');
  Page.title('Dashboard');
  return (
    <section>
      <h1>Hello, {Auth.user()['name']}</h1>
      <p>Only who signed in sees this page.</p>
      <SignOut />
    </section>
  );
}

LynNode SignOut() {
  return (<button onClick={() { signOut(); navigate('/login', reload: true); }}>Sign out</button>);
}
''';

  static const _usersTable = '''
import 'package:lyn_dart/lyn_dart.dart';

final migration = Migration(
  name: '001_create_users',
  up: () {
    Schema.create('users', (t) {
      t.id();
      t.string('email').unique();
      t.string('name');
      t.string('role').defaultValue('member');
      t.string('password_hash');
      t.timestamps();
    });
  },
  down: () {
    Schema.dropIfExists('users');
  },
);
''';

  static const _health = '''
/// GET /api/health
@Route('/api/health')
Dict health() => {'ok': true, 'status': 'healthy'};
''';

  static const _items = '''
/// GET /api/items?page=2
@Route('/api/items')
Dict listItems({int page = 1}) => Db.table('items').orderBy('id', 'DESC').paginate(page: page, perPage: 20);

/// POST /api/items {"name": "Tea"}
@Route('/api/items', methods: ['POST'])
@RateLimit(max: 60, perSeconds: 60)
Dict createItem(String name) {
  final clean = validate({'name': name}, {'name': 'required|string|max:200'});
  final id = Db.table('items').insertGetId({'name': clean['name']});
  return {'id': id, 'name': clean['name']};
}
''';

  static const _itemsTable = '''
import 'package:lyn_dart/lyn_dart.dart';

final migration = Migration(
  name: '001_create_items',
  up: () {
    Schema.create('items', (t) {
      t.id();
      t.string('name');
      t.timestamps();
    });
  },
  down: () {
    Schema.dropIfExists('items');
  },
);
''';

  static const _projectModel = '''
import 'package:lyn_dart/lyn_dart.dart';

/// A row of `projects`: `Model.query(Project.new).where('owner_id', 1).get()`.
class Project extends Model {
  @override
  String get table => 'projects';

  /// Columns that `Model.create` and `fill` may set.
  @override
  List<String> get fillable => const ['name', 'owner_id'];

  @override
  bool get timestamps => true;
}
''';

  static const _projects = '''
import '../../../app/models/project.dart';

@Auth()
List<Dict> myProjects() =>
    Db.table('projects').where('owner_id', '=', Auth.user()['id']).orderBy('id', 'DESC').get();

@Auth()
@RateLimit(max: 30, perSeconds: 60)
List<Dict> addProject(String name) {
  final clean = validate({'name': name}, {'name': 'required|string|max:120'});
  Model.create(Project.new, {'name': clean['name'], 'owner_id': Auth.user()['id']});
  return myProjects();
}

// @Auth() on each function that a handler calls, not only on the page: anyone can call them. And each keeps to the caller's own rows
@Auth()
List<Dict> removeProject(int id) {
  final gone = Db.table('projects').where('id', id).where('owner_id', Auth.user()['id']).delete();
  if (gone == 0) throw RpcError('You have no such project', 404);
  return myProjects();
}

LynNode Projects() {
  if (!Auth.check()) Page.redirect('/login');
  Page.title('Projects');
  List<Dict> projects = state(myProjects());
  var name = state('');
  var error = state('');

  return (
    <section>
      <h1>Projects</h1>
      <form onSubmit={(e) {
        e.preventDefault();
        try {
          projects = addProject(name);
          name = '';
          error = '';
        } catch (err) {
          error = err.message;
        }
      }}>
        <input value={name} required placeholder="Name" aria-label="Name" onInput={(e) { name = e.target.value; }} />{' '}
        <button>Add</button>
        <p class="error" role="alert">{error}</p>
      </form>
      <ul>
        {projects.map((p) => (<li key={p['id']}>{p['name']} <button type="button" onClick={() {
          try {
            projects = removeProject(p['id']);
            error = '';
          } catch (err) {
            error = err.message;
          }
        }}>Delete</button></li>)).toList()}
      </ul>
    </section>
  );
}
''';

  static const _settings = '''
@Auth()
void saveName(String name) {
  final clean = validate({'name': name.trim()}, {'name': 'required|max:80'});
  Db.table('users').where('id', Auth.user()['id']).update({'name': clean['name']});
  // Auth.user() is the copy made when the user signed in
  Auth.actingAs({...Auth.user(), 'name': clean['name']});
}

LynNode Settings() {
  if (!Auth.check()) Page.redirect('/login');
  Page.title('Settings');
  var name = state(str(Auth.user()['name']));
  var message = state('');

  return (
    <section>
      <h1>Settings</h1>
      <p>{Auth.user()['email']}</p>
      <form onSubmit={(e) {
        e.preventDefault();
        try {
          saveName(name);
          message = 'Saved';
        } catch (err) {
          message = err.message;
        }
      }}>
        <label>Name <input name="name" autocomplete="name" required value={name} onInput={(e) { name = e.target.value; }} /></label>
        <button>Save</button>
        <p role="status">{message}</p>
      </form>
    </section>
  );
}
''';

  static const _projectsTable = '''
import 'package:lyn_dart/lyn_dart.dart';

final migration = Migration(
  name: '002_create_projects',
  up: () {
    Schema.create('projects', (t) {
      t.id();
      t.string('name');
      t.integer('owner_id').index();
      t.timestamps();
    });
  },
  down: () {
    Schema.dropIfExists('projects');
  },
);
''';
}
