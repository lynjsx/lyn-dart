# Microservices

A function with `@Service('billing')` can run in another process of the same app. The pages that call it don't change.

```dart
// ui/pages/invoices.lynd
@Service('billing')
Dict charge(int invoice) => {'invoice': invoice, 'by': Mesh.selfName() ?? 'the app itself'};

LynNode Invoices() {
  var result = state(null);
  return (
    <main>
      <button onClick={() { result = charge(5); }}>Charge</button>
      <p>{str(get(result, 'by'))}</p>
    </main>
  );
}
```

With one process, `charge` runs there. To try it split, let `lynd` start everything:

```bash
lynd serve --split                    # or --split --replicas 2, two processes of each service
# Lyn Dart dev server running at http://127.0.0.1:8080
#   Service billing: http://127.0.0.1:52110
```

The page now shows `billing`. All processes compile again when a file changes, print their messages with `[billing]` in front, and end with the web
app. The key between them is made for you.

On servers, start the same app once for each part:

```bash
export INTERNAL_SERVICE_KEY=$(openssl rand -hex 32)

# the billing node
lynd serve --port 9001 --service billing

# the web app, in another terminal with the same INTERNAL_SERVICE_KEY
LYN_SPLIT_SERVICES='{"billing":["http://127.0.0.1:9001"]}' lynd serve --port 8080
```

The browser still talks to the web app only, which passes the call on.

A [built app](building-and-deploying.md) takes the name from the variable `LYN_SERVICE=billing`, which `lynd serve` reads as well.

| Variable | On | Meaning |
| --- | --- | --- |
| `LYN_SERVICE` | a service node | Its name. The node then accepts only signed calls |
| `LYN_SPLIT_SERVICES` | the web app | Where the services are: JSON as above, or `billing=http://a:9001\|http://b:9001,mail=http://c:9002` |
| `INTERNAL_SERVICE_KEY` | all | The shared secret. At least 32 bytes in production |

Addresses that stay the same can be in `lyn.json`: `"services": {"billing": ["http://10.0.0.5:9001"]}`. In code: `Mesh.register('billing', ['http://10.0.0.5:9001'])`.
For one service, the code counts before the variable, and the variable before `lyn.json`.

`lynd split:plan --replicas 2` prints the services an app has, with made-up ports to start from:

```json
{
  "billing": {
    "functions": ["charge"],
    "replicas": 2,
    "endpoints": ["http://127.0.0.1:9001", "http://127.0.0.1:9002"]
  }
}
```

## What is passed on

- Only calls **from the browser**. When your own server code calls `charge(5)`, it runs where the caller runs. To send it:

```dart
final result = await Mesh.forwardRpc(targetService: 'billing', fnName: 'charge', args: [5]);
print(result);
```

- The signed-in user goes along, so `@Auth` is checked on the node, with the node's own gates and roles. Nothing is checked before
  passing on.
- A service function that no page calls runs only for such signed calls. For a browser it is unknown: 404.
- With several addresses, calls take turns. When one can't be reached or answers with a 5xx, the next is tried; when none is left, the
  caller gets 503 `All replicas for service "billing" failed: …`. Errors such as 403 or 422 are passed back.
- The node runs the whole app, so both need the same code and their own database connections. Its pages are still served: keep nodes off
  the public network.
- Changes made on a node reach [live pages](live.md#several-processes) and sessions of the web app only through something they share:
  `Live.useRedis(…)`, and `Session.use(…)` with the database or Redis.
- The visitor's address goes along too, so `@RateLimit` on a node counts per visitor.

## How calls are signed

Each call has a token, valid once and for 60 seconds, made for that service and that exact body. A node refuses others with 401:
`Missing service Bearer token`, `Invalid HMAC service signature`, `Service token replay rejected`. Without a key on the node, every call is
refused. `APP_KEY` is never used instead.

Used tokens are remembered in memory. Several processes behind one address can share them in a folder:
`ServiceAuth.preventReplay(FileReplayStore('/srv/app/replay'))`.

### A key pair per service

With a shared key every node can sign. With Ed25519 keys only the web app can:

```bash
lynd service:keygen gateway
# LYN_SERVICE_SIGNING_KEY=qfQAYKct…      on the web app
# LYN_SERVICE_PUBLIC_KEYS=gateway:A8GZ…  on the nodes
```

The caller's name in the public key list is `gateway` unless the caller has a `LYN_SERVICE` of its own. Once a node has public keys it refuses
tokens made with a shared key.
