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
| Database | Tables and their rows, an [SQL runner](#running-sql), [migrations](database.md#migrations) to run and roll back, and the queue: waiting, delayed and failed jobs, with progress and errors. Work the ready ones, retry or forget the failed ones |
| UI & Generator | [Components](ui-components.md) to add to the app, those of [a repository on GitHub](ui-components.md#components-from-a-repository), a page made from a table, and components as JSON, to bring to another app |
| Profiler | The last 200 requests: status, time, user, parameters, headers, SQL statements with their values, and the exception behind an error. Passwords and tokens are masked, in SQL too |
| Diagnostics | Compiles the app as `lynd check` does |

Adding a component or a page writes files into your app. The profiler and the counts start afresh when a change of the code restarts the app.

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
| `db/rows?table=notes&limit=50&offset=0` | Columns, rows and the total |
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
| `cache/forget`, `cache/flush` | `{"key": "…"}` |
| `profiler/clear` | |
| `impersonation/start`, `impersonation/stop` | `{"id": 7}` |
| `migrations/run`, `migrations/rollback` | Like `lynd migrate` and `migrate:rollback` |
| `ui/add` | `{"name": "Pagination"}`. `"force": true` replaces an existing file, also in the next ones |
| `ui/crud` | `{"model": "users", "fields": "name, email", "auth": true}`: a page for a table, like [`lynd make:crud`](cli.md#a-page-for-a-table). A table that exists is used as it is; without `fields`, with its columns |
| `ui/remote/install` | `{"repo": …, "commit": …, "file": …}` |
| `ui/export`, `ui/install` | `{"file": "ui/components/Card.lynd"}`, `{"bundle": {…}}` |

Errors are `{"error": "…"}`.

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
