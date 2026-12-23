# Live Updates

`live()` is state that follows the server: when something changes there, every page that shows it is brought up to date.

```dart
// app/boot.dart
import 'package:lyn_dart/lyn_dart.dart';

void bootstrap(LynApp app) {
  Schema.create('messages', (t) { t.id(); t.string('body'); });
  Live.allow('table:messages');
  Live.allow('chat');
}
```

```dart
// ui/pages/index.lynd
List<Dict> listMessages() => Db.table('messages').orderBy('id', 'DESC').limit(50).get();

void post(String body) {
  Db.table('messages').insert(validate({'body': body}, {'body': 'required|max:200'}));
}

LynNode Index() {
  List<dynamic> messages = live(listMessages());
  var draft = state('');
  return (
    <main>
      <input value={draft} onInput={(e) { draft = e.target.value; }} />
      <button onClick={() { post(draft); messages = listMessages(); draft = ''; }}>Send</button>
      <ul>{messages.map((m) => <li key={m['id']}>{m['body']}</li>).toList()}</ul>
    </main>
  );
}
```

Open the page in two windows: a message sent in one appears in the other after a moment, or at once with [`Live.push()`](#how-fast). The sender's own page doesn't wait for that, as the
handler fetches the list itself.

How it works: while `listMessages()` runs for the first render, Lyn notes which tables the query builder reads, here `messages`. The page
asks the server now and then for events on the channel `table:messages`. `insert`, `update` and `delete` of the query builder make such an
event, and the page then calls `listMessages()` again.

**Without `Live.allow` nothing happens.** Channels are closed until a rule opens them. The browser gets 403
(`Forbidden channel "table:messages"`) and shows what the first render had.

## Two forms

| Form | Listens to |
| --- | --- |
| `live(listMessages())` | The tables that the function reads through `Db.table` or a model. SQL given to `Db.select` isn't seen |
| `live('orders', listOrders())` | The channel you name |

With a plain call as the last argument, the page calls that function again after an event, as a [server function](components.md#server-functions):
guards and argument checks apply. With anything else, the payload of the event becomes the new value:

```dart
// ui/pages/chat.lynd
void say(String text) => liveNotify('chat', {'text': text.trim()});

LynNode Chat() {
  var last = live('chat', {'text': 'Nothing yet'});
  return (
    <main>
      <button onClick={() { say('Hello'); }}>Say hello</button>
      <p>{get(last, 'text')}</p>
    </main>
  );
}
```

Write the first value as a literal (`{'text': '…'}`). `dict('text', '…')` looks like a function call, so the page would ask the server for a
function named `dict`. For the same reason the last argument may not be an expression that starts with a call and ends in `)`.

## Sending events

| In | Write |
| --- | --- |
| `.lynd` files | `liveNotify('chat', payload)` |
| Any Dart file | `Live.publish('chat', payload)` |
| Automatically | Writes through the query builder and models, to `table:<name>` and, for one row, `table:<name>:<id>`, when a rule for that table exists or after `Live.watch('name')` |

The payload is JSON. Anyone who may listen to the channel gets it, so send ids rather than private rows.

## Who may listen

Rules go in the bootstrap file. Each is asked again on every request for events:

```dart
Live.allow('news');                                              // everyone
Live.allow('table:orders', (request) => Auth.check());           // signed-in users
Live.channel('project:{id}', (channel, params, request) {        // by the channel's name
  return Auth.can('projects.view', [params['id']]);
});
Live.channel('user:*', (channel, params, request) => channel == 'user:${Auth.user()?['id']}');
```

`{id}` matches one part without `:` or `/`, `*` anything. One rule that says yes is enough. A page may listen to 32 channels.

## How fast

Without a setting, a page asks every 1.5 seconds while events arrive, and slows down to 10 seconds when nothing happens. Tabs in the
background don't ask at all. To tell pages at once, push:

```dart
// in the bootstrap file
Live.push();                          // or Live.push(maxConnections: 2000), the default is 500
```

Each page then keeps one connection open. A page that comes when all are taken goes on asking. Before each event the session is read and
your rules are asked again, so a visitor who signs out hears nothing more. Behind a web server, switch off its buffering for `/_lyn/live`.

To only ask more often, set a fixed time on a page that has a `live()` value:

```dart
// ui/components/fast.lynd
LynNode FastLive() {
  return (<span hidden onMount={(el) { window.__lyn.live.setIntervalMs(1000); }}></span>);
}
```

## Several processes

Events are kept in the memory of the process, the last 2000. With replicas, [services](microservices.md) or `lynd queue:work`, let Redis carry
them, so that every page hears of every change:

```dart
// in the bootstrap file of all of them
Live.useRedis(url: Env.get('REDIS_URL', 'redis://127.0.0.1:6379'), prefix: 'shop:live:');
Live.push();
```

| Option | |
| --- | --- |
| `url: 'rediss://:password@redis.internal:6379/2'` | `rediss` encrypts. `caFile: '/etc/redis-ca.pem'` for a certificate of your own authority |
| `host:`, `port:`, `password:` | Instead of `url` |
| `prefix:` | Another one for each app that shares the Redis |

While Redis can't be reached, pages hear of changes in their own process. A script of yours that publishes and ends right away waits
first: `await Live.flush()`.

`Live.useMercure(hubUrl: …, publisherJwt: …)` sends each event to a Mercure hub, for programs of your own. Pages don't listen to it.

## Seeing events

[Studio](studio.md#live-events) lists the channels and the last events while you develop, and sends one for a test. A transport of your own is listed when it has
`Future<List<LiveEvent>> recent(int limit)`.

## For other programs

`GET /_lyn/live?channels=chat&since=<cursor>` answers
`{"cursor": 7, "events": [{"id": 7, "channel": "chat", "payload": {…}, "at": "…"}]}`. With `&stream=1` it is a stream of server-sent events, each
sent as it happens:

```bash
curl -N 'http://127.0.0.1:8080/_lyn/live?channels=chat&stream=1'
# :
#
# id: 8
# data: {"id":8,"channel":"chat","payload":{"text":"Hello"},"at":"2026-12-18T09:30:00.000Z"}
```
