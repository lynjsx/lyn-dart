# Building and Deploying

For production, make one program of the app: `lynd build` turns the `.lynd` files into Dart, and `dart compile exe` turns that into a
binary. It starts at once and needs no Dart SDK.

## The entry file

`lynd build` writes the app as Dart code to `.lyn-cache/gen/b1/`. Its `lyn_bundle.dart` has a function `buildLynApp`. Call it from a small
file of your own:

```dart
// bin/server.dart
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import '../.lyn-cache/gen/b1/lyn_bundle.dart';

Future<void> main() async {
  final app = buildLynApp(LynConfig.load(Directory.current.path));
  final host = Env.get('HOST', '127.0.0.1')!;
  final port = int.parse(Env.get('PORT', '8080')!);
  await app.listen(host: host, port: port);
  print('Listening on http://$host:$port');
}
```

`LynConfig.load` reads `lyn.json` and `.env` of the folder you give it, here the one the program is started in.

## Building

```bash
lynd build
dart compile exe --packages=.lyn-cache/.dart_tool/package_config.json bin/server.dart -o server
```

For an app with a `pubspec.yaml` that names `lyn_dart` ([Getting Started](getting-started.md#checking-the-code)), leave `--packages` out. To
build for a Linux server on another system, add `--target-os=linux --target-arch=x64` (or `arm64`), which needs a newer Dart than 3.5.

`lynd build` has no option for another output folder, and doesn't make the binary itself. `dart compile exe` reports mistakes in Dart code
that `lynd build` didn't notice.

## What to copy to the server

The binary holds your code. A few files stay outside it and are looked for next to it:

| File | For |
| --- | --- |
| `lyn.json` | The configuration |
| `public/` | Static files |
| `runtime/dist/`, from the lyn-dart repository | The browser scripts. Without it, pages come up but nothing on them reacts: `/_lyn/assets/lyn.js` is a 404 |
| `lib/src/admin/resources/`, from the lyn-dart repository | The pages of the admin console, if you use it |

A script that gathers them:

```bash
#!/bin/sh
set -e
LYN=../lyn-dart                # your clone of lyn-dart
rm -rf dist
mkdir -p dist/runtime dist/lib/src/admin
lynd build
dart compile exe --packages=.lyn-cache/.dart_tool/package_config.json bin/server.dart -o dist/server
cp lyn.json dist/
if [ -d public ]; then cp -r public dist/; fi
cp -r "$LYN/runtime/dist" dist/runtime/dist
cp -r "$LYN/lib/src/admin/resources" dist/lib/src/admin/resources
```

On the server, SQLite must be installed if you use the database (`libsqlite3-0` on Debian and Ubuntu).

## Running

```bash
cd /srv/shop
APP_ENV=production APP_KEY=… PORT=8080 ./server
# Listening on http://127.0.0.1:8080
```

Start it from its own folder. As a systemd service:

```ini
[Service]
WorkingDirectory=/srv/shop
ExecStart=/srv/shop/server
Environment=APP_ENV=production PORT=8080
EnvironmentFile=/etc/shop.env
Restart=always
User=shop

[Install]
WantedBy=multi-user.target
```

`/etc/shop.env` holds `APP_KEY=…` (from `openssl rand -hex 32`) and other secrets, readable by root only. The app must be able to write to
its database and storage folders.

Put a web server in front for HTTPS, and tell the app to believe its headers with `LYN_TRUSTED_PROXIES=127.0.0.1`
([Security](security.md#behind-a-proxy)). With Caddy:

```text
shop.example.com {
    reverse_proxy 127.0.0.1:8080
}
```

`GET /_lyn/health` answers `{"ok":true,"status":"ok"}` for monitoring.

## Commands in the binary

The server has no `lynd`, so let the binary run the [commands that need the app](cli.md), such as `migrate` and `queue:work`:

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
./server migrate
./server queue:work --watch
```

## What production mode changes

`APP_ENV=production` (or `LYN_ENV`, which wins when both are set; `prod` works too):

| | Development | Production |
| --- | --- | --- |
| Studio, `/_lyn/hmr` | on, for this computer | don't exist |
| Errors | Message and stack trace | `500 Internal Server Error` |
| Session cookie | `Secure` over HTTPS only | always `Secure`, so signing in over plain HTTP doesn't work. `SESSION_SECURE_COOKIE=false` turns that off |
| `APP_KEY` | any length | at least 32 bytes |
| Admin console | open on this computer | needs a password or rule, or the app doesn't start: `Admin Console cannot be enabled in production without guard, ability, authenticate, or LYN_ADMIN_PASSWORD*` |
| Static files | `Cache-Control: no-cache` | cached for an hour |

A changed stylesheet is thus seen after an hour at most, unless its URL changes too (`/app.css?v=2`).

## Errors

An exception that your code doesn't catch is written to the terminal (stderr), while developing and in production, for requests, server
functions, jobs, scheduled tasks and timers:

```text
[lyn] 2026-12-18T09:30:05Z GET /orders/{id}: Bad state: No element
    at ui/pages/orders.lynd:8
    at /srv/shop/lib/orders.dart:21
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

## One process

Sessions, the cache, live events, waiting jobs and rate limits are in the memory of the process.

- A restart signs everyone out, unless sessions are [kept in files](auth-and-middleware.md#sessions), and drops jobs that wait in memory ([with a database](queue-and-schedule.md) they stay).
- Run one process. It uses one processor core. With several, visitors must always reach the same one, and live updates reach only the
  pages of the process where the change was made.

`APP_ENV=production lynd serve` also works, for a small site or a trial. It needs the Dart SDK and the repository on the server, and compiles at
the start.
