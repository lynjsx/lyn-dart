# Getting Started

Lyn Dart lets you write pages, browser interactions and server functions in one `.lynd` file. A component is a Dart function that
returns markup. The server renders it to HTML; the parts that react to state are compiled to a small piece of JavaScript.

## Requirements

- **Dart SDK 3.5 or newer** (below 4.0).
- **SQLite 3** on the system, if you use the database. It is loaded through `dart:ffi`: `libsqlite3.dylib` on macOS,
  `libsqlite3.so.0` on Linux, `sqlite3.dll` on Windows.
- **Node.js** only to work on Lyn Dart itself (its tests and the browser runtime). Apps don't need it.

Lyn Dart has no package dependencies.

## Install

The package isn't on pub.dev. Clone the repository and put its `bin` folder on your `PATH`:

```bash
git clone https://github.com/lynjsx/lyn-dart
cd lyn-dart && dart pub get
export PATH="$PWD/bin:$PATH"
lynd version
# lyn-dart 0.5.3 (.lynd)
```

Add the folder to `PATH` rather than linking the script from somewhere else: `bin/lynd` finds the framework from its own location.

## Make an app

```bash
lynd new hello
# Created "Hello" (default) in hello
#   cd hello
#   lynd migrate
#   lynd serve
# Sign in at /login with admin@example.com and the password "password" (only while developing).
cd hello
lynd migrate
lynd serve
# Lyn Dart dev server running at http://127.0.0.1:8080
#   Lyn Studio:    http://127.0.0.1:8080/_lyn/studio
#   Admin Console: http://127.0.0.1:8080/_lyn/admin
```

