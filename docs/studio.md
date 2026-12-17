# Lyn Studio

Studio is a set of development tools at `/_lyn/studio`: routes, database, jobs, recorded requests. `lynd serve` turns it on outside
production.

## The page

In 0.8.1 the page has two problems:

- Started from your app's folder, `lynd serve` can't find the page's file and shows only the heading "Lyn Dart Studio". Start it from the
  `lyn-dart` folder instead:

  ```bash
  cd lyn-dart
  lynd serve --dir ../hello
  ```

- Several screens expect other data than this version sends:

| Screen | State |
| --- | --- |
| Profiler | Works. The status is always shown as 200 |
| Queue, Diagnostics, Impersonation | Open, with parts missing |
| Overview | Counts are `undefined`; the folder and the environment are right |
| Routes, Database, Middleware, UI Kit | Don't open, or are empty |

The data behind it is complete. Until the page is fixed, ask for it directly.

## The API

```bash
S=http://127.0.0.1:8080/_lyn/studio/api
curl $S/routes
```

| `GET` | Gives |
| --- | --- |
| `overview` | Versions, counts, and the app's environment variables with secrets masked |
| `routes` | Pages, endpoints and server functions, with parameters and guards |
| `middlewares` | Global middleware, and the guards that are active for each endpoint and function. An empty list here means the guard isn't checked |
| `services` | [Microservices](microservices.md) and their addresses |
| `db/tables` | Table names |
| `db/rows?table=notes&limit=50&offset=0` | Columns, rows and the total |
| `queue` | Jobs in memory, with progress, results and errors |
| `profiler` | The last 200 requests, with their SQL and times |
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
| `queue/work`, `queue/retry`, `queue/forget` | `{"id": "job_…"}` for the last two |
| `profiler/clear` | |
| `impersonation/start`, `impersonation/stop` | `{"user": {"id": 7, "name": "Ada"}}`: the session acts as this user |
| `ui/add` | `{"name": "Pagination"}` |

Impersonation is for a browser session: send its cookie along. `Auth.isImpersonating` tells whether one is on, and
`Auth.stopImpersonating()` ends it. The migrations calls have nothing to show, as the app's migrations aren't known to Studio.

## Who can open it

Only this computer. Studio refuses other addresses and requests that came through a proxy (`Lyn Studio is restricted to localhost unless an
explicit guard is configured`), requests from other sites, and unknown host names:

```text
Lyn Studio doesn't answer to host 'dev.test' (DNS rebinding protection). Add LYN_STUDIO_HOSTS=dev.test to .env to allow it.
```

It isn't covered by your middleware, so a CORS rule doesn't open it. In production it doesn't exist.
