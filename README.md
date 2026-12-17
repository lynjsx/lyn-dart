# Lyn Dart (`.lynd`)

**Write your entire web app in Dart.** Zero JavaScript frameworks, zero npm build step for app developers, zero external Dart runtime dependencies.

`lyn-dart` brings the full architecture, security hardening baseline (`H-01`..`H-35`), reactivity model, RPC layer, Realtime `live()` engine, Granular RBAC Permission Objects, Application Admin Console (`/_lyn/admin`), Lyn Studio (`/_lyn/studio`), Microservices Mesh (`--split`), and zero-dependency full-stack batteries of `phpeir` (Lyn) to **Dart 3.5+** with the **`.lynd`** file extension.

## Key Features

- **`.lynd` Single-File Full-Stack Components**: Write Dart functions returning HTML/JSX directly. Static components ship **0 bytes of JavaScript**.
- **Fine-Grained Reactivity**: `state()`, `context()` (with `serverOnly`/`allow`/`guard`/`strict` policies), `live()` (1-arg auto-tracked DB reads or 2-arg channel subscriptions), `call()` (handle or Dart 3 record destructuring with upload progress), derived locals, and automatic minimal state projection (`sendOnly`).
- **Automatic RPC (`/_lyn/rpc`)**: Call server Dart functions directly from browser event handlers with strict JSON/CSRF checks, 1 MB body cap, JSON depth cap (64), 100-call batching, strict parameter coercion, `@Auth`, `@RateLimit`, `@Permission`, and `@Middleware`.
- **Zero External Dart Dependencies**: Pure Dart SDK (`dart:io`, `dart:ffi`, `dart:isolate`, `dart:typed_data`) including:
  - **Real SQLite3 via `dart:ffi`** (`Db`, `Query`, `Schema`, `Migrator`, ActiveRecord `Model` with fail-closed `guarded = ['*']` & batched `withRelations`)
  - **Pure-Dart Cryptography**: SHA-1/256/512, HMAC-SHA256, PBKDF2-HMAC-SHA256 (600,000 iterations), CSPRNG, constant-time compare, and **RFC 8032 Ed25519**
  - **Auth & OAuth 2.0 PKCE**: Session auth with rotation/invalidation, stateless `typ`/`aud`-bound tokens with persistent `FileTokenRevocations`, PKCE S256 for GitHub/Google/Discord/Microsoft with verified-only emails
  - **Granular RBAC & Permission Objects**: 7-table SQL engine + in-memory fallback, wildcards (`*`, `prefix.*`), OR syntax (`a|b`), `<button permission="tasks.delete">` SSR/JS gating without leaking DOM attributes, Effective Access Inspector
  - **Application Admin Console (`/_lyn/admin`)**: Fail-closed in production, auto-discovers `@Admin` functions/endpoints & `AdminRegistry` into 9 typed renderers (`table`, `stats`, `chart`, `log`, `detail`, `form`, `import`, `action`, `custom`), CSV import/export, and full RBAC manager
  - **Lyn Studio (`/_lyn/studio`)**: Loopback-only dev dashboard (Routes, DB Explorer, Migrations, Queue, Profiler, Impersonation, Mesh, UI Kit, Diagnostics) with DNS-rebinding & cross-site protection
  - **Full-Stack Batteries**: `Cache` (Memory/File/TCP RESP2 Redis), `Storage` (`LocalDisk` with symlink containment + signed URLs, pure-Dart AWS SigV4 `S3Disk`), `Mailer` (mandatory-STARTTLS SMTP with CR/LF dot-stuffing, Resend/Postmark/Mailgun HTTP API, 0600 `LogMailTransport`, `Mailer.fake()`), `Live` (deny-by-default channels, ETag 304, SSE `?stream=1`, Redis/Mercure), `LynQueue` (priority, delay, `uniqueKey`, backoff, dead-letter, live progress), `LynSchedule` (5-field cron + overlap lock), `Mesh` & `ServiceAuth` (HMAC/Ed25519 + default-ON replay cache + fresh token per retry), `UiKit`, LSP 3.17 (`lynd lsp`), `AppTester` & `BrowserSession`
