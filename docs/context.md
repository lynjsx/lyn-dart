# Shared Context

`context(key, initial)` is state that several components of a page share. It is used like `state()`:

```dart
// ui/components/shop.lynd
LynNode AddToCart(String sku) {
  List<dynamic> cart = context('cart', []);
  return (<button onClick={() { cart = [...cart, sku]; }}>Add</button>);
}

LynNode CartBadge() {
  List<dynamic> cart = context('cart', []);
  return (<span class="badge">Cart: {cart.length}</span>);
}
```

```dart
// ui/pages/index.lynd
LynNode Index() {
  return (<main><CartBadge /><AddToCart sku="green-tea" /><AddToCart sku="mug" /></main>);
}
```

A click on either button updates the badge. The components don't need to know each other; the key joins them. The key must be a string
literal.

The value lives as long as the page in the browser. Loading another page starts again with what the server renders, so save what must last
on the server, in the [session](auth-and-middleware.md#sessions) for example. (With `"navigation": "spa"` the value survives following
links, but see [Navigation](pages.md#navigation) first.)

Use it also when a child must follow its parent: props don't change after the page is rendered.

## Values from the server

The first component that names a key decides its value, unless the server has set it. A page can set it before its components render:

```dart
// ui/pages/cart.lynd
List<String> savedCart() => ['green-tea'];

LynNode Cart() {
  Context.set('cart', savedCart());
  return (<main><CartBadge /></main>);
}
```

`Context.set` during a request holds for that request only. In the bootstrap file it sets a value for every request: never put
something there that belongs to one user. `Context.get('cart', [])` reads a value in server code.

## Who may read a key

The value of `context()` is part of the page's source. For keys that server code keeps in `Context` and the browser must never get,
declare a rule in the bootstrap file:

```dart
Context.define('stripe_key', serverOnly: true);
Context.define('cart', defaultValue: [], allow: ['CartBadge', 'AddToCart']);
Context.define('admin_tools', guard: (component) => Auth.can('admin.access'));
```

| Option | Meaning |
| --- | --- |
| `defaultValue` | Used when nothing has set the key |
| `serverOnly: true` | Any component that asks for it with `context()` fails |
| `allow: [...]` | Only these components may use it |
| `guard: (component) => bool` | Asked each time |

A component that isn't allowed throws, and the page is a 500:
`Context "stripe_key" is serverOnly and cannot be exposed to browser component <Pay>.`

`Context.setStrict(true)` refuses every key that wasn't declared: `Context "x" is not declared (strict mode enabled) when accessed
by <Pay>.`

## Layers: zIndex

Three helpers give layers an order without scattered numbers. They give the same result on the server and in the browser:

| Layer | Value |
| --- | --- |
| `base` | 0 |
| `dropdown` | 1000 |
| `sticky` | 1100 |
| `overlay` | 1200 |
| `modal` | 1300 |
| `popover` | 1400 |
| `toast` | 1500 |
| `tooltip` | 1600 |

```dart
// ui/components/modal.lynd
LynNode Modal() {
  var open = state(false);
  return (
    <div>
      <button onClick={() { open = true; }}>Open</button>
      <div class="modal" hidden={!open} style={{'z-index': zIndex('modal')}}>
        <button onClick={() { open = false; }}>Close</button>
      </div>
    </div>
  );
}
```

`zIndex('modal', 5)` adds an offset. `zIndexNext('modal')` gives the next free number above the layer, for windows that open on top
of each other, and `zIndexRelease('modal', n)` gives it back. An unknown layer is 0.
