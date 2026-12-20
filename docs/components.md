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
server renders it and the browser gets no code for it. Any other component is an **island**: the page carries its state, the JavaScript of
its handlers and changing markup, and what that code reads:

- Of props and other variables, only what code in the browser reads. Of a map or a list of maps, only the fields it reads: with
  `{user['name']}` in a handler or in markup that changes, the page has the name and nothing else of `user`.
- **Whole values** where the code uses them as a whole: passed to a server function, put in state, spread with `...`, or read with a key that
  isn't a constant.
- State, from its first value on, as a whole. Don't put a row with a `password_hash` in `state()`.
- The code of all handlers and all markup that can change, with the text written in it, also for visitors who never get to see it. Keep
  secrets in variables, not in the markup of a branch.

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
- **Derived values**: a variable computed from state (`open` above) is computed again in the browser when the state changes. It may be
  set in [`if` and `else`](#conditions-if) too, and may be declared with [`state()`](#state-the-body-computes).
- Lists and maps can be changed in place (`items.add(x)`, `row['done'] = true`) or replaced. Both update the page.
- `var rows = state([{'id': 1}])` has the type that Dart infers, here `List<Map<String, int>>`. Write the type on the left when the
  list will hold other things: `List<dynamic> rows = state([...])`. `state<List<dynamic>>([...])` doesn't change it.

## Conditions: `if`

An `if` that reads state works the way it reads: when the state changes, the browser follows the other branch.

```dart
// ui/pages/inbox.lynd
List<Dict> loadMessages(String user) => [{'id': 1, 'subject': 'Hi', 'body': 'How are you, $user?'}];

LynNode Inbox(String user) {
  var messages = state(loadMessages(user));
  var open = state<Map<String, dynamic>?>(null);

  var label = 'No messages';
  if (messages.length > 9) {
    label = 'Lots of messages';
  } else if (messages.isNotEmpty) {
    label = '${messages.length} messages';
  }

  if (open != null) {
    return (<article><button onClick={() { open = null; }}>Back</button><p>{open['body']}</p></article>);
  }
  return (
    <section>
      <h2>{label}</h2>
      <ul>{messages.map((m) => <li key={m['id']} onClick={() { open = m; }}>{m['subject']}</li>)}</ul>
    </section>
  );
}
```

This goes for `if`, `else if` and `else`, `switch` with constants (`case 1 || 2:`, `> 3`, `when …`, `_`), `? :`, `&&`, `||`, `+=`, `++`, and
`return null;`. When state chooses the `return`, the browser puts it in a `<div style="display:contents">`, which adds no box to the layout.
`Page.title()`, `Page.head()` and `Page.redirect()` follow the same paths.

### State the body computes

You may declare a computed value with `state()`, to show readers that it changes on the page:

```dart
// ui/pages/level.lynd
LynNode Level() {
  var count = state(0);
  String level = state('low');
  if (count > 2) {
    level = 'high';
  } else {
    level = 'low';
  }
  return (<button onClick={() { count++; }}>{level} {count}</button>);
}
```

`level` starts at `'low'` and follows `count`. Because the body assigns it, it is a computed value and works exactly like
`String level = 'low';`. If nothing it reads is state, it is computed once, on the server.

Change a `state()` variable in one place: in the body, or in event handlers. The next state change would overwrite what a handler set, so
both is a compile error. Let handlers change one variable, and compute a second one from it. That also goes for a first value that depends
on the visitor: write it into `state()`, as in `var tab = state(isAdmin ? 'all' : 'mine');`.

`context()`, `live()` and `call()` variables can't be computed from state. Change them in handlers.

### Branches for some visitors only

A condition that reads no state is decided by the server. The page gets the answer, and nothing that only the other branch reads:

```dart
// ui/pages/salaries.lynd
List<Dict> loadSalaries() => [{'name': 'Ada', 'salary': 5200}];

LynNode Salaries() {
  final isAdmin = Auth.can('salaries.view');
  var open = state(false);
  if (!isAdmin) {
    return (<p onClick={() { open = !open; }}>{open ? 'Ask your manager for access.' : 'Not for you'}</p>);
  }
  final rows = loadSalaries();
  if (open) {
    return (<ul>{rows.map((r) => <li key={r['name']}>{r['name']}: {r['salary']}</li>)}</ul>);
  }
  return (<button onClick={() { open = true; }}>Show salaries</button>);
}
```

A visitor who isn't an admin gets no `rows`. `isAdmin && open` works the same way, also in markup and handlers. Test `isAdmin` itself: the
compiler doesn't see that `role == 'x'` and `role == 'y'` exclude each other, and then sends what both sides read.

The server decides once, when it renders the page.

### What can't follow state

Each of these is a compile error at its line when the browser needs the value:

| Code | Instead |
| --- | --- |
| A variable that state changes in a loop, in a `try`, or with a method such as `rows.add(x)` | One expression (`where`, `fold`, a list with `if` and `for`), or `=` in `if` and `else` |
| A `return` in a loop or `try` that state decides | Find the value first, return after the loop |
| A server function in a value or markup that depends on state | Call it before that `if`, or in a handler, and keep the result in state |
| `state()`, `context()`, `live()` or `call()` in an `if` | The top of the component |
| A component in markup that the browser renders again: `{open ? <Cart /> : null}` | Keep it there always, in an element with `hidden={!open}` |
| Markup with state or handlers inside a component that has state itself | A component of its own: `<Card><SaveButton /></Card>` |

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

Handlers are translated to JavaScript, and mean there what they mean in Dart. They can use the browser as well: `window.localStorage`,
`setTimeout`, `confirm(…)`. What can't be translated is a compile error; see [Dart in the Browser](browser-stdlib.md).

`onclick={…}` in small letters is an error: `Lowercase event attribute "onclick={...}" is forbidden; use camelCase "onClick={...}".`

A function inside the component, like `clear`, runs in the browser. Use it to share code between handlers. It can call server functions
too.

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
- Arguments go **by position**: `save(id, title)`. A named argument in a handler's call is a compile error.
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

An exception other than `RpcError` is [logged](building-and-deploying.md#errors) on the server. While developing, put `app.rpc.configure(debug: true);` in the bootstrap file:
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

## A namespace for each file

Optional: `library`, above the imports. One per file.

```dart
// ui/components/card.lynd
library shop.ui.components;

LynNode Card(String title) {
  return (<b class="card">{title}</b>);
}
```

```dart
// ui/pages/index.lynd
library shop.ui.pages;

LynNode Index() {
  return (<main><Card title="Tea" /></main>);
}
```

Components and server functions are still found by name in the whole project, with nothing to import, so two files can't
both have a `Card`. The line is not copied to the generated Dart.

## Common mistakes

| What you see | Cause |
| --- | --- |
| `<Kid> stands in markup the browser renders again when the state changes, and only the server renders components` | See [What can't follow state](#what-cant-follow-state) |
| `twice() runs on the server, and this is computed in the browser when the state changes` | The same |
| `[Lyn] <Index> click handler failed: ReferenceError: twise is not defined` in the browser's console | A misspelled name. Names and types in handlers [aren't checked](browser-stdlib.md#names-and-types-in-handlers) |
| `A value of type 'List<dynamic>' can't be assigned to a variable of type 'List<Map<String, int>>'` | Give the state variable a type: `List<dynamic> rows = state([...])` |
| `state variable "x" is computed in the component body and also changed in an event handler` | [Change it in one place](#state-the-body-computes) |
| `Unknown component <X />` | Misspelled, or its file is outside `ui/` |
| A child component doesn't follow the parent's state | [Props are fixed](#props) |
