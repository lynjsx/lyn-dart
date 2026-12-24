# Command Line

`lynd` makes, checks, runs and builds apps. [Getting Started](getting-started.md#install) has the installation.

Commands work on the app in the current folder, or in the one that this folder is in: where `lyn.json` is. They take the folder of another one as their last
argument (`lynd check my-app`, `lynd make Card my-app`), or with `--dir`. Only `make:crud` takes nothing but `--dir`, since its words are fields.

An unknown command, an unknown option and a word too many are refused with exit code 1, and nothing is written. So is a folder without an app:
`There is no lyn.json in /srv or above: lynd new my-app makes an app`.

| Command | Does |
| --- | --- |
| `lynd new <name> [--minimal\|--api\|--saas] [--ext=ldart]` | Makes an app. See [below](#new-apps) |
| `lynd serve [dir] [--port N] [--host 127.0.0.1] [--admin] [--service NAME]` | Runs the app and [compiles it again](hot-reloading.md) when a file changes. The port is `lyn.json`'s, or 8080 |
| `lynd serve --split [--replicas N]` | The same, with each [service](microservices.md) in a process of its own |
| `lynd check [dir]` | Finds mistakes in markup, and code that the browser can't run |
| `lynd clear [dir]` | Deletes the builds in the cache folder. Sessions, caches and mails stay |
| `lynd build [dir]` | Writes the app as Dart code, for [a binary](building-and-deploying.md) and [tests](testing.md). `lynd compile` is the same |
| `lynd build --exe [--out dist] [--target-os linux --target-arch x64]` | Makes [a folder for the server](building-and-deploying.md): program, scripts and static files |
| `lynd list [dir]` | Shows pages, endpoints, server functions and permissions |
| `lynd make:component <Component>`, `lynd make:page <name>` | Writes `ui/components/<Component>.lynd` or `ui/pages/<name>.lynd`. An existing file is kept, here and below. `lynd make` is the same as `make:component` |
| `lynd make:crud <Name> [field:type …] [--public] [--virtual] [--force]` | Writes a [page for a table](#a-page-for-a-table), and the migration |
| `lynd make:model <Name>` | Writes a [model](database.md#models) to `app/models/` |
| `lynd make:migration <name>` | Writes a [migration](database.md#migrations) to `database/migrations/` |
| `lynd ui:list`, `ui:add <Name>`, `ui:add --all`, `ui:crud`, `ui:export`, `ui:install` | [UI components](ui-components.md) |
| `lynd split:plan [--replicas N]`, `lynd service:keygen [name]` | [Microservices](microservices.md) |
| `lynd lsp` | The [language server](editors.md) |
| `lynd version`, `lynd help` | |

These start your app without serving it, and work with its database, jobs and tasks:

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

- `--port 0` takes a free port and prints it.
- When the port is taken, the command ends with `Can't listen on 127.0.0.1:8080`.
- `--host 0.0.0.0` lets other devices in your network open the app. Studio still answers this computer only.
- Values can be written `--port 9000` or `--port=9000`.
- The app runs with the folder you are in as its working directory, also when it is another app's.
- `APP_ENV=production lynd serve` runs in [production mode](building-and-deploying.md#what-production-mode-changes), without watching.

## A page for a table

```bash
lynd make:crud Product title price:float 'note:text?' active:bool
# Created /app/ui/pages/products.lynd
# Created /app/database/migrations/2026_12_24_231527_create_products.dart
# Next: …
lynd migrate
```

`--fields=title,price:float,note:text?,active:bool` says the same in one option. `/products` then lists the rows, with search, pages, a form to add and change, and delete. The input is checked on the server, and the page
is yours to change.

| Type | In the form | In the table |
| --- | --- | --- |
| `string`, or no type | A line, at most 255 letters | `string` |
| `text` | Several lines | `text` |
| `int`, `float` | A number | `integer`, `float` |
| `bool` | A checkbox | `boolean` |
| `date` | A date, kept as `2026-12-19` | `string` |

A `?` at the end lets a field be empty. Put quotes around it, because many shells read `?` themselves. With `--virtual` the page shows a long list by its visible rows
only, instead of pages. [Studio](studio.md) makes the same page for a table that exists already. That page leaves out the columns
that hold secrets by their names (`password_hash`, `api_key`, ...) and those that decide who may do what (`role`, `is_admin`, `permissions`, ...),
and names in a comment those that a new row needs. Name them as fields if the page should show and change them.

Whole numbers past 9007199254740991, which a browser would round, are texts in the page: an id like that is still the row's own, and a form saves them as they were
([`LynJson.exact`](browser-stdlib.md#small-differences) in the page's functions). When the database keeps a row or leaves one out, the page says so.

Who may open the page and change the rows:

| | |
| --- | --- |
| Without an option, or `--auth` | Whoever is signed in. Others are sent to `/login`, and the page's functions answer 401. In an app without a sign-in page nobody gets in, which the command says |
| The page of `users`, the accounts | Admins: `@Auth('admin')`. The command prints how to make an account one |
| `--public` | Everyone who can open the app |

Without fields, a table that is in the database already gives the page its columns. The table of `LogEntry` is `log_entries`. Existing files are kept unless you add `--force`.

**Make pages again that a version before 0.5.2 wrote** (`--force`, with the same fields), or put `.select(['id', 'title', …])` after `Db.table(…)` in their `list…()`
functions. They send every column of the table to the browser, also a password's hash that the page doesn't show, and change or delete the wrong row when ids are larger than
9007199254740991.

## New apps

`lynd new shop` writes `shop/` in the [standard layout](project-structure.md), with every key of `lyn.json`, `.env` (with a fresh `APP_KEY`),
`.env.example` and `.gitignore`.

| Option | The app has |
| --- | --- |
| none | A layout, a home page, sign-up at `/register` and sign-in at `/login` with a `users` table, and `/dashboard` for who is signed in |
| `--minimal` | A layout and a home page |
| `--api` | Endpoints `/api/health` and `/api/items`, with a table, and no pages |
| `--saas` | The same as without an option, `/projects`, where each user has their own, and `/settings` |
| `--ext=ldart` | Files that end in [`.ldart`](project-structure.md#file-extensions). It goes with each of the others |

The command ends with what to do next. Run `lynd migrate` before the first `lynd serve`. In production there is no account in advance: the one that
`app/boot.dart` makes, `admin@example.com`, is for developing. A folder that exists must be empty, but for `.git`:
`The folder "shop" exists already and is not empty. Name another one.`

## Checking in CI

```bash
lynd check
dart analyze .lyn-cache/gen/b1
dart --packages=.lyn-cache/.dart_tool/package_config.json test/app_test.dart
```

| Step | Finds |
| --- | --- |
| `lynd check` | Unclosed tags, unknown components, annotations that don't exist or do nothing where they stand, `onclick={…}`, Dart that the browser can't run. Ends with status 1 and lines like `/app/ui/pages/index.lynd:4:12: Mismatched closing tag </div> (expected </p>)` |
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
