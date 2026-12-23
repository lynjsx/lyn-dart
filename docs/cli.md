# Command Line

`lynd` makes, checks, runs and builds apps. [Getting Started](getting-started.md#install) has the installation.

Commands work on the app in the current folder, the one with `lyn.json`. `serve`, `check`, `build`, `list` and `split:plan` take the folder of
another one as an argument, or with `--dir`; the others with `--dir`.

| Command | Does |
| --- | --- |
| `lynd new <name> [--minimal\|--api\|--saas]` | Makes an app. See [below](#new-apps) |
| `lynd serve [dir] [--port 8080] [--host 127.0.0.1] [--admin] [--service NAME]` | Runs the app and [compiles it again](hot-reloading.md) when a file changes |
| `lynd serve --split [--replicas N]` | The same, with each [service](microservices.md) in a process of its own |
| `lynd check [dir]` | Finds mistakes in markup, and code that the browser can't run |
| `lynd build [dir]` | Writes the app as Dart code, for [a binary](building-and-deploying.md) and [tests](testing.md). `lynd compile` is the same |
| `lynd build --exe [--out dist] [--target-os linux --target-arch x64]` | Makes [a folder for the server](building-and-deploying.md): program, scripts and static files |
| `lynd list [dir]` | Shows pages, endpoints, server functions and permissions |
| `lynd make <Component>`, `lynd make:page <name>` | Writes `ui/components/<Component>.lynd` or `ui/pages/<name>.lynd`. An existing file is kept, here and below |
| `lynd make:crud <Name> [field:type …] [--auth] [--force]` | Writes a [page for a table](#a-page-for-a-table), and the migration |
| `lynd make:model <Name>` | Writes a [model](database.md#models) to `lib/models/` |
| `lynd make:migration <name>` | Writes a [migration](database.md#migrations) to `migrations/` |
| `lynd ui:list`, `ui:add`, `ui:crud`, `ui:export`, `ui:install` | [UI components](ui-components.md) |
| `lynd split:plan [--replicas N]`, `lynd service:keygen [name]` | [Microservices](microservices.md) |
| `lynd lsp` | The [language server](editors.md) |
| `lynd version`, `lynd help` | |

These start your app without serving it, and work with its database, jobs and tasks. They take `--dir` too:

| Command | Does |
| --- | --- |
| `lynd migrate`, `migrate:status`, `migrate:rollback` | [Migrations](database.md#migrations) |
| `lynd queue:work [--watch] [--queue NAME]` | Runs the [jobs](queue-and-schedule.md) that are due; with `--watch` it goes on |
| `lynd queue:status`, `queue:failed`, `queue:retry <id>` | Looks after jobs |
| `lynd schedule:list`, `schedule:run`, `schedule:work` | Lists [scheduled tasks](queue-and-schedule.md#schedules), runs those of this minute, or goes on and runs each at its time |

## Serving

```bash
lynd serve
# Lyn Dart dev server running at http://127.0.0.1:8080
#   Lyn Studio:    http://127.0.0.1:8080/_lyn/studio
lynd serve examples/kanban --port 8764
```

- A folder without `lyn.json` is refused: `There is no lyn.json in /srv, so this is not the folder of a Lyn app.`
- `--port 0` takes a free port and prints it.
- When the port is taken, the command ends with `Can't listen on 127.0.0.1:8080`.
- `--host 0.0.0.0` lets other devices in your network open the app. Studio still answers this computer only.
- An unknown option is ignored. Values can be written `--port 9000` or `--port=9000`.
- The app runs with the folder you are in as its working directory, also when it is another app's.
- `APP_ENV=production lynd serve` runs in [production mode](building-and-deploying.md#what-production-mode-changes), without watching.

## A page for a table

```bash
lynd make:crud Product title price:float 'note:text?' active:bool --auth
# Created /app/ui/pages/products.lynd
# Created /app/migrations/1797654321000_create_products.dart
lynd migrate
```

`/products` then lists the rows, with search, pages, a form to add and change, and delete. The input is checked on the server, and the page
is yours to change.

| Type | In the form | In the table |
| --- | --- | --- |
| `string`, or no type | A line, at most 255 letters | `string` |
| `text` | Several lines | `text` |
| `int`, `float` | A number | `integer`, `float` |
| `bool` | A checkbox | `boolean` |
| `date` | A date, kept as `2026-12-19` | `string` |

A `?` at the end lets a field be empty. Put quotes around it, because many shells read `?` themselves. **Without `--auth` everyone who can open the app
can change the rows.** Existing files are kept unless you add `--force`.

The page's functions ask the database for its own columns only, because the browser gets everything they return: a column that you add to the page goes
into the `select([…])` of its `list…()` function too. Whole numbers past 9007199254740991, which a browser would round, are texts in the page
([`LynJson.exact`](browser-stdlib.md#small-differences)), so that such an id is still the row's own. [Studio](studio.md) makes the same page for a table that
is there. It leaves out columns that hold secrets by their names (`password_hash`, `api_key`, …) and those that decide who may do what (`role`, `is_admin`,
`permissions`, …), unless you name them.

**Make pages again that a version before 0.5.2 wrote** (`--force`, with the same fields), or put `.select(['id', 'title', …])` after `Db.table(…)` in their `list…()`
functions. They send every column of the table to the browser, also a password's hash that the page doesn't show, and change or delete the wrong row when ids are larger than
9007199254740991.

## New apps

`lynd new shop` writes `shop/` with `lyn.json`, `.env` (with a fresh `APP_KEY`), `.env.example`, and `ui/pages/index.lynd`.

| Option | Difference |
| --- | --- |
| none, or `--saas` | The home page has a counter and a form that calls the server. The admin console is on |
| `--minimal` | The same page, admin console off |
| `--api` | An endpoint `/api/health` and a page that mentions it. Admin console off |

A folder that exists must be empty: `Target directory "shop" already exists and is not empty.`

No `.gitignore` is written. Yours should have `.env`, `.lyn-cache/`, and the database.

## Checking in CI

```bash
lynd check
dart analyze .lyn-cache/gen/b1
dart --packages=.lyn-cache/.dart_tool/package_config.json test/app_test.dart
```

| Step | Finds |
| --- | --- |
| `lynd check` | Unclosed tags, unknown components, `onclick={…}`, Dart that the browser can't run. Ends with status 1 and lines like `/app/ui/pages/index.lynd:4:12: Mismatched closing tag </div> (expected </p>)` |
| `dart analyze` | Mistakes in the Dart code, with lines of the generated files. The first line of each names the `.lynd` file |
| Your tests | The rest, also [in a browser](testing.md#in-the-browser) |

`lynd check` also writes the code that the second step reads.

## Looking around

```text
$ lynd list
Pages (2):
  /products/{sku}              -> Product
  /                            -> Index
Endpoints (1):
  GET        /api/items               -> items()
Server Functions / RPC (1):
  addToCart(String sku)
RBAC Permissions (1):
  - items.edit
```

Server functions in this list can be called by anyone who can reach the app. Check that each one has a guard, or needs none.
