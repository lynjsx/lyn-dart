# Lyn Dart (`.lynd`) Documentation

Welcome to the `lyn-dart` documentation. Every subsystem mirrors `phpeir` (Lyn) natively in Dart 3.5+ with zero external runtime packages.

- [Getting Started](getting-started.md) — Install, scaffold (`lynd new`), run dev server (`lynd serve`), and AOT build (`lynd build`)
- [Components, JSX & Reactivity](components.md) — `state()`, `context()`, `live()`, `call()`, minimal state projection, 0-byte static pages
- [Security Architecture (H-01..H-35)](security.md) — Complete hardening baseline, CSRF, CSP/headers, Auth, OAuth PKCE, SQLite/ORM safety, Upload sniffing
- [Application Admin Console & Granular RBAC](admin.md) — `/_lyn/admin`, `@Admin` auto-discovery, 9 typed renderers, CSV import/export, Permission Objects, Roles, Groups & Effective Access Inspector
- [Microservices Mesh & ServiceAuth](microservices.md) — `@Service`, `--split`, Ed25519 / HMAC signing, replay protection, round-robin failover
