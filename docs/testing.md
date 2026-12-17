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
| `withHeader(name, value)`, `withCookie(name, value)` | For all requests that follow |
| `fromIp('10.1.2.3')`, `overHttps()` | |

Cookies of the answers are kept, so a sign-in lasts for the following calls.

`actingAs(user)` doesn't work in 0.8.1: the request doesn't see that user. Sign in through your own login function, or send a token:
`t.withHeader('Authorization', 'Bearer ${Auth.issueToken({'id': 1, 'name': 'Ada'})}')`.

The answers have `status`, `body`, `headers`, `json()`, and the checks `assertOk`, `assertStatus(404)`, `assertRedirect('/login')`,
`assertSee(text)`, `assertDontSee(text)`, `assertHeader(name, [value])`, `assertHeaderMissing(name)` and `assertJsonPath('a.0.b', value)`.
They can be chained.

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

`AppTester` doesn't run JavaScript, and neither `lynd check` nor the Dart compiler looks at the code made for the browser. A quick check that
it is at least valid JavaScript, with Node:

```dart
// test/browser_code.dart
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';

void main() {
  final project = LynProject(LynConfig.load(Directory.current.path))..compileAll(writeToCache: false);
  for (final file in project.compiledFiles.values) {
    file.jsComponents.forEach((name, code) {
      if (code.isEmpty) return;
      final script = File('${Directory.systemTemp.path}/$name.js')..writeAsStringSync(code);
      final result = Process.runSync('node', ['--check', script.path]);
      if (result.exitCode != 0) {
        print('${file.file}: <$name> has code the browser cannot run\n${result.stderr}');
        exitCode = 1;
      }
    });
  }
}
```

It finds what breaks a whole page, such as a `switch` in a handler. A method that JavaScript doesn't have shows up only when it runs, so test
important pages with a browser tool such as Playwright against `lynd serve`.

The class `BrowserSession` in the package doesn't work in 0.8.1.
