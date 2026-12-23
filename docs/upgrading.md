# Upgrading

What changes for an existing app in the release after 0.5.1. Older projects keep working; the points below are the ones to look at.

## The project

The layout and `lyn.json` are now those of every Lyn port: [Project structure](project-structure.md#older-projects) has the new names and
the steps. Nothing has to change.

## Admin Console

The [console](admin.md) has a new page and a new API, the same in every port.

| Before | Now |
| --- | --- |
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

## Redirects

`LynResponse.redirect` and the return address after signing in take a path that starts with white space or a control character as another site's, like browsers do.

## Form fields

- A `<textarea value={text}>` behind a condition or in a list no longer loses its text when the page starts. A value that starts with a line break keeps it.
- What a visitor typed or chose in an `<input>` (also a checkbox or a radio button) or a `<textarea>` before the page's JavaScript ran, or what the browser
  filled in after a reload, stays when the server wrote the field for the value that the state has. The state doesn't know it until an event reports it: the
  first handler that runs gets it from `e.target`, and a re-render of that markup before then shows the state again. A `<select>` shows the state from the start.

## Schedules and mail

- A cron expression that can't be read no longer throws where the task is registered. It fails that task when the schedule runs.
- `LynSchedule.command` fails when its program ends with another status than 0.
- `withoutOverlapping` counts between the processes of an app without `setLockDirectory`.
- `header('Bcc', …)` adds hidden recipients. Before, the header was sent for everybody to read, and nobody in it got the mail.

## Command line

- `lynd new` writes a layout, a sign-in and a database for the default preset, a `.gitignore`, and refuses unknown options.
- `lynd make:model` writes to `app/models/`, `lynd make:migration` to the migrations folder.
- `ui:add`, `ui:install` and `ui:crud` keep an existing file unless `--force` is given. Bundles have `"schema": "lyn-ui/v1"`; older ones can still be
  installed.
- `lynd build --exe` puts `lib/src/dev/ui/` and `lib/src/admin/admin-docs.json` in `dist/`, in place of `lib/src/admin/resources/`.
