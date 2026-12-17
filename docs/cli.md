# Command Line

`lynd` makes, checks, runs and builds apps. [Getting Started](getting-started.md#install) has the installation.

Commands work on the app in the current folder, the one with `lyn.json`. `serve`, `check`, `build`, `list` and `split:plan` take the folder of
another one as an argument, or with `--dir`; the others with `--dir`.

| Command | Does |
| --- | --- |
| `lynd new <name> [--minimal\|--api\|--saas]` | Makes an app. See [below](#new-apps) |
| `lynd serve [dir] [--port 8080] [--host 127.0.0.1] [--admin] [--service NAME]` | Runs the app and [compiles it again](hot-reloading.md) when a file changes |
| `lynd check [dir]` | Finds mistakes in markup, and code that the browser can't run |
| `lynd build [dir]` | Writes the app as Dart code, for [a binary](building-and-deploying.md) and [tests](testing.md). `lynd compile` is the same |
| `lynd list [dir]` | Shows pages, endpoints, server functions and permissions |
| `lynd make <Component>`, `lynd make:page <name>` | Writes `ui/components/<Component>.lynd` or `ui/pages/<name>.lynd`. An existing file is kept, here and below |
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
| `lynd schedule:list`, `schedule:run` | Lists [scheduled tasks](queue-and-schedule.md#schedules), or runs those of this minute |

## Serving

```bash
lynd serve
# Lyn Dart dev server running at http://127.0.0.1:8080
#   Lyn Studio:    http://127.0.0.1:8080/_lyn/studio
lynd serve examples/kanban --port 8764
```

- A folder without `lyn.json` is refused: `There is no lyn.json in /srv, so this is not the folder of a Lyn app.`
- When the port is taken, the command ends with `Can't listen on 127.0.0.1:8080`.
- `--host 0.0.0.0` lets other devices in your network open the app. Studio still answers this computer only.
- An unknown option is ignored. Values can be written `--port 9000` or `--port=9000`.
- The app runs with the folder you are in as its working directory, also when it is another app's.
- `APP_ENV=production lynd serve` runs in [production mode](building-and-deploying.md#what-production-mode-changes), without watching.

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
