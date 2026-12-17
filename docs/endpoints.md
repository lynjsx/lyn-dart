# JSON Endpoints and Validation

`@Route` on a function that starts with a small letter makes an HTTP endpoint. The file can be anywhere under `ui/`; `ui/api/` is the
usual place.

```dart
// ui/api/health.lynd
@Route('/api/health')
Dict health() => {'ok': true, 'service': 'shop'};
```

```bash
curl http://127.0.0.1:8080/api/health
# {"ok":true,"service":"shop"}
```

`Dict` is short for `Map<String, dynamic>`. An endpoint is for other programs, uploads, downloads and forms. For your own pages,
calling a [server function](components.md#server-functions) from a handler is simpler.

## Methods and URLs

```dart
// ui/api/items.lynd
final _items = <int, String>{1: 'Green tea', 2: 'Mug'};

@Route('/api/items/{id}', methods: ['GET'])
Dict showItem(int id) {
  final name = _items[id];
  if (name == null) throw RpcError('No such item', 404);
  return {'id': id, 'name': name};
}

@Route('/api/items', methods: ['POST'])
LynResponse createItem(LynRequest req) {
  final clean = validate(req.jsonMap(), {'name': 'required|string|min:2|max:80'});
  final id = _items.length + 1;
  _items[id] = clean['name'];
  return LynResponse.json({'id': id, ...clean}, status: 201);
}
```

```bash
curl http://127.0.0.1:8080/api/items/1
# {"id":1,"name":"Green tea"}
curl http://127.0.0.1:8080/api/items/9
# {"ok":false,"error":"No such item"}
curl -X POST -H 'Content-Type: application/json' -d '{"name":"Teapot"}' http://127.0.0.1:8080/api/items
# {"id":3,"name":"Teapot"}
curl -X DELETE http://127.0.0.1:8080/api/items
# {"ok":false,"error":"Method Not Allowed"}     (405, with an Allow header)
```

Without `methods` an endpoint answers `GET` (and `HEAD`). `{name}` is one segment of the path, `{...name}` the rest of it.

## Parameters

A parameter is filled by name from, in this order: the path, the query string, and the body (JSON, or a form).

| Parameter | Gets |
| --- | --- |
| `LynRequest req` | The request |
| `UploadedFile? file` | The uploaded file of the form field `file` |
| `int id`, `double price`, `bool open`, `String q` | The value in that type |
| `List<int> ids`, `List<String> tag` | All values of a repeated key (`?tag=a&tag=b`), or a JSON list |
| `Dict filter` | A JSON object |

```dart
// ui/api/search.lynd
@Route('/api/search/{shop}')
Dict search(int shop, {String q = '', int page = 1, List<String> tag = const []}) =>
    {'shop': shop, 'q': q, 'page': page, 'tag': tag};
```

```bash
curl 'http://127.0.0.1:8080/api/search/3?q=tea&page=2&tag=green&tag=cold'
# {"shop":3,"q":"tea","page":2,"tag":["green","cold"]}
curl 'http://127.0.0.1:8080/api/search/3?page=two'
# {"ok":false,"error":"Argument \"page\" must be int"}      (400)
```

| Case | Result |
| --- | --- |
| The value is missing, or `?page=` for a number | The default; `null` for a type with `?`; otherwise 400 `Missing parameter "shop"` |
| The value doesn't fit | 400 |
| A part of the path doesn't fit, such as `/api/search/abc` | 404 |

Positional and named parameters work alike.

## The request

| Member | Value |
| --- | --- |
| `req.method`, `req.path` | `'POST'`, `'/api/items'` |
| `req.query['q']` | Query string. Of a repeated key, the last value |
| `req.routeParams['id']` | Path parameters |
| `req.header('user-agent')`, `req.headers` | Header; names in small letters in the map |
| `req.cookie('theme')`, `req.cookies` | Cookies |
| `req.jsonMap()` | The JSON body as a map; `{}` when there is none. `req.json()` for a body that isn't an object |
| `req.isJson` | Whether the content type is JSON |
| `req.formFields`, `req.files`, `req.file('photo')` | A form's fields and files |
| `req.body`, `req.bodyBytes` | The body as text or bytes |
| `req.clientIp` | The client's address ([behind a proxy](security.md#behind-a-proxy)) |

A body that isn't valid JSON is answered with 400 `{"ok":false,"error":"Invalid JSON: Unexpected character"}`. To answer it yourself, catch the
`FormatException` that `req.jsonMap()` throws.

## The response

Return a map, a list, a string, a number or `null`, and it is sent as JSON with status 200. Markup (`LynNode`) is sent as HTML.
A function may be `async`. For anything else return a `LynResponse`:

```dart
// ui/api/responses.lynd
import 'dart:convert';

@Route('/api/plain')
LynResponse plainText() => LynResponse.text('Hello', headers: {'Cache-Control': 'no-store'});

@Route('/api/report.csv')
LynResponse report() => LynResponse.bytes(
      utf8.encode('id,name\n1,Tea\n'),
      contentType: 'text/csv; charset=utf-8',
      headers: {'Content-Disposition': 'attachment; filename="report.csv"'},
    );

@Route('/api/old')
LynResponse moved() => LynResponse.redirect('/api/plain', status: 301);

@Route('/api/theme', methods: ['POST'])
LynResponse setTheme() =>
    LynResponse.json({'ok': true}).withCookie(LynCookie(name: 'theme', value: 'dark', maxAge: 86400));
```

| Constructor | Sends |
| --- | --- |
| `LynResponse.json(data, status:, headers:)` | JSON |
| `LynResponse.text(…)`, `LynResponse.html(…)` | Text, HTML |
| `LynResponse.bytes(data, contentType:)` | Bytes |
| `LynResponse.redirect(path, status: 302)` | A redirect within the app; `external: true` allows another site |
| `LynResponse.sse(stream)` | Server-sent events: a `Stream<String>` of texts like `'data: 1\n\n'`. A comment every 15 seconds keeps the connection open |

`LynCookie` is `HttpOnly` and `SameSite=Lax` unless you say otherwise. Set `secure: true` in production. A header with a line break is
refused with an `ArgumentError`.

## Errors

| Throw | Answer |
| --- | --- |
| `RpcError('Gone', 410, {'since': 2024})` | 410 `{"ok":false,"error":"Gone","data":{"since":2024}}`. The status is 400 if you leave it out |
| `ValidationError` (from `validate`) | 422 `{"ok":false,"error":"Validation failed","errors":{"name":["…"]}}` |
| `NotFoundException('No row')` | 404 |
| `HttpException(418, 'Teapot')` | That status |
| Anything else | 500 as an HTML page |

(With `dart:io` imported, hide its own `HttpException`: `import 'dart:io' hide HttpException;`.)

## Validation

`validate(data, rules)` returns the checked values of the fields you name, and only those. If one fails it throws:

```dart
final clean = validate(
  {'title': 'Tea', 'price': '450', 'extra': 'x'},
  {'title': 'required|string|max:80', 'price': 'required|integer|min:1', 'note': 'nullable|string'},
);
print(clean); // {title: Tea, price: 450}
```

`price` became a number, `extra` was dropped. Rules are separated by `|`, or given as a list (`['required', 'regex:^a|b$']`), which is
needed when a rule contains `|`.

| Rule | Passes when |
| --- | --- |
| `required` | Present and not empty (`''`, blanks and `[]` are empty) |
| `nullable` | An empty value is kept as `null` |
| `string`, `integer` (`int`), `numeric`, `boolean` (`bool`), `list` (`array`) | The type fits. Numbers and booleans in text are converted: `'5'`, `'true'`, `'1'` |
| `min:n`, `max:n`, `between:a,b` | With `integer` or `numeric`: the number. Otherwise the length of the text or list. Maps and booleans have none, and fail |
| `email`, `url`, `uuid`, `date`, `alpha`, `alpha_num` | The text has that form. `url` means http or https |
| `in:a,b,c`, `not_in:a,b` | One of these, or none of them |
| `regex:^[a-z]+$` | Matches |
| `same:other`, `different:other`, `confirmed` | Compared with another field; `confirmed` looks at `name_confirmation` |
| `unique:users,email`, `exists:teams,id` | No row, or a row, in that table has the value. The column is the field's name if left out. Passes without a database |

Fields that aren't required and empty are skipped and left out of the result. A rule that doesn't exist throws
`Unknown validation rule "requird" on field "name"`.

Messages are in English, such as `The title field is required.` There is no option for other texts; `(e as ValidationError).errors` has
them by field if you want to replace them.

`validate` works the same in server functions. There the answer has the messages in `data.errors`, which
[`fieldErrors(err)`](components.md#server-functions) reads in the browser.

## Requests from other sites

- `POST`, `PUT`, `PATCH` and `DELETE` with a form body that a browser sends from another site are refused with 403:
  `Cross-site non-JSON requests to endpoints are forbidden`.
- JSON requests from another site need your permission first, as browsers ask for it (CORS). Give it in the bootstrap file:

```dart
// bootstrap.dart
import 'package:lyn_dart/lyn_dart.dart';

void bootstrap(LynApp app) {
  app.use(const Cors(origins: ['https://app.example.com'], credentials: true));
}
```

`Cors()` alone allows every origin, without cookies. Other options: `methods`, `headers` and `maxAge` (600 seconds).

## Guards

`@Auth`, `@Permission`, `@RateLimit` and `@Middleware` stand above or below `@Route`:
[Auth and Middleware](auth-and-middleware.md#protecting-functions-endpoints-and-pages).

## Limits

A request body may have up to 50 MB (413 above that), JSON up to 64 levels, and a form up to 1000 parts.
