# Limits

What version 0.8.1 doesn't do, or does differently than you may expect. Known errors are marked **bug**.

## Markup and state

| | |
| --- | --- |
| Text after a changing value in the same element disappears (**bug**) | [Text after a value](components.md#text-after-a-value) |
| Components in markup that the browser renders become empty elements (**bug**) | [Components](components.md#what-doesnt-work-in-081) |
| Handlers in the children of a component are dropped (**bug**) | [Components](components.md#what-doesnt-work-in-081) |
| A variable used only by a derived value isn't sent (**bug**) | [Components](components.md#what-doesnt-work-in-081) |
| Props don't follow the parent's state | Use [`context()`](context.md) |
| `if` in a component's body | [Conditions](components.md#conditions-if) |
| A `Page.title` in a layout replaces the page's | [Layouts](pages.md#layouts) |

## Dart in the browser

- Only a part of Dart is translated, and the rest isn't reported (**bug**): [Dart in the Browser](browser-stdlib.md).
- Named arguments in a call to a server function, and calls to server functions from a function inside the component, break the page's
  script (**bug**).
- The helper `fmt` is missing in the browser (**bug**).
- Generated JavaScript has no source maps.

## Navigation and reloading

- With `"navigation": "spa"`, an interactive page reached through a link has no state (**bug**): [Navigation](pages.md#navigation).
- The open page doesn't update when a file changes (**bug**), and a reload of the app signs everyone out:
  [Hot Reloading](hot-reloading.md).
- `lynd serve` watches `.lynd` files only, and handles one request at a time.
- `lynd serve <folder>` ignores the folder. When the app can't start, the command hangs (**bug**): [Command Line](cli.md#serving).

## Streams

Server-sent events don't work (**bug**): `lynd serve` sends an empty body, and a built app holds the data back until 8 KB have gathered or
the stream ends. There are no WebSockets. [Live updates](live.md) ask the server from time to time instead.

## What isn't safe yet

Follow [the list in Security](security.md#check-these-first) until these are fixed:

- Some guards aren't checked everywhere (**bug**): [the table](auth-and-middleware.md#protecting-functions-endpoints-and-pages).
- `@Admin` functions need `@Auth` as well (**bug**): [Admin Console](admin.md#guard-every-admin-function).
- `lynd serve --service` (**bug**): [Microservices](microservices.md).
- `where` with two arguments (**bug**): [Queries](database.md#queries).
- More of a row than the markup reads may reach the page: [Components](components.md#static-and-interactive).

Sessions are in memory only.

## Requests

| | Limit |
| --- | --- |
| Server function call | 1 MB, 64 levels of JSON, 100 calls in a batch |
| Other request bodies | 50 MB, read into memory |
| Multipart form | 1000 parts, one file per field name |
| Live channels | 32 per request; the last 2000 events are kept |
| Rate limit counters in memory | 10,000 |
| Requests in the profiler | 200 |

- Parameters of endpoints aren't converted: `int` from a URL is a 500 (**bug**). Named parameters don't compile:
  [Endpoints](endpoints.md#parameters).
- A path or query value that isn't a number becomes 0 in a page: [Parameters](pages.md#parameters).
- Exceptions aren't logged: add a [middleware](auth-and-middleware.md#middleware).
- No HTTP compression, no range requests for static files, no HTTP/2. A web server in front can add compression and HTTP/2.

## Database

- SQLite only, unless you write a driver. Calls block the process while they run.
- Transactions can't contain an `await`: [Transactions](database.md#transactions).
- No nested conditions, no `ALTER TABLE` builder, no nested eager loading.

## Jobs, mail, storage

- Jobs are lost at a restart, and one that was waiting blocks its `uniqueKey` (**bug**): [Jobs](queue-and-schedule.md#background-jobs).
- Nothing tells the page when a job fails (**bug**).
- Mail has no attachments; more in [Mail](mail.md#where-mail-goes).
- `Mailer.queue` drops `cc`, `bcc` and `replyTo` (**bug**).
- Links to files on a local disk need [an endpoint of yours](uploads-and-storage.md#download-links).

## Tools

- The admin console's pages don't work (**bug**), and most screens of Studio don't (**bug**). Their APIs do:
  [Admin Console](admin.md#the-api), [Studio](studio.md#the-api).
- `lynd make:model` writes code that doesn't compile (**bug**). `DataTable` and `VirtualList` need changes (**bug**):
  [UI Components](ui-components.md).
- `AppTester.actingAs` and `BrowserSession` don't work (**bug**): [Testing](testing.md).
- The VS Code extension has no language server client: [Editors](editors.md#vs-code).

## Packages

`lynd serve` knows only the Dart SDK and `package:lyn_dart`. A `.lynd` file or bootstrap file that imports another package stops with
`Couldn't resolve the package 'http' in 'package:http/http.dart'`. [`Outbound.send`](cache.md) covers simple HTTP requests.

## Platforms

The tests run on Linux. On Windows, `bin/lynd`, a shell script, doesn't run by itself: use `dart run bin/lynd.dart`. Windows isn't tested.
