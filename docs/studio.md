# Lyn Studio

Studio is a set of development tools at `/_lyn/studio`: routes, database, jobs, recorded requests. `lynd serve` turns it on outside
production.

## The page

| Screen | Shows |
| --- | --- |
| Overview | Counts of components, pages, endpoints, functions and tables, and the app's environment variables with secrets masked |
| Routes | Pages, endpoints and server functions with their guards. A playground calls a server function with the session of your browser, guards included. [Microservices](microservices.md) have a list of their own |
| Auth & Middleware | Accounts of the `users` table to [act as](#acting-as-a-user), and which route has which guard |
| Database | Tables and their rows, an SQL runner, and [migrations](database.md#migrations) to run and roll back |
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
| `overview` | Versions, counts, and the environment variables |
| `routes` | Pages, endpoints and server functions, with parameters and guards |
| `middlewares` | Guards that come with Lyn, and those of each page, endpoint and function |
| `services` | [Microservices](microservices.md) and their addresses |
| `db/tables` | Tables with their columns and the number of rows |
| `db/rows?table=notes&limit=50&offset=0` | Columns, rows and the total |
| `queue` | Numbers, waiting jobs, failed jobs, and progress |
| `migrations` | Migrations, and which are applied |
| `profiler` | The recorded requests |
| `impersonation` | Who is signed in, and the accounts |
| `diagnostics` | Problems in the `.lynd` files |
| `ui/catalog` | The [UI components](ui-components.md) |

Calls that change something are `POST`, with JSON and the header `X-Lyn-Studio: 1`:

```bash
curl -H 'X-Lyn-Studio: 1' -H 'Content-Type: application/json' \
  -d '{"sql":"SELECT COUNT(*) AS n FROM notes"}' $S/db/query
# {"ok":true,"rows":[{"n":3}],"count":1}
```

| `POST` | Body |
| --- | --- |
| `db/query` | `{"sql": "…"}`. For a statement that writes, add `"allowWrite": true` |
| `queue/work` | |
| `queue/retry`, `queue/forget` | `{"id": "job_…"}`, or `{"all": true}` |
| `profiler/clear` | |
| `impersonation/start`, `impersonation/stop` | `{"id": 7}`, or `{"user": {"id": 7, "name": "Ada"}}` for a user who isn't in the table |
| `migrations/run`, `migrations/rollback` | Like `lynd migrate` and `migrate:rollback` |
| `ui/add` | `{"name": "Pagination"}`. `"force": true` replaces an existing file, also in the next ones |
| `ui/crud` | `{"model": "users", "fields": "name, email", "auth": true}`: a page for a table, like [`lynd make:crud`](cli.md#a-page-for-a-table). Without `fields`, the table's columns |
| `ui/export`, `ui/install` | `{"file": "ui/components/Card.lynd"}`, `{"bundle": {…}}` |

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
