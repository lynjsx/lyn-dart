# Project structure and lyn.json

Every Lyn port (PHP, Go, Python, Ruby, Dart and the rest) uses the same project layout and the same `lyn.json` keys, so a Lyn app looks the same
whatever language runs it. Only the code entry and the module syntax change. In lyn-dart the code entry is `app/boot.dart`.

## The layout

`lynd new my-app` creates:

```text
my-app/
├── lyn.json              the project's settings (below)
├── .env                  APP_NAME, APP_ENV, APP_KEY (random); never committed
├── .env.example          the same without the key, to commit
├── .gitignore            .env, the cache, the database, storage/
├── ui/
│   ├── pages/            pages: ui/pages/index.lynd is /, ui/pages/layout.lynd wraps them
│   └── components/       components the pages use
├── public/               static files (images, CSS, favicon), served as they are
├── database/
│   ├── app.sqlite        the default SQLite database (made on first use, not committed)
│   └── migrations/       migrations, run in the order of their file names
└── app/                  plain Dart code, with the bootstrap: app/boot.dart
```

Other folders under `ui/` are yours: `ui/api/` for JSON endpoints, `ui/billing/` for a team's feature. Every `.lynd` file under a source folder
belongs to the app, and what it declares can be used in all the others without an import. A Dart file in `app/` is
[imported](getting-started.md#plain-dart-files).

## File extensions

A source file ends in `.lynd` or in `.ldart`: `Card.lynd` and `Card.ldart` are the same kind of file. Use the one you like, or both in one
project; components, pages, layouts and hot reloading work across them. To switch, rename the files: nothing in them changes, and addresses stay
the same (`ui/pages/about.ldart` is still `/about`).

`"extension"` in `lyn.json` says which one the generators write (`lynd make`, `make:crud`, `ui:add`, Studio's UI kit).
`lynd new my-app --ext=ldart` starts an app with it. A component can't be in two files, so `Card.lynd` and `Card.ldart` that both declare `Card` are an
error that names both, and so are two layouts of one folder and two pages of one address. The generators replace or refuse the file that is
there, whichever extension it has.

Every Lyn port has two extensions: its own `.lyn…` one, and `l` with the language's (`.lpy`, `.lrs`, `.lgo`).

## lyn.json

```json
{
  "name": "My App",
  "sources": ["ui"],
  "pages": "ui/pages",
  "components": "ui/components",
  "extension": "lynd",
  "public": "public",
  "cache": ".lyn-cache",
  "navigation": "spa",
  "bootstrap": "app/boot.dart",
  "database": "database/app.sqlite",
  "migrations": "database/migrations",
  "port": 8080
}
```

Every key may be left out; the default is used then, as it is for `null`. `lynd new` writes them all, so they are easy to find and change. Paths
start at the folder of `lyn.json`; absolute ones work too.

| Key | Meaning | Default |
| --- | --- | --- |
| `name` | The app's name: `<title>` of pages that set none, and the Admin Console's title (`<name> Admin`) | none (`Lyn Dart App`, `Lyn Admin`) |
| `sources` | The source folders. Dart has no namespaces, so a list is all it needs; of an object, as other ports write it (`{"ui": "App\\Ui"}`), the keys are the folders | `["ui"]` |
| `pages` | The pages folder; `false` for none (`@Route` still works) | `pages` in the first source folder |
| `components` | Where `lynd make`, `ui:add`, Studio and the [remote components](ui-components.md#components-from-a-repository) put components | `components` in the first source folder |
| `extension` | What the generators name source files: `"lynd"` or `"ldart"`. Files of both are always read | `"lynd"` |
| `public` | Static files, served as they are, but never files whose names start with a dot. A folder of its own | `public` |
| `cache` | Generated code, sessions while developing, the file cache. Give it a folder of its own; a build deletes only what an earlier one made there | `.lyn-cache` |
| `navigation` | `"spa"`: links swap the page in place and keep shared layouts; `"mpa"`: every link loads a whole page. See [Navigation](pages.md#navigation) | `"spa"` |
| `bootstrap` | The Dart file that runs before the first request: connections, sign-in, jobs. See [below](#the-bootstrap-file) | `app/boot.dart` when that file exists |
| `database` | The default SQLite database, or `":memory:"`; `sqlite:` in front of it is fine, another kind of database is refused. Used when the bootstrap file connects none. Opened by the first query | none |
| `migrations` | The migrations folder: `lynd migrate`, `make:migration`, Studio | `database/migrations` |
| `port` | The port of `lynd serve` unless `--port` is given, and of the built program without `PORT` | `8080` |

lyn-dart also reads:

| Key | Meaning | Default |
| --- | --- | --- |
| `admin` | `true`: the [admin console](admin.md) with its default settings, also in production | `false` |
| `storage` | Available as `app.config.storageDir` | `storage` |
| `services` | Where the [microservices](microservices.md) are: `{"billing": "http://10.0.0.5:9001"}`, or a list of addresses | none |
| `dev` | Development mode for code that loads the settings itself. `lynd serve` decides it by itself | |

A key that lyn-dart doesn't know is ignored. A value of the wrong kind (`"port": "http"`) is named in the terminal, its default is used, the rest of
the file still counts, and `lynd check` and `lynd build` fail with it. A file that isn't a JSON object stops every command, and so does a wrong
`sources` or `bootstrap`: without the bootstrap file an app would run without its rules. Windows line endings and a byte order mark are fine.

In Dart, `app.config` has them: `name`, `port`, `databaseFile`, `migrationsDir`, `componentsDir`, `pagesDir`, `publicDir`, `cacheDir`,
`navigation`.

## The bootstrap file

```dart
// app/boot.dart
import 'package:lyn_dart/lyn_dart.dart';

void bootstrap(LynApp app) {
  Live.allow('table:notes');
}
```

It can't be `async`. Its database is the one of `lyn.json`, unless it calls `Db.connect(...)` itself.

## Folder names and case

The standard folders are lowercase. Projects with `ui/Pages` or `ui/Components` keep working: the folder's name is taken as it is on disk. Page files
are lowercase (`ui/pages/index.lynd`), component files have their component's name (`ui/components/Counter.lynd`).

## What `lynd new` writes

| Preset | `ui/` | Other |
| --- | --- | --- |
| (default) | layout, home, `/register`, `/login`, `/dashboard`, `<Counter>` | A `users` table, sign-up and sign-in |
| `--minimal` | layout, home, `<Counter>` | No database code (`database` still works) |
| `--api` | `ui/api/health.lynd`, `ui/api/items.lynd` | An `items` table |
| `--saas` | the default ones, `/projects`, `/settings` | `users` and `projects` tables, `app/models/project.dart` |

The app's name comes from its folder: `lynd new my-shop` names it "My Shop". The folder may exist when it is empty, or has only `.git`.
After `lynd migrate` people sign up at `/register`. While developing there is an admin in advance, `admin@example.com` with the password `password`; in
production there is no account until somebody signs up ([The first account](building-and-deploying.md#the-first-account)).

## Older projects

Projects made before this layout keep working unchanged:

- `"title"` and `"ui"` are read as `"name"` and `"sources"`, and `"ssr"` as `"mpa"`.
- `migrations/` is used while there is no `database/migrations/`.
- `bootstrap.dart` is found when `lyn.json` names it, and Dart files in `lib/` are watched and imported as before.

The old names are said once at the start:

```text
lyn.json: "ui" is now "sources": ["ui"], the folder migrations/ is now database/migrations/, "title" is now "name"
```

To move to the standard layout:

1. `mkdir -p app database && git mv bootstrap.dart app/boot.dart`, move `lib/` to `app/` and `migrations/` to `database/migrations/`, and correct the
   imports: `../../../lib/x.dart` in a `.lynd` file is now `../../../app/x.dart`.
2. Rename the keys, and take `"bootstrap": "bootstrap.dart"` out or set it to `app/boot.dart`.
3. Name the SQLite file in `"database"`, where it is now, and take `Db.connect(...)` out of the bootstrap file.

The examples in `examples/` have this layout. What else changed is in [Upgrading](upgrading.md).