- **Security Hardening Baseline (`H-01`..`H-35`)**: Default `SecurityHeaders` (including COOP), versionless `/_lyn/health`, open-redirect & CRLF guards, dotfile hiding (except `.well-known`), prototype-pollution-safe runtime helpers, compile-time rejection of `onclick={...}` and `srcdoc={...}`, magic-byte upload MIME sniffing, and `Outbound` redirect blocking.

## Quick Start

```bash
# Scaffold a new .lynd app
./bin/lynd new my-app
cd my-app

# Run live hot-reloading dev server + Studio + Admin
../bin/lynd serve
```

## CLI Commands (`lynd`)

```bash
lynd new <name> [--minimal|--api|--saas]   # Scaffold a .lynd project
lynd serve [--port 8080] [--split]         # Live Isolate hot-reload server (or microservice mesh)
lynd check [dir]                           # Compile & validate all .lynd files
lynd list [dir]                            # Print discovered pages, endpoints & RPCs
lynd build [dir] [--out build/]            # Emit standalone AOT-compilable Dart bundle
lynd migrate[:status|:rollback]            # Run or inspect database migrations
lynd queue:work|failed|retry               # Process or manage durable background jobs
lynd schedule:list|run                     # Inspect or execute due cron tasks
lynd ui:list|add|crud|export|install       # Built-in UI Kit scaffolding & bundles
lynd service:keygen [service]              # Generate Ed25519 service mesh keypair
lynd split:plan [dir]                      # Inspect @Service microservice topology
lynd lsp                                   # Start LSP 3.17 language server on stdio
```

## Showcase Examples (1:1 `phpeir` Parity)

- [`examples/site`](examples/site) — **Tea shop** (persistent SPA `Layout` with Light/Dark theme & shared `context('cart')`, 0-byte-JS `/about` page, query-string sort/filter on `/products`, `/products/tea` redirect, dynamic `/products/{sku}`, custom `NotFound`, `@Admin`)
- [`examples/kanban`](examples/kanban) — **SprintFlow** (full SQLite Agile Kanban workspace: 3 projects, 6 demo personas, 5 sprints, 26 tasks, drag-and-drop reordering, WIP limits, checklists, comments, file attachments, Mailer digest, Cron schedule, Queue auto-balance & CSV export, Granular RBAC `<button permission="...">`, `/_lyn/admin` console views)
- [`examples/roster`](examples/roster) — **ShiftGrid** (full hospital shift scheduler: 5 departments, 12 staff, 46 shifts incl. open shifts, live conflict/clopening/overtime detection, 1-click open-shift claiming, Swap & Time-Off approvals, Queue Auto-Fill & Payroll CSV export, built-in US/PH/GB + Nager.Date holiday badges, Coverage heatmap)
- [`examples/coop`](examples/coop) — **BayaniCoop** (full multi-purpose cooperative portal across 15 pages: Auth/Signup/Pending + 6 demo personas, Dashboard, Balance View + CSV export + Cooperative Balance Sheet, Savings & CBU + Dividends, Configurable Loans & Co-Makers + Live Amortization Calculator, Appliance Loans, Coop Mart Online Store, Live Raffle Draws, 5-section Approvals Queue, Employees & Config, Board of Directors Quorum Voting, Revolving Petty Cash, and `/api/v1/*` JSON API)

## Testing

```bash
dart analyze lib/ bin/ test/
dart run test/run_all.dart
```

## Documentation

- [Documentation Index](docs/README.md)
- [Getting Started](docs/getting-started.md)
- [Components & Reactivity](docs/components.md)
- [Security Architecture (H-01..H-35)](docs/security.md)
- [Application Admin Console & Granular RBAC](docs/admin.md)
- [Microservices Mesh & ServiceAuth](docs/microservices.md)
- [Security Policy](SECURITY.md)
- [LLM Reference](llms.txt)
