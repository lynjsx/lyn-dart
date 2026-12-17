# Command Line

`lynd` makes, checks, runs and builds apps. [Getting Started](getting-started.md#install) has the installation.

Commands work on the app in the current folder. Most take another one with `--dir`; `check`, `build` and `list` take it as their first
argument.

| Command | Does |
| --- | --- |
| `lynd new <name> [--minimal\|--api\|--saas]` | Makes an app. See [below](#new-apps) |
| `lynd serve [--dir DIR] [--port 8080] [--host 127.0.0.1] [--admin]` | Runs the app and compiles it again when a `.lynd` file changes |
| `lynd check [dir]` | Finds mistakes in markup |
| `lynd build [dir]` | Writes the app as Dart code, for [a binary](building-and-deploying.md) and [tests](testing.md). `lynd compile` is the same |
| `lynd list [dir]` | Shows pages, endpoints, server functions and permissions |
| `lynd make <Component>`, `lynd make:page <name>` | Writes `ui/components/<Component>.lynd` or `ui/pages/<name>.lynd`. **An existing file is replaced** |
| `lynd make:migration <name>` | Writes a [migration](database.md#migrations) to `migrations/` |
| `lynd ui:list`, `ui:add`, `ui:crud`, `ui:export`, `ui:install` | [UI components](ui-components.md) |
| `lynd split:plan [--replicas N]`, `lynd service:keygen [name]` | [Microservices](microservices.md) |
| `lynd lsp` | The [language server](editors.md) |
| `lynd version`, `lynd help` | |

These exist too, but aren't of use in 0.8.1:

| Command | Why |
| --- | --- |
| `queue:work`, `queue:status`, `queue:failed`, `queue:retry`, `schedule:list`, `schedule:run` | They don't load the app, so they see no jobs or tasks. [Run them in the app](queue-and-schedule.md) |
| `make:model` | The code it writes doesn't compile. See [Models](database.md#models) |
| `serve --service NAME` | Doesn't protect the node yet. Set `LYN_SERVICE` instead: see [Microservices](microservices.md) |

There is no `migrate` command: migrations run from the bootstrap file.

## Serving

```bash
lynd serve
# Lyn Dart dev server running at http://127.0.0.1:8080
#   Lyn Studio:    http://127.0.0.1:8080/_lyn/studio
lynd serve --dir examples/kanban --port 8764
```

- A folder name without `--dir` is ignored: `lynd serve examples/kanban` serves the current folder. See
  [Getting Started](getting-started.md#make-an-app).
- `--host 0.0.0.0` lets other devices in your network open the app. Studio still answers this computer only.
- An unknown option is ignored. Values can be written `--port 9000` or `--port=9000`.
- The app runs with the folder you are in as its working directory, also with `--dir`.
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
| `lynd check` | Unclosed tags, unknown components, `onclick={…}`. Ends with status 1 and lines like `/app/ui/pages/index.lynd:4:12: Mismatched closing tag </div> (expected </p>)` |
| `dart analyze` | Mistakes in the Dart code, with lines of the generated files. The first line of each names the `.lynd` file |
| Your tests | The rest. [Testing](testing.md#in-the-browser) has a check for the browser code as well |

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
