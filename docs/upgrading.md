# Upgrading

What changes for an existing app in the release after 0.5.0. Older projects keep working; the points below are the ones to look at.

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

## Command line

- `lynd new` writes a layout, a sign-in and a database for the default preset, a `.gitignore`, and refuses unknown options.
- `lynd make:model` writes to `app/models/`, `lynd make:migration` to the migrations folder.
- `ui:add`, `ui:install` and `ui:crud` keep an existing file unless `--force` is given. Bundles have `"schema": "lyn-ui/v1"`; older ones can still be
  installed.
- `lynd build --exe` puts `lib/src/dev/ui/` and `lib/src/admin/admin-docs.json` in `dist/`, in place of `lib/src/admin/resources/`.
