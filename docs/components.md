# Components, JSX & Reactivity (`.lynd`)

Every `.lynd` component is a Dart function returning `LynNode`:

```dart
LynNode Counter() {
  var count = state(0);
  final doubled = count * 2;
  return (
    <div>
      <button onClick={() { count = count + 1; }}>Count: {count} (2x = {doubled})</button>
    </div>
  );
}
```

## 0-Byte JavaScript on Static Pages
If a component has no `state()`, `context()`, `live()`, `call()`, or event handlers, `lyn-dart` emits **zero bytes** of JavaScript and skips runtime hydration tags altogether.

## Hooks
- `state(init)` / `state<T>(init)` — reactive island state serialized with `LynJson.encodeEmbedded`
- `context('key', defaultVal)` — shared state across components/layouts with server-side policy enforcement (`Context.serverOnly`, `Context.allow`, `Context.guard`, `Context.strict`)
- `live('channel', init)` or `live(listRows())` — real-time SSE/poll subscriptions with automatic DB read tracking
- `call('fnName')` or `final (data, status, error, loading, run, progress) = call('/api/upload')` — reactive async RPC/HTTP runner with upload progress

## Conditions: `if`

An `if` that reads state works the way it reads. Values assigned in its branches update in the browser, and so does the
markup the component returns from them:

```dart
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

This goes for `if`/`else if`/`else` with and without braces, `switch` statements and switch expressions that compare with
constants (`case 1 || 2:`, `> 3`, `when ...`, `_`), `?:`, `&&` and `||`, `+=` and the other combined assignments, `++`,
`return null;`, markup in a local, and `return open ? a : b;`. When state chooses the return, the browser renders it inside
a `<div style="display:contents">`, which adds no box to the layout.

`Page.title()`, `Page.head()` and `Page.redirect()` follow the same paths: after `if (open != null) return ...;` a title
applies only while that return doesn't.

### Branches for some visitors only

The server decides a condition that reads no state. The browser gets the answer, and the page carries nothing that only the
other branch reads:

```dart
LynNode Salaries({bool isAdmin = false}) {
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

A visitor who isn't an admin gets no `rows`. The same goes for values assigned in branches, for the part of a condition that
reads no state (`isAdmin && open`, also inside markup and handlers), for such a condition kept in a local and set in several
steps (`var show = open; show &= isAdmin;`), negated, or compared with `true`, `false` or `null`. A condition that reads no
state can call anything Dart can, because it never runs in the browser; in a handler, a call of a server function is a
request of its own.

A condition on state that is asked twice has one answer, also as its opposite: after `if (n > 0 && !isAdmin) return ...;`,
what `if (n > 0)` needs is sent to an admin only. A handler runs later, when the state may be another, so there only the
server's answers count.

What the page still has, so keep it in mind:

- **The code of every branch**, with the text written in it. Data belongs in variables, not in the markup of a branch.
- **State**, from its first value on, and `context()` and `live()` values: for everybody whose page shows the component.
- **Whole values** where code uses them as a whole: passed to a server function, put in state, spread with `...`, read with a
  key that isn't a constant. Otherwise a row or map is sent with only the fields that browser code reads.
- What both sides read of **conditions that exclude each other but are written differently** (`n > 3` and `n < 2`), and of tests
  the compiler can't see through, such as `role == other`. Test `isAdmin` itself.

The server decides once, when it renders the page, and then also the conditions that stand behind an `if` on state.

### What can't be followed

Each of these is a compile error at its line when browser code needs the value (`lynd check`, `lynd serve`, `lynd build`):

| Code | Instead |
| --- | --- |
| A local that state changes in a loop, a `try`, or by a method (`rows.add(x)`) | one expression (`where`, `fold`, a list with `if` and `for`), or `=` in if/else |
| A `return` in a loop or `try` that state decides | find the value first, return after the loop |
| A server function in a value or in markup that depends on state, or after a return that depends on state | call it before that `if`, or in a handler, and keep the result in state |
| `state()`, `context()`, `live()` or `call()` in an `if`, or after a return that depends on state | at the top of the component |
| State set in the body from state | compute another local |
| A component in markup that is rendered again in the browser | put it outside, for example in an element whose `hidden={...}` depends on state |
| Markup with state or handlers inside a component that has state itself | a component of its own |

The first two are fine when no state has a part in them.

## Dart in the Browser
Handlers, and everything that depends on state, run in the browser as JavaScript with the meaning they have in Dart: strings,
lists, maps, `switch`, collection `if`/`for`, spreads, cascades, records, `is`, integer division, `RegExp`, `int.parse` and
local functions, with or without named parameters. What can't (`DateTime.now()`, `Timer`, your classes, `hashCode`, switch
patterns that take a value apart) is a compile error. Two things are JavaScript's: a `double` from a row or JSON shows without
`.0`, because `5.0` and `5` are one number there, and a map has keys such as `'10'` first, in order of size.

## What the Page Gets
Server locals and props are sent only as far as browser code reads them: of maps, lists of maps and nested ones, the fields it
reads (`user['name']`, `get(u, 'email')`, `rows.map((r) => r['id'])`), and only to visitors who can get to that code (see
[Branches for some visitors only](#branches-for-some-visitors-only)). A `password_hash` that no browser code reads is never in
the page.

## Compile-Time Safety Checks
- Lowercase HTML event handlers (`onclick={...}`) are a compile-time error — always use camelCase (`onClick={...}`).
- `srcdoc={...}` is a compile-time error to prevent XSS iframe injection.
- Combining `html={...}` with child elements is a compile-time error.
