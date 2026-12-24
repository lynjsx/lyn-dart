# Upgrading

## From 0.6 to 0.7

- **`lynd make:crud` makes a page for who is signed in**, and that of `users` for admins. It was open to everyone. `--public` says so now; the pages that you have stay as they are.
- **A page behind `@Auth` sends visitors to `/login`** when the app has that page. It answered 401 before. Server functions and endpoints still do.
- Unknown options are refused, by every command. Look at scripts that pass one: it did nothing before.
- `lynd new` wants an empty folder, but for `.git`. A README or a license in it is no longer enough to go on.
- New migrations are named `2026_12_24_231527_create_teas`. Those with the older numbers stay valid and run before them.
- New tables of names with several words are `log_entries`, not `logentrys`. For a name whose table a migration has made already, the old one is used.
- A page without a title has the name of the app: `name` in `lyn.json`, else `APP_NAME`, else the folder's. It was `Lyn Dart App`.
- A command finds the app from a folder inside it, too.

## From 0.5 or older

What changes for an existing app that comes from 0.5 or older to 0.6.0. Older projects keep working; the points below are the ones to look at.

## The project

The layout and `lyn.json` are now those of every Lyn port: [Project structure](project-structure.md#older-projects) has the new names and
the steps. Nothing has to change.

- Files may also end in [`.ldart`](project-structure.md#file-extensions). A folder that has such files already for something else: they are read now.
- Two pages of one address, and two layouts of one folder, are an error. Before, one of them was left out without a word.
- `"database"` in `lyn.json` takes a file, `:memory:`, or either with `sqlite:` in front. Another kind of database is refused; `mysql:…` was the name of a
  file before.
- Without `lyn.json`, `config.migrationsDir` is `database/migrations`.

## Mistakes that are errors now

`lynd check` finds these, with file and line, and so does `lynd serve`:

- An annotation that doesn't exist. A misspelled `@Auth` was ignored, and the function was open. Your own annotations work as before when they exist in Dart.
- A Lyn annotation where it does nothing, such as `@Admin` on a component or `@Auth` above a class.
- A `(` after the name of a function or a component that is never closed.

## `.env`

Look at the file once: a server whose `.env` had a comment behind `APP_ENV=production` ran in development, with Studio open.

- A `#` after a space starts a comment, also behind a value. Put a value that has one in quotes.
- `${NAME}` is the variable by that name. In single quotes it stays as it is.
- A name of `APP_ENV` or `LYN_ENV` that Lyn doesn't know counts as production, with a warning. `development`, `dev`, `local`, `test` and `testing` are development.
- A file in UTF-16 is refused, and one in Latin-1 can be read.
- A `.env` that is there and can't be read stops the app: also one in a folder without access, a folder by that name, and a link to nothing. Before, only a
  file without read permission did. `Env.isProduction()` says true after such an error, unless a variable of the environment says otherwise.

## Errors

The error page with source code and stack is for a browser on your own computer. Others get a page without them, also in development. Code that calls
`DevErrorPage.render` itself must pass the `request`, or everybody gets the plain page.

A page that watches a job gets `The job failed` while developing too, unless the job threw an `RpcError`. The terminal and Studio have the reason.

## Admin Console

The [console](admin.md) has a new page and a new API, the same in every port.

| Before | Now |
| --- | --- |
| Only an app that asked for it had the console | While you develop with `lynd serve`, every app has it at `/_lyn/admin`. In production only with `"admin": true` or `app.admin(…)` |
| An unreachable database: open to you, or 500 | The page answers 403 and the API 503, until it is back. The password from the environment works |
| A `guard` that throws: 500 | The page answers 403 and the API 503. An `RpcError` of yours is answered as it is |
| While developing, open to you without signing in | The same, unless the database has a `users` table: then an administrator's account signs in, or one click at your own computer. `requireLogin: false` is the old way |
| Only `@Admin` functions | Also functions and endpoints that look like an administrator's, by name, path or ability. `autoDiscover: false` leaves them out |
| `builtInLogin: false` answers 403 | It redirects to `/login` |
| Item ids `rpc:<function>`, `ep:<function>` and the registered id | `admin_rpc:<function>`, `endpoint:GET:/path`, `registered:<id>` |
| `invoke` answers `{"ok": true, "data": …}` | `{"ok": true, "status": 200, "result": …, "durationMs": …}` |
| `{"op": "delete"}` on `rbac/…` | The method `DELETE` |
| `op`s of `rbac/groups` for one role or member | `roleIds` and `memberIds`, whole |
| `POST rbac/inspect` with `user` | `GET rbac/inspect?userId=…` |
| Signed in with the password from the environment, for as long as the session | Until that password or name changes. Everybody signs in once more after the upgrade |
| `exportCsv: false` hides the CSV button | It has no effect |

## Studio

- Its [API](studio.md#the-api) has the names and shapes of every port.
- It looks through tunnels and proxies at whom they connect for. A development server that you reach through one refuses Studio now, unless the request
  comes from your own computer. See [Tunnels, proxies and other computers](studio.md#tunnels-proxies-and-other-computers).
- `allowWrite`, `force` and the like are on with JSON's `true` only.
- The SQL runner takes one statement at a time.
- While you develop it keeps the last [mails](studio.md#sent-mail) and the last run of each scheduled task in `.lyn-cache/studio`. Leave `.lyn-cache` out of version control.
- [Demos](ui-components.md#components-from-a-repository) of online components need the system's sandbox: on Linux, install `bubblewrap`.

## Permissions

Methods of `Permissions` that change a role or a group throw an `ArgumentError` for an id that isn't there; before, `assignRoleToUser('7', 99)` stored it, and
the next role with that id counted. They also throw when the database can't be reached, as do `allowed` and the others that read.

What a user may is read once for each request, so a change of roles counts from the next request on, in every process.

## Redirects

`LynResponse.redirect` and the return address after signing in take a path that starts with white space or a control character as another site's, like browsers do.

A header with characters outside ASCII is sent percent-encoded: `Location: /caf%C3%A9`. Before, such an answer became an error 500.

## OAuth

A profile without an id is refused with an error that says so. Before, `person.id` was the text `null`, the same for everybody whose provider sent none.

## Form fields

- A `<textarea value={text}>` behind a condition or in a list no longer loses its text when the page starts. A value that starts with a line break keeps it.
- What a visitor typed or chose in an `<input>` (also a checkbox or a radio button) or a `<textarea>` before the page's JavaScript ran, or what the browser
  filled in after a reload, stays when the server wrote the field for the value that the state has. The state doesn't know it until an event reports it: the
  first handler that runs gets it from `e.target`, and a re-render of that markup before then shows the state again. A `<select>` shows the state from the start.

## In the browser

- Markup that changes in the browser never makes a `<script>` or a `<base>` of its own. Load scripts in the layout.
- `<object data={url}>` is checked like other addresses: `javascript:` becomes `about:blank`.
- A component whose script fails no longer stops the others on the page. The console names it.

## Database

- An SQLite file that is replaced while the app runs is opened again at the next statement. Before, the app went on writing to the old file, and what it wrote was
  lost. A transaction in which that happens fails. When the file is deleted, statements fail until there is one again: `lynd migrate` makes it, the running app
  doesn't.
- The app starts while the database of its sessions is away. Visitors are guests until it is back.
- A transaction inside another one works on SQL Server.
- `Migrator` throws a `MigrationException` that names the migration; its `error` is the one that was thrown before.

## Storage, tokens and calls

- `S3Disk` signs names with `(`, `)`, `!`, `'` or `*`, a `list` prefix with a space, and links to a server with a port (MinIO) as S3 does. Those requests
  were refused before.
- `FileTokenRevocations` takes a token as revoked when its note can't be read. Revoking throws when it can't be written down.
- A server function called with arguments by name answers 400 when an optional one is missing before one that is given. Before, the later value took the place of the earlier.
- Arguments by name also reach a function that runs in another [service](microservices.md).

## Requests and live events

- A request whose body ends before its `Content-Length`, or before its last chunk, is answered with 400. Before, it was a 500 with a line in the log.
- `<meta name="lyn-permissions">` is only in pages whose browser code asks for a permission (`isAllowed()`, or `permission` on something that changes). It was in
  every page, which looked for the tables of roles in the database. A script of your own that reads it needs such a component on the page.
- What was flashed waits for the next request that asks for the session. Before, any request in between used it up.
- A page that missed more events than are kept (2,000) still gets the last one of each of its channels.

## Jobs, schedules and mail

- A job whose payload can't be read fails like any other, and is listed with those that failed. Before, it held up every job behind it.
- `queue:work --watch` logs an error of the database and goes on. Before, it ended with exit code 1. It still does when the first look at the queue fails.
- The next run of a cron expression in the hour that is skipped or repeated when the clocks change is the next real moment that fits it.
- A cron expression that can't be read no longer throws where the task is registered. It fails that task when the schedule runs.
- `LynSchedule.command` fails when its program ends with another status than 0.
- `withoutOverlapping` counts between the processes of an app without `setLockDirectory`.
- `header('Bcc', …)` adds hidden recipients. Before, the header was sent for everybody to read, and nobody in it got the mail.

## Command line

- `lynd new` writes a layout, a sign-in and a database for the default preset, a `.gitignore`, and refuses unknown options.
- `lynd make:model` writes to `app/models/`, `lynd make:migration` to the migrations folder.
- `ui:add`, `ui:install` and `ui:crud` keep an existing file unless `--force` is given. Bundles have `"schema": "lyn-ui/v1"`; older ones can still be
  installed.
- Commands take the app's folder as their last argument (`make:crud` with `--dir`), and refuse a word too many. Before, `lynd migrate my-app` migrated the app in
  the current folder.
- `lynd build --exe` puts `lib/src/dev/ui/` and `lib/src/admin/admin-docs.json` in `dist/`, in place of `lib/src/admin/resources/`.
- **Make pages that `make:crud` or Studio wrote again**, or name the columns in their `list…()` functions yourself: the pages of 0.5.1 send every column
  of the table to the browser, a password's hash included, also those that the page doesn't show. Pages written now ask for their own columns only, and a page made from a
  table leaves out those that hold secrets or decide who may do what ([A page for a table](cli.md#a-page-for-a-table)).
  The old pages also change or delete the wrong row when ids are larger than 9007199254740991, because a browser rounds them; new ones don't.

## Names in Dart code

- `LynRequest.isLoopbackAddress`, `LynRequest.isLocalHostName`, `LynStudio.hostError`, `LynStudio.crossOriginError` and `ProfiledQuery` are gone. `LocalVisitor.isLocal(address, headers)` tells whether
  a request comes from this computer.
- `AdminPanel.studioUrl` is a function that returns the address.
- `LynIslandAdapter.handleGeneric` takes the visitor's `remoteAddr`. Pass it: without one nobody counts as this computer, so Studio, the console and the error page's
  details stay closed.