`lynd new --minimal` leaves out the accounts, `--api` the pages: [New apps](cli.md#new-apps).

Open `http://127.0.0.1:8080/`. `lynd serve` serves the app in the current folder, or in the one you name:

```bash
lynd serve examples/kanban --port 8764
```

## The first page

`ui/pages/index.lynd` is the page `/`. Replace it with this one:

```dart
// ui/pages/index.lynd
String greet(String name) {
  final clean = name.trim();
  return clean.isEmpty ? 'Hello from the server' : 'Hello, $clean';
}

LynNode Index() {
  Page.title('Hello');
  var name = state('');
  var reply = state('');
  var count = state(0);

  return (
    <main>
      <h1>Hello</h1>
      <p>Clicked <b>{count}</b></p>
      <button onClick={() { count = count + 1; }}>Add one</button>

      <input value={name} placeholder="Your name" onInput={(e) { name = e.target.value; }} />
      <button onClick={() { reply = greet(name); }}>Greet</button>
      <p>{reply}</p>
    </main>
  );
}
```

Save it and reload the page. What happens here:

- `Index` starts with a capital and returns `LynNode`, so it is a **component**. A file in `ui/pages` makes a page of one of its
  components: the one named like the file, or else the first one.
- `state(0)` makes a value that lives in the browser. Assigning to it in an event handler updates the markup that uses it.
- `greet` starts with a small letter: a plain Dart function, which stays on the server. A handler that calls it makes an HTTP
  request (`POST /_lyn/rpc`) and waits for the answer. There is no `await` to write.
- `Add one` makes no request at all.

## Project layout

```text
hello/
  lyn.json            configuration
  .env                secrets and settings of this machine (don't commit it)
  app/                plain Dart files; app/boot.dart runs once when the app starts
  database/           the SQLite file, and migrations/
  public/             files served as they are: /app.css is public/app.css
  ui/
    api/              JSON endpoints (any folder name will do)
    components/       components
    pages/            one file per page
```

Every `.lynd` file under `ui/` belongs to the app, whatever its folder. Public functions, classes and components in one can be used
in all the others without an import. Names must therefore be unique: two components of one name are the error
`Duplicate component name "Card": ui/components/Card.lynd:3 declares it too`.

`lyn.json` names these folders, the database, the port and how links load pages. [Project structure](project-structure.md) has every key with its
default.

## The bootstrap file

Channels, jobs, sign-in and middleware are set up in one Dart file, which runs before the first request:

```dart
// app/boot.dart
import 'package:lyn_dart/lyn_dart.dart';

void bootstrap(LynApp app) {
  Live.allow('table:notes');
}
```

The database is the SQLite file that `lyn.json` names (`"database": "database/app.sqlite"`), or another one that you
[connect](database.md#connecting) here. `app.config.root` is the app's folder: use it for paths, so the app works from any working directory.
`bootstrap` can't be `async`.

Changing this file, or another one in `app/`, starts the app again, like a change in a `.lynd` file (see [Hot Reloading](hot-reloading.md)).

## Environment variables

`.env` in the app's folder is loaded first, before the bootstrap file. A variable that the process already has wins over the file.

```text
APP_ENV=local
APP_KEY=6f1c…64 hex characters…
```

```dart
final key = Env.get('APP_KEY');               // null when it isn't set
final port = Env.get('PORT', '8080');         // with a default
final mode = env('APP_ENV', 'local');         // the same, shorter
final live = Env.isProduction();
print([key, port, mode, live]);
```

Values are strings; convert them yourself (`int.parse`). In the file:

- Lines may start with `export`, and values may be in quotes.
- `#` starts a comment, on a line of its own or after a space: `APP_ENV=production # the shop`. In quotes, or right after the `=`, it is part of the value.
- `${NAME}` is the value of another variable, but not in single quotes.
- The file is UTF-8, or Latin-1. One in UTF-16 is refused, since none of its lines could be read.

| Variable | Used for |
| --- | --- |
| `LYN_ENV`, else `APP_ENV` | `production` or `prod` turns on [production mode](building-and-deploying.md#what-production-mode-changes). So does any name but `development`, `dev`, `local`, `test` and `testing`, with a warning in the terminal: a misspelled one mustn't open Studio on a server |
| `APP_KEY` | Signs tokens, OAuth state and storage links. `lynd new` makes one. At least 32 bytes in production |
| `SESSION_SECURE_COOKIE` | `false` or `true` overrides when the session cookie is `Secure` |
| `LYN_TRUSTED_PROXIES` | Proxies whose `X-Forwarded-For` is believed, as addresses or CIDR ranges, separated by commas |
| `LYN_STUDIO_HOSTS` | More host names [Studio](studio.md) answers to |
| `LYN_ADMIN_USER` or `LYN_ADMIN_EMAIL`, `LYN_ADMIN_PASSWORD`, `LYN_ADMIN_PASSWORD_HASH`, `LYN_ADMIN_HOSTS` | [Admin console](admin.md#signing-in) |
| `LYN_SERVICE`, `LYN_SPLIT_SERVICES`, `INTERNAL_SERVICE_KEY`, `LYN_SERVICE_SIGNING_KEY`, `LYN_SERVICE_PUBLIC_KEYS` | [Microservices](microservices.md) |

## Plain Dart files

Code that has no markup can live in `app/`. A `.lynd` file imports it by a path that starts at the generated code, three folders
below the app:

```dart
// app/prices.dart
String money(int cents) => '\$${(cents / 100).toStringAsFixed(2)}';
```

```dart
// ui/pages/shop.lynd
import '../../../app/prices.dart';

LynNode Shop() {
  return (<p>Tea: {money(450)}</p>);
}
```

The path is `../../../app/…` in every `.lynd` file, also in one in a subfolder. Files in `app/` import each other with normal relative paths
(`import 'prices.dart';`). `dart:` libraries and `package:lyn_dart/lyn_dart.dart` (which `.lynd` files have already) work
everywhere; other packages don't work with `lynd serve` (see [Limits](limits.md#packages)).

## Checking the code

```bash
lynd check
# ✓ Checked 5 .lynd file(s) — 0 errors.
dart analyze .lyn-cache/gen/b1
# No issues found!
```

`lynd check` finds mistakes in markup, and code that the browser can't run. The second command finds mistakes in the Dart code, which
`lynd check` doesn't look at. Run both in CI ([CLI](cli.md#checking-in-ci)).

For errors and completion in `app/` in your editor, give the app a `pubspec.yaml` and run `dart pub get`:

```yaml
name: hello
publish_to: none
environment:
  sdk: ^3.5.0
dependencies:
  lyn_dart:
    path: ../lyn-dart
```

## Next

- [Components](components.md): state, handlers, server functions
- [Pages](pages.md): URLs, layouts, navigation
- [Project structure](project-structure.md): folders and `lyn.json`
- [Snippets](snippets.md): short recipes to copy
- [Building and Deploying](building-and-deploying.md)
- [Limits](limits.md): what this version doesn't do
