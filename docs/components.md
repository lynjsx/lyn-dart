# Components

A component is a top-level function in a `.lynd` file whose name starts with a capital and whose return type is `LynNode`. It
returns markup in parentheses:

```dart
// ui/components/counter.lynd
LynNode Counter(int start, {String label = 'Count'}) {
  var count = state(start);
  final doubled = count * 2;

  return (
    <section class="counter">
      <p>{label}: <b>{count}</b>, doubled: <b>{doubled}</b></p>
      <button onClick={() { count = count + 1; }}>Add one</button>
    </section>
  );
}
```

```dart
// ui/pages/index.lynd
LynNode Index() {
  return (
    <main>
      <Counter start={5} />
      <Counter start={10} label="Other" />
    </main>
  );
}
```

Functions that start with a small letter are [server functions](#server-functions) and helpers. Ready-made components are in
[UI Components](ui-components.md).

## Markup

| Write | For |
| --- | --- |
| `<p>{name}</p>` | A value. Text is escaped. `null`, `true` and `false` show nothing |
| `<img src={url} alt="Photo" />` | Attributes: a Dart expression in braces, or a string in quotes. `"…"` doesn't interpolate `$name`: use `title={'Hi $name'}` |
| `<>…</>` | Several elements without one around them |
| `<input disabled />` | An attribute that is `true`. A `false` or `null` attribute is left out |
| `class={{'on': open, 'tab': true}}` | Classes by condition. A list works too: `class={['tab', open ? 'on' : null]}` |
| `style={{'color': red ? 'red' : 'inherit'}}` | Inline styles as a map |
| `{open ? <p>Open</p> : null}` | Markup by condition |
| `{rows.map((r) => <li key={r['id']}>{r['name']}</li>).toList()}` | A list. `key` lets the browser move a row instead of rewriting it |
| `<textarea value={text}></textarea>`, `<select value={chosen}>` | Work like `<input value={…}>` |
| `<!-- note -->`, `{/* note */}` | Comments, left out of the page |
| `className`, `htmlFor` | Accepted as `class` and `for` |

Tags must be closed. Mistakes are reported with their place:

```text
/app/ui/pages/index.lynd:4:12: Mismatched closing tag </div> (expected </p>)
/app/ui/pages/index.lynd:7:3: Unknown component <Cuonter /> (not defined in project ui/)
```

A URL attribute (`href`, `src`, `action`, ...) with a scheme like `javascript:` is written as `about:blank`.

### Trusted HTML

`html={…}` puts HTML in an element as it is. Only use it for HTML you made or sanitized yourself. The element can't have children as
well (`Element <div> with html={...} cannot also have children`).

```dart
// ui/components/article.lynd
LynNode ArticleBody(String rendered) {
  return (<div class="article" html={rendered} />);
}
```

## Props

Parameters of the component are its attributes, matched by name. Positional and named parameters are the same to the caller.

- A missing attribute gets the parameter's default, or else the empty value of its type: `0`, `''`, `false`, an empty list or map.
  There is no error for a missing one. For a type without an empty value, use a nullable type.
- A string is converted where the parameter is an `int`, `double` or `bool`: `<Counter start="5" />` works.
- `children` is what stands between the tags:

```dart
// ui/components/card.lynd
LynNode Card({String title = '', LynNode children = LynNode.empty}) {
  return (
    <section class="card">
      <h2>{title}</h2>
      {children}
    </section>
  );
}
```

```dart
// ui/pages/about.lynd
LynNode About() {
  return (<Card title="About us"><p>We sell tea.</p></Card>);
}
```

**Props are fixed when the page renders.** When the parent's state changes, the child doesn't get a new value: `<Badge n={count} />`
shows the first `count` forever. Share a value that changes with [`context()`](context.md), or keep the markup in one component.

## Static and interactive

A component without `state()`, `context()`, `live()`, `call()`, event handlers or a title that depends on them is **static**: the
server renders it and the browser gets no code for it. Any other component is an **island**: the page carries its state, its props
and the JavaScript of its handlers.

- All props of an interactive component are in the page's source, whether the browser uses them or not. Pass
  `name={user['name']}`, not `user={user}`.
- A variable of the component that isn't state is sent when browser code reads it, and often as a whole even if only one field is read.
  Take the field out first, so only that can be sent: `final name = user['name'];`, and use `name` in the markup.

## State

`state(initial)` works only as the value of a variable at the top of the component:

```dart
// ui/pages/todo.lynd
LynNode Todo() {
  var draft = state('');
  List<dynamic> items = state([{'id': 1, 'title': 'Buy tea', 'done': false}]);
  final open = items.where((i) => i['done'] != true).length;

  return (
    <main>
      <form onSubmit={(e) {
        e.preventDefault();
        if (draft.trim().isEmpty) return;
        items = [...items, {'id': items.length + 1, 'title': draft.trim(), 'done': false}];
        draft = '';
      }}>
        <input value={draft} onInput={(e) { draft = e.target.value; }} />
        <button>Add</button>
      </form>
      <p>Open: <b>{open}</b></p>
      <ul>
        {items.map((i) => (
          <li key={i['id']}>
            <label>
              <input type="checkbox" checked={i['done']} onChange={() {
                items = items.map((x) => x['id'] == i['id'] ? withKey(x, 'done', !x['done']) : x).toList();
              }} />
              {i['title']}
            </label>
            <button onClick={() { items = items.where((x) => x['id'] != i['id']).toList(); }}>Delete</button>
          </li>
        )).toList()}
      </ul>
    </main>
  );
}
```

- State holds what JSON can hold: strings, numbers, booleans, `null`, lists, and maps with string keys.
- **Derived values**: a variable computed from state (`open` above) is computed again in the browser when the state changes. It
  must be one expression the browser can run; see [Dart in the Browser](browser-stdlib.md).
- Lists and maps can be changed in place (`items.add(x)`, `row['done'] = true`) or replaced. Both update the page.
- `var rows = state([{'id': 1}])` has the type that Dart infers, here `List<Map<String, int>>`. Write the type on the left when the
  list will hold other things: `List<dynamic> rows = state([...])`. `state<List<dynamic>>([...])` doesn't change it.

### Text after a value

In 0.8.1, plain text that follows a changing value in the same element disappears at the first update:

<!-- no-check -->
```dart
<p>{count} items</p>            // "3 items" becomes "4"
<p><b>{count}</b> items</p>     // works
<p>{'$count items'}</p>         // works
```

Text before the value is fine. `{a}{b}` is fine too.

## Conditions: `if`

An `if` in the body of a component runs once, on the server, while the page renders. It doesn't run again in the browser when state
changes. Choose between markup that follows state with a conditional expression in the markup: `{open ? <p>Open</p> : null}`.

## Events

An attribute `on` + a capital, such as `onClick`, `onInput`, `onSubmit`, `onKeyDown` or `onDrop`, takes a function. It gets the
browser's event, if it asks for it:

```dart
// ui/pages/events.lynd
LynNode Events() {
  var text = state('');
  var log = state('');

  void clear() {
    text = '';
    log = 'cleared';
  }

  return (
    <main>
      <input value={text}
             onInput={(e) { text = e.target.value; }}
             onKeyDown={(e) { if (e.key == 'Escape') { text = ''; } }} />
      <button onClick={() => text = 'x'}>One expression</button>
      <button onClick={() { text = upper(text); log = 'done'; }}>Several statements</button>
      <button onClick={clear}>A local function</button>
      <p>{log}</p>
    </main>
  );
}
```

Handlers are translated to JavaScript, so they can use the browser (`window.localStorage`, `setTimeout`, `confirm(…)`) and the part
of Dart described in [Dart in the Browser](browser-stdlib.md). Read that page before writing longer ones: what can't be translated
isn't reported, and breaks the page's script.

`onclick={…}` in small letters is an error: `Lowercase event attribute "onclick={...}" is forbidden; use camelCase "onClick={...}".`

A function inside the component, like `clear`, runs in the browser. Use it to share code between handlers. It can't call a server
function: do that in the handler itself.

### onMount

`onMount` runs once, with the element, when the page is ready. If it returns a function, that runs when the element leaves the page:

```dart
// ui/components/clock.lynd
LynNode Clock() {
  return (
    <time onMount={(el) {
      final timer = setInterval(() { el.textContent = window.Date().toString(); }, 1000);
      return () { clearInterval(timer); };
    }}></time>
  );
}
```

## Server functions

A handler that calls a top-level function calls it on the server:

```dart
// ui/pages/subscribe.lynd
String subscribe(String email) {
  final clean = validate({'email': email}, {'email': 'required|email'});
  if (clean['email'] == 'taken@example.com') throw RpcError('Already subscribed', 409);
  return 'Subscribed ${clean['email']}';
}

LynNode Subscribe() {
  var email = state('');
  var message = state('');
  var error = state('');
  var busy = state(false);

  return (
    <form onSubmit={(e) {
      e.preventDefault();
      busy = true;
      error = '';
      try {
        message = subscribe(email);
      } catch (err) {
        error = get(fieldErrors(err), 'email', err.message);
      } finally {
        busy = false;
      }
    }}>
      <input value={email} onInput={(e) { email = e.target.value; }} />
      <button disabled={busy}>Subscribe</button>
      <p class="ok">{message}</p>
      <p class="error">{error}</p>
    </form>
  );
}
```

- The call waits for the answer; the next line runs after it. The function may be `async` and return a `Future`.
- Arguments go **by position**: `save(id, title)`. A named argument in a handler's call breaks the page's script.
- It may live in any `.lynd` file of the app.
- Arguments are checked against the parameter types. `save("x")` for an `int` is refused with `Argument "id" must be int`.
- Arguments and results are JSON. Return maps, lists, strings and numbers, not objects of your classes.

**Every function that a handler calls can be called by anyone** who can reach the app, with any arguments. Check the user and the
input in the function: see [Auth and Middleware](auth-and-middleware.md#protecting-functions-endpoints-and-pages).

In `catch (err)`:

| Expression | Value |
| --- | --- |
| `err.message` | The message of the `RpcError`, `Validation failed`, or `Internal server error` for any other exception |
| `err.status` | The HTTP status; `0` when the server couldn't be reached |
| `err.data` | The third argument of `RpcError('…', 400, data)` |
| `fieldErrors(err)` | First message per field after a failed `validate()` |

`on RpcError catch (err)` catches every error, whatever type is named. An error that isn't caught goes to the browser's console.

The server doesn't log exceptions in server functions. While developing, put `app.rpc.configure(debug: true);` in the bootstrap file:
`err.message` then has the real message. Production ignores it.

## Requests with call()

`call()` runs an HTTP request and keeps its result, status and progress in state:

```dart
// ui/pages/search.lynd
@Route('/api/teas')
List<String> teas([String q = '']) => ['Green tea', 'Black tea', 'Mint'].where((t) => t.toLowerCase().contains(q)).toList();

LynNode Search() {
  var q = state('');
  final (found, status, error, loading, run, _) = call('/api/teas', lazy: true);

  return (
    <main>
      <input value={q} onInput={(e) { q = e.target.value; run('/api/teas?q=' + urlencode(q)); }} />
      <p>{loading ? 'Searching' : status}</p>
      <p class="error">{error}</p>
      <ul>{map(found, (t) => <li key={t}>{t}</li>)}</ul>
    </main>
  );
}
```

The six values are, in order:

| Value | Meaning |
| --- | --- |
| data | The answer (JSON is decoded), `null` before the first one |
| status | `idle`, `loading`, `success` or `error` |
| error | The message, or `null` |
| loading | `true` while a request is out |
| run | Starts a request: `run()`, `run(body)`, `run('/url')`, or `run('/url', body)` |
| progress | 0 to 100 for an upload |

Use `_` for one you don't need. The other form is a handle: `final up = call('/api/upload', method: 'POST', lazy: true);` with
`up.data`, `up.status`, `up.error`, `up.loading`, `up.progress` and `up.run(file)`.

| Option | Meaning |
| --- | --- |
| `lazy: true` | Wait for `run()`. Without it the request starts when the page loads |
| `method: 'POST'` | Default `GET` |
| `body: {'q': q}` | Sent as JSON. A `File` is sent as a form with the field `file` |
| `headers: {'Accept': 'text/csv'}` | Request headers |
| `credentials: 'include'` | As for `fetch` |

A new request cancels the one before it, so only the newest answer counts. The first argument is a URL, not the name of a server
function. To use `call()` with a server function, give it a function that returns the result:
`call((id) { return loadOrder(id); }, lazy: true)`. An upload with progress is in
[Uploads and Storage](uploads-and-storage.md#progress).

## Drag and drop

The browser's drag events work as they are:

```dart
// ui/pages/sort.lynd
LynNode Sort() {
  var items = state(['One', 'Two', 'Three']);
  var dragged = state('');

  return (
    <ul>
      {items.map((item) => (
        <li key={item} draggable="true"
            onDragStart={() { dragged = item; }}
            onDragOver={(e) { e.preventDefault(); }}
            onDrop={(e) { e.preventDefault(); items = concat(without(items, dragged), dragged); }}>
          {item}
        </li>
      )).toList()}
    </ul>
  );
}
```

## Permissions in markup

`permission="…"` on an element or a component leaves it out for users without that permission:

```dart
// ui/components/toolbar.lynd
LynNode Toolbar() {
  return (
    <nav>
      <a href="/tasks">Tasks</a>
      <a href="/tasks/trash" permission="tasks.delete">Trash</a>
      {isAllowed('reports.view') ? <a href="/reports">Reports</a> : null}
    </nav>
  );
}
```

This hides; it doesn't protect. The function behind the button must check too. See
[Auth and Middleware](auth-and-middleware.md#permissions).

## What doesn't work in 0.8.1

- **A component inside markup that the browser renders.** In `{open ? <Counter start={1} /> : null}`, with `open` in state, the
  browser writes an empty `<counter>` element, also at page load. Keep components in markup that stays, and hide them with
  `style` or `hidden={!open}`.
- **Handlers in the children of a component.** In `<Card><button onClick={…}>…</button></Card>` the handler is dropped without an
  error, and values in the children don't update. Make a component of the children (`<Card><SaveButton /></Card>`).
- **State used only inside the rows of a constant list.** `{tabs.map((t) => <li class={t == tab ? 'on' : ''}>…)}` doesn't update when
  `tabs` isn't state. Read the state in the function, before the markup:

```dart
// ui/components/tabs.lynd
LynNode Tabs() {
  var tab = state('info');
  final tabs = ['info', 'price'];
  return (
    <ul>
      {tabs.map((t) {
        final on = t == tab;
        return <li class={on ? 'on' : ''} onClick={() { tab = t; }}>{t}</li>;
      }).toList()}
    </ul>
  );
}
```

- **A value that only a derived value uses.** With `final total = rows.length;` from a prop and `final last = min(total, page * 10);`
  from state, the browser reports `total is not defined`: `total` isn't sent, as no markup or handler reads it. Write the expression out:
  `min(rows.length, page * 10)`.
- **`@Auth` on a component inside a page.** It is checked on pages only. `@Permission` works on both.

## Common mistakes

| What you see | Cause |
| --- | --- |
| Nothing on the page reacts; `Uncaught SyntaxError` in the console | A handler or changing markup uses Dart the browser can't run. See [Dart in the Browser](browser-stdlib.md#when-a-page-stops-reacting) |
| `[Lyn] <Index> rendering block 0 failed: ReferenceError: kinds is not defined` | Markup that changes reads a top-level variable. Copy it into the component: `final list = kinds;` |
| `Uncaught SyntaxError: Unexpected identifier '__lyn'` | Markup that changes, or a local function, calls a server function. Call it in the handler and keep the result in state |
| `A value of type 'List<dynamic>' can't be assigned to a variable of type 'List<Map<String, int>>'` | Give the state variable a type: `List<dynamic> rows = state([...])` |
| `Unknown component <X />` | Misspelled, or its file is outside `ui/` |
