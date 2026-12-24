# Lyn Studio

Studio is a set of development tools at `/_lyn/studio`: routes, components, database, jobs, recorded requests. `lynd serve` turns it on outside
production. The page is the same in every Lyn port.

## The page

| Tab | Shows |
| --- | --- |
| Overview | Counts of components, pages, endpoints, functions and tables, recent errors, the [cache](cache.md) (keys, sizes and the time left, not the values; **Forget** and **Flush**), and the app's environment variables. A secret's value shows only its ends (`sk_l••••••••3f9a`; under 8 characters it is hidden whole). **Unmask** shows the full value and **Copy** copies it; both fetch it then from `env/reveal`, which only Studio's own page can call and which only gives values loaded from `.env` files, not the process environment |
| Routes & RPC | Pages, endpoints and server functions with their guards. A playground calls one with the session of your browser, guards included. [Microservices](microservices.md) have a list of their own |
| Components | The [component graph](#the-component-graph): props, what renders what, pages and layouts, and who reads or writes each context |
| Auth & Middleware | Accounts of the `users` table to [act as](#acting-as-a-user), the middleware in its order, and which route has which guard |
| Database | Tables and their rows, an [SQL runner](#running-sql), [migrations](database.md#migrations) to run and roll back, and the queue: waiting, delayed and failed jobs, with progress and errors. Work the ready ones, retry or forget the failed ones. With [several connections](#several-connections) you choose one |
| Activity | What the app does when nobody looks: [live events](#live-events), [schedules](#schedules) and [sent mail](#sent-mail) |
| UI & Generator | [Components](ui-components.md) to add to the app, those of [a repository on GitHub](ui-components.md#components-from-a-repository), a page made from a table, and components as JSON, to bring to another app |
| Profiler | The last 200 requests: status, time, user, parameters, headers, SQL statements with their values, and the exception behind an error. Passwords and tokens are masked, in SQL too |
| Diagnostics | Compiles the app as `lynd check` does |

Adding a component or a page writes files into your app. The profiler and the counts start afresh when a change of the code restarts the app.

Studio opens without the database too. When it can't be reached, each page that needs it says why, and the next click tries again. Passwords, addresses
with a password in them and the values of secret variables are never part of a message.

## Live events

The channels that the app allows, each with the number of pages that follow it now, and the last 50 [events](live.md) with their payload. **Send** publishes one,
as `Live.publish` does: every page that follows the channel gets it. It says so when the app allows no such channel. Without Redis these are the
events of this process.

## Schedules

Every task of [`LynSchedule`](queue-and-schedule.md#schedules), when it runs next, and how its last run ended: from `lynd schedule:work`, `lynd schedule:run`,
the app's own `LynSchedule.start()` or this page. A task whose expression can't be read is listed with what is wrong. **Run now** runs one, due or not:

- in a process of its own, `lynd schedule:run` for that task, as from the scheduler: nobody is signed in and there is no request. A task that ends its process
  doesn't take the server along. What it prints is in the terminal of `lynd serve`;
- with the lock that keeps a task `withoutOverlapping: true` from running twice;
- the page waits 30 seconds for it. A task that takes longer goes on, and the page shows it as running until it ends.

It needs the tasks to be registered from the file that `"bootstrap"` in `lyn.json` names, also in an app that a program of your own serves: the task runs in `lynd` then,
not in your program.

## Sent mail

The last 50 mails that `Mailer` sent or failed to send in the last 24 hours, with every recipient, the headers, the text, and the HTML as it looks. Links are
listed next to it to be copied (a sign-in link, a password reset): they don't work inside the picture of the mail, pictures from the web aren't loaded, and no
script of a mail runs. A [queued](mail.md#sending-later) mail is there once it was sent, by `lynd queue:work` too.

They are kept in `.lyn-cache/studio`, 8 MB at most (256 KiB of each body; of an attachment its name, type and size), in files that only your own user can
read. Nothing is kept in production, by `Mailer.fake()`, or when Studio wasn't open in the last 24 hours. **Clear** deletes them. A worker in
another container keeps them for Studio only if both have the same host name and share that folder.

## Several connections

An app with more than one [connection](database.md) gets a list to choose from: tables, rows, SQL and migrations are then those of the chosen one, and every
result names it. Rows of another connection than the default aren't counted, for it may hold billions. Migrations on it ask once more; while they
run, it stands in for the default connection, in that request only. The jobs under **Queue** are always the default connection's.

## Running SQL

The runner takes one statement at a time, and only one that reads: `SELECT`, `WITH`, `VALUES`, `EXPLAIN`, `SHOW`, `DESCRIBE` or a reading `PRAGMA`. SQLite runs it on
a connection that can't write. Tick **Allow write queries** for anything else; over the API that is `"allowWrite": true`, and nothing but `true`.
The first 200 rows are shown, as a table (`NULL` marked, binary values as text with their size) or as the raw JSON.

## The API

```bash
S=http://127.0.0.1:8080/_lyn/studio/api
curl $S/routes
```

| `GET` | Gives |
| --- | --- |
| `overview` | Versions, counts, and the environment variables: `env` is a list of `{"key", "value", "masked", "file"}`, a secret's value with its middle hidden |
| `routes` | Pages, endpoints and server functions, with parameters and guards |
| `middlewares` | The app's middleware, and the guards of each page, endpoint and function |
| `graph` | The [component graph](#the-component-graph) |
| `services` | [Microservices](microservices.md) and their addresses |
| `db/tables` | Tables with their columns and the number of rows |
| `db/rows?table=notes&page=1&perPage=25` | Columns, rows and the total |
| `db/connections` | The connections, and which is the default. `connection=reports` chooses one in `db/tables`, `db/rows` and `migrations`; in `db/query`, `migrations/run` and `migrations/rollback` it is a field of the body |
| `live`, `mail`, `mail/message?id=…` | [Events](#live-events) and [mails](#sent-mail). They need the header below. `mail` isn't there in production |
| `schedules` | [Tasks](#schedules), their next and last run |
| `queue` | Numbers, waiting jobs, failed jobs, and progress. The queue in memory, without a database, isn't shown |
| `cache` | Keys, sizes and expiry |
| `migrations` | Migrations, and which are applied |
| `profiler` | The recorded requests |
| `impersonation` | Who is signed in, and the accounts |
| `diagnostics` | Problems in the `.lynd` files and in `lyn.json` |
| `ui/catalog` | The [UI components](ui-components.md) |
| `ui/remote`, `ui/remote/preview`, `ui/remote/demo` | [Components of a repository](ui-components.md#components-from-a-repository). The first two need the header below |

Calls that change something, and `env/reveal`, are `POST` (a `GET` gets 405), with JSON and the header `X-Lyn-Studio: 1`, and not from another site:

```bash
curl -H 'X-Lyn-Studio: 1' -H 'Content-Type: application/json' \
  -d '{"sql":"SELECT COUNT(*) AS n FROM notes"}' $S/db/query
```

| `POST` | Body |
| --- | --- |
| `db/query` | `{"sql": "…"}`. For a statement that writes, add `"allowWrite": true` |
| `env/reveal` | `{"key": "STRIPE_SECRET"}`: `{"key", "value"}`, the full value. Only variables loaded from `.env` files; another name gets 404 |
| `queue/work` | `{"maxJobs": 25}`, and `"queue"` for one queue |
| `queue/retry`, `queue/forget` | `{"id": "job_…"}`, or `{"all": true}` |
| `live/send` | `{"channel": "orders:7", "payload": "{\"n\": 1}"}`. The payload is JSON as a text, 64 KiB at most |
| `schedules/run` | `{"id": "…"}`, of `schedules` |
| `mail/clear` | |
| `cache/forget`, `cache/flush` | `{"key": "…"}` |
| `profiler/clear` | |
| `impersonation/start`, `impersonation/stop` | `{"id": 7}` |
| `migrations/run`, `migrations/rollback` | Like `lynd migrate` and `migrate:rollback` |
| `ui/add` | `{"name": "Pagination"}`. `"force": true` replaces an existing file, also in the next ones |
| `ui/crud` | `{"model": "users", "fields": "name, email", "auth": true}`: a page for a table, like [`lynd make:crud`](cli.md#a-page-for-a-table). A table that exists is used as it is; without `fields`, with its columns |
| `ui/remote/install` | `{"repo": …, "commit": …, "file": …}` |
| `ui/export`, `ui/install` | `{"file": "ui/components/Card.lynd"}`, `{"bundle": {…}}` |

Errors are `{"error": "…"}`. Without a database what needs one gets 400, `Database is not connected`; one that can't be reached is a 500 with the reason, and so
is a statement that the database refuses. A failed migration leaves those that ran before it in the same call.

## The component graph

The Components screen draws every component of the app as a box: pages (with their route), layouts and components, in columns from
the pages to what they render.

- **Renders**: an arrow from a component to each component it uses, labelled with the props it passes (`title, count, children`). Tags
  inside `{...}`, in a `.map(...)` for example, count too. A layout's dashed arrow points to the pages it wraps.
- **Contexts**: shared browser state (`var cart = context('cart', [])`, see [Shared Context](context.md)) and request values on the
  server (`Context.get('user')`) as round boxes. An orange arrow goes from each component that writes a context (a handler assigns to
  the variable, as in `cart = [...cart, sku]`, or `Context.set` and `Context.define`, in the bootstrap file too), a dotted one to each
  component that only reads it.
- Click a box for its details: the props with their types and defaults, what it renders and with which props, who renders it (and a
  required prop they leave out), the layouts around it, and its contexts. Clicking a context lists who writes and who reads it.
- The list on the left filters by name, route or file; scroll to zoom and drag to move. Components that nothing renders, and files that
  couldn't be read, are listed when nothing is selected.

A component is known by its name, as in markup, so `id` and `name` are the same. A prop is a parameter of the component function: its
type as written (`dynamic` when it has none), `required` for a positional parameter and a `required` named one, and its default as
written (`{int count = 0}` gives `"0"`).

`GET /_lyn/studio/api/graph` answers the same data as JSON: `{components: [{id, name, file, line, kind, route, layouts, props: [{name,
type, required, default}], renders: [{component, tag, props, line}], contexts: [{id, key, kind, access, variable?}]}], contexts: [{id, key,
kind, default, readers, writers}], problems: [{file, line, message}]}`. `kind` is `page`, `layout` or `component`; a context's `kind` is
`client` for `context()` and `server` for `Context`. A tag that is no component of the app has `component: null`. Every Lyn port
answers in this shape and draws it with the same view.

## Acting as a user

Under Auth & Middleware, choose an account to see the app as that user, in the same browser. The list comes from the `users` table, without passwords
and other secrets. Over the API, send the cookie of the session along. `Auth.isImpersonating` tells whether a session does this, and
`Auth.stopImpersonating()` ends it.

## Who can open it

Only you, at this computer. Studio refuses, with status 403:

- Host names other than `localhost`, `*.localhost` and IP addresses, so that another site can't reach it under a name of its own (DNS rebinding):

  ```text
  Lyn Studio doesn't answer to the host name 'dev.test': only to localhost, *.localhost, IP addresses and the names you allow, so that a page on another site can't reach it through DNS rebinding. To open Studio at this name, add LYN_STUDIO_HOSTS=dev.test to .env (or pass allowedHosts to app.studio()).
  ```

- Requests from other sites, and links there that lead to it.
- Connections from other computers, and those a proxy or tunnel passes on for one: `Lyn Studio is restricted to localhost unless an explicit guard is
  configured`.

It isn't covered by your middleware, so a CORS rule doesn't open it. In production it doesn't exist: `app.studio()` throws there.

For a test server, let people in with a guard in the bootstrap file. Only `true` lets a request in. Studio then answers other computers too, at any
host name unless you list some:

```dart
// app/boot.dart
import 'package:lyn_dart/lyn_dart.dart';

void bootstrap(LynApp app) {
  if (!Env.isProduction()) app.studio(guard: (request) => Auth.can('admin'));
}
```

Don't decide by `request.remoteAddress` in it: a proxy on the same computer connects from `127.0.0.1` for visitors anywhere.

### Tunnels, proxies and other computers

Tunnels and proxies on your computer (ngrok, cloudflared, nginx) connect from `127.0.0.1` too, so Studio, hot reloading and the
[admin console](admin.md#who-gets-in) read for whom they do: `X-Forwarded-For`, `X-Real-IP`, `CF-Connecting-IP`, `True-Client-IP`, `X-Client-IP`,
`X-Cluster-Client-IP`, `Fly-Client-IP`, `Forwarded`, and other headers whose names end like one of these. They refuse unless that is this computer
as well, or when a value can't be read as an address, or `X-Forwarded-Host` names another host than the one asked for.

**What passes on no address opens Studio to everyone it lets in**, because nothing tells its visitors from you. Never put these in front of a
development server that others can reach: a raw TCP forward (`ssh -R`, `ngrok tcp`, a port forwarded in a router), or a proxy that isn't set to
pass the address on, such as nginx with only `proxy_pass`. It needs these lines:

```text
proxy_set_header Host $host;
proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
```

To use Studio of another computer, bring its port to your own (`ssh -L 8080:127.0.0.1:8080 you@machine`) and open
`http://localhost:8080/_lyn/studio`.
