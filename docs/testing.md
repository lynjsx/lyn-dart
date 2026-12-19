# Testing

`AppTester` sends requests to your app inside the test program, without a port. It needs no test package.

First generate the app's code, then write a program that imports it:

```bash
lynd build
```

```dart
// ui/pages/index.lynd
String greet(String name) {
  final clean = validate({'name': name}, {'name': 'required'});
  return 'Hello, ${clean['name']}';
}

@Auth()
Dict profile() => {'name': Auth.user()['name']};

@Route('/api/login', methods: ['POST'])
Dict login() {
  Auth.login({'id': 1, 'name': 'Ada'});
  return {'ok': true};
}

@Route('/api/upload', methods: ['POST'])
Dict upload(UploadedFile? file) => {'name': file?.name};

LynNode Index() {
  var text = state('');
  return (
    <main>
      <h1>Hi</h1>
      <button onClick={() { text = greet('Ada'); }}>Greet</button>
      <button onClick={() { text = str(get(profile(), 'name')); }}>Profile</button>
      <p>{text}</p>
    </main>
  );
}
```

```dart
// test/app_test.dart
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import '../.lyn-cache/gen/b1/lyn_bundle.dart';

Future<void> main() async {
  final t = AppTester(buildLynApp(LynConfig.load(Directory.current.path)));

  (await t.get('/')).assertOk().assertSee('<h1>Hi</h1>');

  (await t.rpc('greet', ['Ada'])).assertOk().assertJsonPath('result', 'Hello, Ada');
  (await t.rpc('greet', [''])).assertStatus(422).assertJsonPath('data.errors.name.0', 'The name field is required.');

  (await t.rpc('profile')).assertStatus(401);
  (await t.postJson('/api/login', {})).assertOk();
  (await t.rpc('profile')).assertJsonPath('result.name', 'Ada');

  (await t.postMultipart('/api/upload', files: [
    (field: 'file', fileName: 'note.txt', bytes: 'hi'.codeUnits, contentType: 'text/plain'),
  ])).assertOk().assertJsonPath('name', 'note.txt');

  print('All passed');
  exit(0);
}
```

```bash
dart --packages=.lyn-cache/.dart_tool/package_config.json test/app_test.dart
# All passed
```

With a `pubspec.yaml` ([Getting Started](getting-started.md#checking-the-code)), `dart run test/app_test.dart` is enough, and you can use
`package:test` around the same calls. Run `lynd build` again after changing a `.lynd` file.

`exit(0)` ends the program when the bootstrap file started timers. A failed check throws an `AssertionError` with the expected and the real
value, so the program ends with an error.

## AppTester

| Call | |
| --- | --- |
| `get(uri)`, `post(uri, body: '…')`, `postJson(uri, data)` | Each takes `headers: {…}` |
| `rpc('name', [args])` | Calls a server function as the browser does. A map gives arguments by name |
| `postMultipart(uri, fields: {…}, files: [...])` | |
| `request('DELETE', uri)` | Any method |
| `live(['table:orders'], since: cursor)` | The [live events](live.md) of these channels, as a page would get them |
| `withHeader(name, value)`, `withCookie(name, value)` | For all requests that follow |
| `fromIp('10.1.2.3')`, `overHttps()` | |

Cookies of the answers are kept, so a sign-in lasts for the following calls.

`t.actingAs({'id': 1, 'name': 'Ada'})` sends the calls that follow as this user, without a sign-in. `t.actingAs(null)` makes them a guest
again. Use your own login function to test the sign-in itself.

The answers have `status`, `body`, `headers`, `json()`, and the checks `assertOk`, `assertStatus(404)`, `assertRedirect('/login')`,
`assertSee(text)`, `assertDontSee(text)`, `assertHeader(name, [value])`, `assertHeaderMissing(name)` and `assertJsonPath('a.0.b', value)`.
They can be chained.

## Live events

```dart
// test/live_test.dart
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import '../.lyn-cache/gen/b1/lyn_bundle.dart';

Future<void> main() async {
  final t = AppTester(buildLynApp(LynConfig.load(Directory.current.path)));
  final cursor = (await t.live(['table:orders'])).assertOk().jsonMap()['cursor'] as int;
  Db.table('orders').insert({'code': 'A1', 'user_id': 1});
  (await t.live(['table:orders'], since: cursor)).assertJsonPath('events.0.channel', 'table:orders');
  (await t.live(['user:8'])).assertStatus(403);        // no rule lets this visitor listen
  exit(0);
}
```

## Database, mail and HTTP

Let the bootstrap file take the database from the environment, and set that before building the app:

```dart
Env.set('DATABASE', 'sqlite::memory:');             // in the test, before buildLynApp
Db.connect(Env.get('DATABASE', 'sqlite:app.sqlite')!); // in the bootstrap file

final box = Mailer.fake();                          // keeps mail instead of sending it
OutboundHttp.fake((method, url, headers, body) {    // answers Outbound.send and OAuth, S3 and mail APIs
  return OutboundResponse(status: 200, headers: {}, bodyBytes: utf8.encode('{"ok":true}'));
});
await LynQueue.work();                              // runs the waiting jobs now
print(box.messages.length);
```

Call `Mailer.fake()` after `buildLynApp`, because the bootstrap file may choose a transport.

## In the browser

`BrowserSession` runs a page's JavaScript in Node.js, without a browser. It gets the HTML of a page and a script, and gives back what the
script returns:

```dart
// test/browser_test.dart
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import '../.lyn-cache/gen/b1/lyn_bundle.dart';

Future<void> main() async {
  final app = buildLynApp(LynConfig.load(Directory.current.path));
  final page = await AppTester(app).get('/');
  final ran = await BrowserSession().runScript(
    html: page.body,
    scriptBody: """
      document.querySelector('button').click();
      await flush();
      return { text: document.querySelector('button').textContent };
    """,
  );
  if (ran.consoleErrors.isNotEmpty) throw StateError('${ran.consoleErrors}');
  print(ran.data['text']);
  exit(0);
}
```

`flush()` waits until the page has been updated. The document is a small imitation: elements, attributes, text and events, without layout,
styles and real network. A call of a server function needs a `fetch` of yours: `globalThis.fetch = async () => …`. Test important pages with
a browser tool such as Playwright against `lynd serve` as well.
