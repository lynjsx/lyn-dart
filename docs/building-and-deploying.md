# Building and Deploying

```bash
lynd build --exe
# Built 12 .lynd file(s) -> /app/dist/server
```

`dist/` is all that a server needs. It starts at once and needs no Dart SDK:

| In `dist/` | |
| --- | --- |
| `server` | The program, with your code in it |
| `lyn.json`, `public/` | The configuration and static files |
| `runtime/dist/` | The browser scripts |
| `lib/src/dev/ui/`, `lib/src/admin/admin-docs.json` | The pages of the [admin console](admin.md) |

| Option | |
| --- | --- |
| `--out /tmp/shop` | Another folder. One with files that aren't of an earlier build is refused |
| `--target-os linux --target-arch x64` | For a Linux server, made on another system. Or `arm64`. Needs a newer Dart than 3.5 |

A new build replaces these files and keeps the others, such as the server's `.env` and database. Your own `.env` isn't copied.

On the server, SQLite must be installed if you use the database (`libsqlite3-0` on Debian and Ubuntu).

## Running

```bash
scp -r dist server:/srv/shop
```

```text
# /srv/shop/.env, readable by the app's user only
APP_KEY=…            (from openssl rand -hex 32)
PORT=8080            (without it: the "port" of lyn.json)
```

```bash
/srv/shop/server
# Listening on http://127.0.0.1:8080
```

The program works in its own folder, wherever it is started, and in production mode unless `APP_ENV` says otherwise. `HOST` is `127.0.0.1` without
a setting. Without `APP_KEY` it warns when it starts, since tokens, signed links and OAuth fail then. As a systemd service:

```ini
[Service]
ExecStart=/srv/shop/server
Restart=always
User=shop

[Install]
WantedBy=multi-user.target
```

The app must be able to write to its database and storage folders.

Put a web server in front for HTTPS, and tell the app to believe its headers with `LYN_TRUSTED_PROXIES=127.0.0.1`
([Security](security.md#behind-a-proxy)). With Caddy:

```text
shop.example.com {
    reverse_proxy 127.0.0.1:8080
}
```

`GET /_lyn/health` answers `{"ok":true,"status":"ok"}` for monitoring.

## The first account

No account is made in advance: `admin@example.com` of a new app is there only while developing. Make the tables with `./server migrate`, start the program and sign up at
`/register`. To make that account an admin, on the server and in the folder of the program (`sudo apt install sqlite3` if the command is missing):

```bash
sqlite3 database/app.sqlite "UPDATE users SET role = 'admin' WHERE email = 'you@example.com'"
```

The [admin console](admin.md#signing-in) can also have a password of its own, `LYN_ADMIN_PASSWORD_HASH`, that needs no account.

## Commands in the binary

The server has no `lynd`. The program runs the [commands that need the app](cli.md) itself:

```bash
./server migrate              # before the first start, and after an update with new migrations
./server queue:work --watch
./server schedule:work
```

## A main of your own

`lynd build` without `--exe` writes the app as Dart code to `.lyn-cache/gen/b1/`. Start it from a program of yours:

```dart
// bin/shop.dart
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import '../.lyn-cache/gen/b1/lyn_bundle.dart';

Future<void> main(List<String> args) async {
  final app = buildLynApp(LynConfig.load(Directory.current.path));
  if (args.isNotEmpty) exit(await runAppTask(app, args, out: print, err: stderr.writeln));
  await app.listen(port: int.parse(Env.get('PORT', '8080')!));
}
```

```bash
lynd build
dart compile exe --packages=.lyn-cache/.dart_tool/package_config.json bin/shop.dart -o shop
```

It looks for `lyn.json`, `public/` and `runtime/dist/` in the folder it is started in.

## What production mode changes

`APP_ENV=production` (or `LYN_ENV`, which wins when both are set; `prod` works too):

| | Development | Production |
| --- | --- | --- |
| Studio, `/_lyn/hmr` | on, for this computer | don't exist |
| Errors | Message and stack trace, for a browser on your own computer | `500 Internal Server Error` |
| Session cookie | `Secure` over HTTPS only | always `Secure`, so signing in over plain HTTP doesn't work. `SESSION_SECURE_COOKIE=false` turns that off |
| `APP_KEY` | any length | at least 32 bytes |
| Admin console | open on this computer, or to an administrator of the `users` table | needs a password or rule, or the app doesn't start: `Admin Console cannot be enabled in production without guard, ability, authenticate, or LYN_ADMIN_PASSWORD*` |
| Static files | `Cache-Control: no-cache` | cached for an hour |

A changed stylesheet is thus seen after an hour at most, unless its URL changes too (`/app.css?v=2`).

## Errors

An exception that your code doesn't catch is written to the terminal (stderr), while developing and in production, for requests, server
functions, jobs, scheduled tasks and timers:

```text
[lyn] 2026-12-18T09:30:05Z GET /orders/{id}: Bad state: No element
    at ui/pages/orders.lynd:8
    at /srv/shop/app/orders.dart:21
```

The line names the route and not the URL. Queries, bodies, cookies, arguments and the payload of a job are left out. In the message, the
values of secret environment variables and what looks like a password or token are covered. Don't put secrets in messages all the same.
`RpcError` and failed validation are answers, not errors, and aren't logged.

To send errors elsewhere, set a handler in the bootstrap file. It gets the message as it is:

```dart
ErrorLog.handler = (where, error, stack) {
  File('errors.log').writeAsStringSync('$where ${ErrorLog.clean('$error')}\n$stack\n', mode: FileMode.append);
};
```

## One process, or several

One process uses one processor core. What several need to work as one:

| | In one process | For several |
| --- | --- | --- |
| [Sessions](auth-and-middleware.md#sessions) | The database, when there is one | The same database, or `Session.use(RedisSessions(redis))` |
| [Live events](live.md#several-processes) | Memory | `Live.useRedis(…)` |
| [Cache](cache.md) | Memory | `LynCache.use(RedisCacheStore(redis))` |
| [Jobs](queue-and-schedule.md) | The database, when there is one | The same database |
| [Schedules](queue-and-schedule.md#schedules) | `LynSchedule.start()` | `./server schedule:work`, once |
| Rate limits | Memory | `RateLimiter.useDirectory('/srv/shop/limits')` on one machine |

Without a database, a restart signs everyone out and drops waiting jobs.

`APP_ENV=production lynd serve` also works, for a small site or a trial. It needs the Dart SDK and the repository on the server, and compiles at
the start.
