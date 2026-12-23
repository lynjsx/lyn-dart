# Lyn Studio

Studio is a set of development tools at `/_lyn/studio`: routes, components, database, jobs, recorded requests. `lynd serve` turns it on outside
production.

## The page

| Screen | Shows |
| --- | --- |
| Overview | Counts of components, pages, endpoints, functions and tables, and the app's environment variables. A secret's value shows only its ends (`sk_l••••••••3f9a`; under 8 characters it is hidden whole). **Unmask** shows the full value and **Copy** copies it; both fetch it then from `env/reveal`, which only Studio's own page can call and which only gives values loaded from `.env` files, not the process environment |
| Routes | Pages, endpoints and server functions with their guards. A playground calls a server function with the session of your browser, guards included. [Microservices](microservices.md) have a list of their own |
| Components | The [component graph](#the-component-graph): props, what renders what, pages and layouts, and who reads or writes each context |
| Auth & Middleware | Accounts of the `users` table to [act as](#acting-as-a-user), and which route has which guard |
| Database | Tables and their rows, an SQL runner whose results show as a table (`NULL` marked, JSON values inline; **JSON** shows the raw response), and [migrations](database.md#migrations) to run and roll back |
| Database, Queue & Jobs | Waiting, delayed and failed jobs, with progress and errors. Work the ready ones, retry or forget the failed ones |
| UI Kit | [Components](ui-components.md) to add to the app, a page made from a table, and components as JSON, to bring to another app |
| Profiler | The last 200 requests: status, time, user, parameters, headers, SQL statements, and the exception behind an error |
| Diagnostics | Compiles the app as `lynd check` does |

Adding a component or a page writes files into your app. The profiler and the counts start afresh when a change of the code restarts the app.

## The API

```bash
S=http://127.0.0.1:8080/_lyn/studio/api
curl $S/routes
```

| `GET` | Gives |
| --- | --- |
| `overview` | Versions, counts, and the environment variables: `env` is a list of `{"key", "value", "masked", "file"}`, a secret's value with its middle hidden |
| `routes` | Pages, endpoints and server functions, with parameters and guards |
| `middlewares` | Guards that come with Lyn, and those of each page, endpoint and function |
| `graph` | The [component graph](#the-component-graph) |
| `services` | [Microservices](microservices.md) and their addresses |
| `db/tables` | Tables with their columns and the number of rows |
| `db/rows?table=notes&limit=50&offset=0` | Columns, rows and the total |
| `queue` | Numbers, waiting jobs, failed jobs, and progress |
| `migrations` | Migrations, and which are applied |
| `profiler` | The recorded requests |
| `impersonation` | Who is signed in, and the accounts |
| `diagnostics` | Problems in the `.lynd` files |
| `ui/catalog` | The [UI components](ui-components.md) |

Calls that change something, and `env/reveal`, are `POST` (a `GET` gets 405), with JSON and the header `X-Lyn-Studio: 1`, and not from another site:

```bash
curl -H 'X-Lyn-Studio: 1' -H 'Content-Type: application/json' \
  -d '{"sql":"SELECT COUNT(*) AS n FROM notes"}' $S/db/query
# {"ok":true,"rows":[{"n":3}],"count":1}
```

| `POST` | Body |
| --- | --- |
| `db/query` | `{"sql": "…"}`. For a statement that writes, add `"allowWrite": true` |
| `env/reveal` | `{"key": "STRIPE_SECRET"}`: `{"key", "value"}`, the full value. Only variables loaded from `.env` files; another name gets 404 |
| `queue/work` | |
| `queue/retry`, `queue/forget` | `{"id": "job_…"}`, or `{"all": true}` |
| `profiler/clear` | |
| `impersonation/start`, `impersonation/stop` | `{"id": 7}`, or `{"user": {"id": 7, "name": "Ada"}}` for a user who isn't in the table |
| `migrations/run`, `migrations/rollback` | Like `lynd migrate` and `migrate:rollback` |
| `ui/add` | `{"name": "Pagination"}`. `"force": true` replaces an existing file, also in the next ones |
| `ui/crud` | `{"model": "users", "fields": "name, email", "auth": true}`: a page for a table, like [`lynd make:crud`](cli.md#a-page-for-a-table). Without `fields`, the table's columns, except those that hold secrets or decide who may do what |
| `ui/export`, `ui/install` | `{"file": "ui/components/Card.lynd"}`, `{"bundle": {…}}` |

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

Under Auth & Middleware, choose an account to see the app as that user, in the same browser. The list comes from the `users` table. Over the
API, send the cookie of the session along. `Auth.isImpersonating` tells whether a session does this, and `Auth.stopImpersonating()` ends it.

## Who can open it

Only this computer. Studio refuses other addresses and requests that came through a proxy (`Lyn Studio is restricted to localhost unless an
explicit guard is configured`), requests from other sites, and unknown host names:

```text
Lyn Studio doesn't answer to host 'dev.test' (DNS rebinding protection). Add LYN_STUDIO_HOSTS=dev.test to .env to allow it.
```

It isn't covered by your middleware, so a CORS rule doesn't open it. In production it doesn't exist.
