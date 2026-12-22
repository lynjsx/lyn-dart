# Cache

`LynCache` keeps values for a while: in memory, in files, or in Redis.

```dart
// ui/api/rates.lynd
Future<Dict> loadRates() async {
  final res = await Outbound.send('GET', 'https://rates.example.com/latest.json');
  if (!res.ok) throw RpcError('Rates are not available', 503);
  return LynJson.decodeObject(res.body);
}

@Route('/api/rates')
Future<Dict> rates() => LynCache.remember('rates', loadRates, ttlSeconds: 600);
```

`remember` returns the kept value, or runs the function and keeps its result.

All calls return a `Future`, so the function that uses them is `async`. A component can't wait: read the cache in a server function or
an endpoint.

| Call | Does |
| --- | --- |
| `LynCache.get('key')` | The value, or `null` |
| `LynCache.put('key', value, ttlSeconds: 60)` | Keeps it. Default one hour; `0` for no end |
| `LynCache.remember('key', () => …, ttlSeconds: 60)` | Get, or compute and keep. A `null` result isn't kept |
| `LynCache.has('key')`, `LynCache.forget('key')` | |
| `LynCache.increment('hits')`, `decrement('stock', 5)` | Returns the new number. Starts at 0, and removes the time limit of the key |
| `LynCache.flush()` | Removes everything |

## Stores

Memory is the default: fast, per process, and empty after a restart or a [hot reload](hot-reloading.md). Choose another one in the
bootstrap file:

```dart
LynCache.use(FileCacheStore('/srv/app/cache'));
LynCache.use(RedisCacheStore(
  RedisRespClient(host: '127.0.0.1', port: 6379, password: Env.get('REDIS_PASSWORD')),
  prefix: 'shop:',
));
```

| Store | Notes |
| --- | --- |
| `MemoryCacheStore()` | Keeps the objects themselves. Has no size limit: expired entries are removed only when they are read |
| `FileCacheStore(folder)` | One JSON file per key. Shared by processes on one machine. `increment` isn't atomic between them |
| `RedisCacheStore(client, prefix: 'lyn:')` | Values as JSON. `increment` is atomic. `flush()` removes the keys with this prefix only |

With files and Redis, values must be JSON: a `DateTime` fails with `JsonUnsupportedObjectError`. When Redis can't be reached, calls throw a
`SocketException`.

## Redis

One client keeps one connection, which the whole app can share. It connects again by itself:

```dart
final redis = RedisRespClient.url(Env.get('REDIS_URL', 'redis://127.0.0.1:6379')!);

LynCache.use(RedisCacheStore(redis, prefix: 'shop:'));
Session.use(RedisSessions(redis));
Live.useRedis(client: redis);
```

Any command works. An error of Redis is a `RedisException`:

```dart
// app/visits.dart
import 'package:lyn_dart/lyn_dart.dart';

Future<int> countVisit(RedisRespClient redis) async {
  final n = await redis.command(['INCR', 'shop:visits']) as int;
  if (n == 1) await redis.command(['EXPIRE', 'shop:visits', '86400']);
  return n;
}
```

`rediss://` encrypts the connection and checks the certificate; `RedisRespClient.url(url, caFile: '/etc/redis-ca.pem')` trusts your own authority.

For your own store, implement `CacheStore` (`get`, `put`, `has`, `forget`, `flush`, `increment`, `decrement`).

`Outbound.send`, used above, is the framework's HTTP client. It doesn't follow redirects and gives up after 15 seconds
(`timeout: Duration(seconds: 5)`); `headers` and `body` are its other options.

In tests, `LynCache.reset()` goes back to an empty memory store.
