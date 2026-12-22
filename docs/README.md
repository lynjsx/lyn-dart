# Documentation

The guides for Lyn Dart 0.5.1. New here? Read [Getting Started](getting-started.md), then [Components](components.md) and
[Pages](pages.md), and look at [Limits](limits.md) for what it doesn't do.

## Start

| Guide | About |
| --- | --- |
| [Getting Started](getting-started.md) | Install, a first page, `.env` |
| [Project structure](project-structure.md) | Folders, every key of `lyn.json`, what `lynd new` writes |
| [Snippets](snippets.md) | Short recipes to copy |
| [Command Line](cli.md) | Every `lynd` command, and checks for CI |

## Pages and components

| Guide | About |
| --- | --- |
| [Components](components.md) | Markup, state, events, server functions, `call()`, drag and drop |
| [Pages, Layouts and Navigation](pages.md) | URLs, parameters, titles, layouts, 404 |
| [Shared Context](context.md) | State that several components share; layers |
| [Dart in the Browser](browser-stdlib.md) | What handlers and changing markup can use |
| [UI Components](ui-components.md) | `Pagination`, `CrudPanel`, `DataTable`, `VirtualList`, components from GitHub |

## Server

| Guide | About |
| --- | --- |
| [JSON Endpoints and Validation](endpoints.md) | `@Route`, requests, responses, `validate()`, CORS |
| [Database](database.md) | SQLite, queries, tables, migrations, models |
| [Cache](cache.md) | Memory, files, Redis |
| [Uploads and Storage](uploads-and-storage.md) | Checking files, progress, local disk and S3 |
| [Mail](mail.md) | Components as mail, SMTP and HTTP services |
| [Auth, Permissions and Middleware](auth-and-middleware.md) | Sign-in, guards, roles, sessions, tokens, OAuth |
| [Admin Console](admin.md) | `/_lyn/admin`, `@Admin`, Permission Objects |
| [Security](security.md) | What to check first, headers, proxies, secrets |

## Live and background

| Guide | About |
| --- | --- |
| [Live Updates](live.md) | `live()`, channels, who may listen |
| [Jobs and Schedules](queue-and-schedule.md) | Background jobs with progress, cron, events |
| [Microservices](microservices.md) | Running some functions in another process |

## Working with it

| Guide | About |
| --- | --- |
| [Hot Reloading](hot-reloading.md) | What `lynd serve` picks up |
| [Lyn Studio](studio.md) | Routes, database, jobs and requests while developing |
| [Editors](editors.md) | The language server, VS Code, Neovim, Helix |
| [Testing](testing.md) | `AppTester`, `BrowserSession` |
| [Building and Deploying](building-and-deploying.md) | One binary, what to copy, production mode |
| [Limits](limits.md) | What this version doesn't do |
| [Upgrading](upgrading.md) | What changes for an existing app |
