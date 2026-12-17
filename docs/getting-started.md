# Getting Started with Lyn Dart (`.lynd`)

## Requirements
- **Dart SDK `>=3.5.0 <4.0.0`** (zero external Dart packages required)
- **System SQLite3** (`libsqlite3.dylib` on macOS, `libsqlite3.so.0` on Linux, `sqlite3.dll` on Windows) — loaded directly via `dart:ffi`
- **Node.js 18+** (optional — only needed if rebuilding `runtime/dist/*` or running `BrowserSession` JS hydration tests)

## Create & Run Your First App

```bash
lynd new hello-app
cd hello-app
lynd serve --port 8080
```

Open:
- `http://127.0.0.1:8080/` — Your reactive `.lynd` application
- `http://127.0.0.1:8080/_lyn/studio` — Lyn Studio dev dashboard (loopback-only)
- `http://127.0.0.1:8080/_lyn/admin` — Application Admin Console & RBAC manager
- `http://127.0.0.1:8080/_lyn/health` — Versionless JSON health check

## Production Build

```bash
lynd check
lynd build --out build/
dart compile exe build/server.dart -o build/server
APP_ENV=production APP_KEY=$(openssl rand -hex 32) ./build/server
```
