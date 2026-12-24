# Lyn Dart (`.lynd`)

Write a web app in Dart: pages, the parts that react in the browser, and server functions, together in `.lynd` files. The server renders
HTML. Event handlers are translated to JavaScript, and a handler that calls a server function makes the HTTP request for you. Lyn Dart needs
Dart 3.5 or newer and has no package dependencies.

**[Lyn Dart on lynjsx.com](https://lynjsx.com/dart)** · [Guides](https://lynjsx.com/dart/docs) · [Live demos](https://lynjsx.com/dart/demo)

Version 0.7.0 is an early release. Read [Limits](docs/limits.md) and [Security](docs/security.md#check-these-first) before you put an app
online.

Lyn Dart belongs to the [LynJSX](https://lynjsx.com) family, with the same ideas for other languages.

## An example

```dart
// app/boot.dart
import 'package:lyn_dart/lyn_dart.dart';

void bootstrap(LynApp app) {
  Schema.create('notes', (t) {
    t.id();
    t.string('body', 140);
  });
  Live.allow('table:notes');
}
```

```dart
// ui/pages/index.lynd
List<Dict> listNotes() => Db.table('notes').orderBy('id', 'DESC').limit(50).get();

void addNote(String body) {
  Db.table('notes').insert(validate({'body': body}, {'body': 'required|min:2|max:140'}));
}

LynNode Index() {
  Page.title('Notes');
  List<dynamic> notes = live(listNotes());
  var draft = state('');
  var error = state('');

  return (
    <main>
      <h1>Notes</h1>
      <form onSubmit={(e) {
        e.preventDefault();
        try {
          addNote(draft);
          notes = listNotes();
          draft = '';
          error = '';
        } catch (err) {
          error = get(fieldErrors(err), 'body', err.message);
        }
      }}>
        <input value={draft} onInput={(e) { draft = e.target.value; }} />
        <button>Add</button>
      </form>
      <p class="error">{error}</p>
      <ul>{notes.map((n) => <li key={n['id']}>{n['body']}</li>).toList()}</ul>
    </main>
  );
}
```

```json
{ "name": "Notes", "database": "database/app.sqlite" }
```

- `listNotes` and `addNote` run on the server. The handler calls `addNote` as if it were local.
- `live(...)` asks again when the table changes, so a note added in one window shows up in the others.
- The page works as HTML before any script runs.

## Quickstart

You need Dart 3.5 or newer and SQLite. On a Mac: `brew install dart-lang/dart/dart`. On Ubuntu or Debian: `sudo apt install git libsqlite3-0`, and Dart from
[Google's packages](docs/getting-started.md#requirements), since the system has none.

```bash
git clone https://github.com/lynjsx/lyn-dart
cd lyn-dart && dart pub get
export PATH="$PWD/bin:$PATH"

cd .. && lynd new hello && cd hello
lynd migrate
lynd serve                # http://127.0.0.1:8080. Sign up at /register
```

And later:

```bash
lynd make:crud Tea --fields=name:string,price:float   # a page over a table, and its migration
lynd check                # mistakes in markup and browser code
lynd build --exe          # a folder for the server: dist/, with the program dist/server
```

To look at one of the [example apps](examples), name it, from the repository's folder:

```bash
lynd serve examples/kanban --port 8764
```

| Example | |
| --- | --- |
| [`examples/site`](examples/site) | A small tea shop: pages, a layout, a cart |
| [`examples/kanban`](examples/kanban) | A project board with SQLite, drag and drop, uploads, jobs |
| [`examples/roster`](examples/roster) | Shift planning for a hospital |
| [`examples/coop`](examples/coop) | A portal for a cooperative: members, loans, a shop |

## What is in it

| Part | | Guide |
| --- | --- | --- |
| Components | `state()`, `if` and `switch` that follow it, derived values, `context()`, `call()`, drag and drop. Pages without interactive parts can do without scripts | [Components](docs/components.md) |
| Pages | Files as URLs, parameters, nested layouts, titles, 404 | [Pages](docs/pages.md) |
| Server functions | Called from handlers, with checked arguments, `@Auth`, `@Permission` and `@RateLimit` | [Components](docs/components.md#server-functions) |
| Endpoints | `@Route`, uploads, `validate()`, CORS | [Endpoints](docs/endpoints.md) |
| Database | SQLite without a package: queries, tables, migrations, models | [Database](docs/database.md) |
| Auth | Passwords, sessions, tokens, OAuth, roles and permissions in markup: `<button permission="tasks.delete">`, `isAllowed('…')` | [Auth](docs/auth-and-middleware.md) |
| Live updates | `live()` with channels that are closed until you open them | [Live Updates](docs/live.md) |
| Background work | Jobs with progress, a cron-like schedule | [Jobs](docs/queue-and-schedule.md) |
| Storage, mail, cache | Local disk and S3, SMTP and HTTP services, memory, files and Redis | [Storage](docs/uploads-and-storage.md), [Mail](docs/mail.md), [Cache](docs/cache.md) |
| Admin console | `/_lyn/admin`: functions marked `@Admin`, CSV import and export, roles and Permission Objects | [Admin Console](docs/admin.md) |
| Tools | `AppTester`, a language server, Studio, one binary for production | [Testing](docs/testing.md), [Editors](docs/editors.md), [Studio](docs/studio.md), [Deploying](docs/building-and-deploying.md) |

## Documentation

- Start: [Getting Started](docs/getting-started.md), [Project structure](docs/project-structure.md), [Snippets](docs/snippets.md), [Command Line](docs/cli.md)
- Pages and components: [Components](docs/components.md), [Pages, Layouts and Navigation](docs/pages.md), [Shared Context](docs/context.md),
  [Dart in the Browser](docs/browser-stdlib.md), [UI Components](docs/ui-components.md)
- Server: [JSON Endpoints and Validation](docs/endpoints.md), [Database](docs/database.md), [Cache](docs/cache.md),
  [Uploads and Storage](docs/uploads-and-storage.md), [Mail](docs/mail.md),
  [Auth, Permissions and Middleware](docs/auth-and-middleware.md), [Admin Console](docs/admin.md), [Security](docs/security.md)
- Live and background: [Live Updates](docs/live.md), [Jobs and Schedules](docs/queue-and-schedule.md),
  [Microservices](docs/microservices.md)
- Working with it: [Hot Reloading](docs/hot-reloading.md), [Lyn Studio](docs/studio.md), [Editors](docs/editors.md),
  [Testing](docs/testing.md), [Building and Deploying](docs/building-and-deploying.md), [Limits](docs/limits.md),
  [Upgrading](docs/upgrading.md)

For AI assistants there is [llms.txt](llms.txt).

## Working on Lyn Dart

```bash
dart analyze lib/ bin/ test/
dart run test/run_all.dart      # needs Node.js; also compiles the code in the guides
npm ci && npm run build         # only after changing runtime/
```

Report security problems as described in [SECURITY.md](SECURITY.md). Lyn Dart is under the license in [LICENSE](LICENSE).
