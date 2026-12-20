# Limits

What version 0.3.1 doesn't do, or does differently than you may expect.

## Markup and state

- Components can't stand in markup that the browser renders again, and props don't follow the parent's state. The first is a compile error:
  [What can't follow state](components.md#what-cant-follow-state). Use [`context()`](context.md) for a value that changes.
- A part of Dart can't run in the browser. It is a compile error: [Dart in the Browser](browser-stdlib.md).
- Names and types in handlers aren't checked before they run:
  [Names and types](browser-stdlib.md#names-and-types-in-handlers).
- Breakpoints work in browser code only, not in server code: [Debug in VS Code](editors.md#debug-in-vs-code).

## Streams

Server-sent events work; there are no WebSockets. [Live updates](live.md#how-fast) ask the server from time to time unless you turn on
`Live.push()`.

## Several processes

Live events, caches and rate limits are one process's until you give them a shared place:
[One process, or several](building-and-deploying.md#one-process-or-several).

## Requests

| | Limit |
| --- | --- |
| Server function call | 1 MB, 64 levels of JSON, 100 calls in a batch |
| Other request bodies | 50 MB, read into memory |
| Multipart form | 1000 parts, one file per field name |
| Live channels | 32 per request; the last 2000 events are kept; 500 open connections with `Live.push()` |
| Rate limit counters in memory | 10,000 |
| Requests in the profiler | 200 |

- No HTTP compression, no range requests for static files, no HTTP/2. A web server in front can add compression and HTTP/2.

## Database

- SQLite only, unless you write a driver. Calls block the process while they run.
- One writer at a time: [Transactions](database.md#transactions).
- No foreign key helpers in `Schema`.

## Jobs, mail, storage

- SMTP servers must offer `AUTH PLAIN`: [Mail](mail.md#where-mail-goes).
- Links to files on a local disk need [an endpoint of yours](uploads-and-storage.md#download-links).

## Tools

- The VS Code extension has no language server client: [Editors](editors.md#vs-code).

## Packages

`lynd serve` and `lynd build --exe` know only the Dart SDK and `package:lyn_dart`. A `.lynd` file or bootstrap file that imports another package stops with
`Couldn't resolve the package 'http' in 'package:http/http.dart'`. [`Outbound.send`](cache.md) covers simple HTTP requests.

## Platforms

The tests run on Linux and macOS, with Dart 3.5 and the latest. On Windows, `bin/lynd`, a shell script, doesn't run by itself: use `dart run bin/lynd.dart`. Windows isn't tested.
