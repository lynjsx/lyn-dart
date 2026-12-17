# Pages, Layouts and Navigation

A file in `ui/pages` is a page. Its place and name give the URL:

```dart
// ui/pages/about.lynd
LynNode About() {
  Page.title('About us');
  return (<main><h1>About us</h1></main>);
}
```

| File | URL |
| --- | --- |
| `ui/pages/index.lynd` | `/` |
| `ui/pages/about.lynd` | `/about` |
| `ui/pages/blog/index.lynd` | `/blog` |
| `ui/pages/blog/[slug].lynd` | `/blog/:slug` (any one segment) |
| `ui/pages/order_history.lynd` | `/order_history` |
| `ui/pages/docs/[...path].lynd` | everything below `/docs/`, such as `/docs/a/b` |
| `ui/pages/layout.lynd` | the [layout](#layouts) of the folder |
| `ui/pages/not_found.lynd` (or `notfound`, `404`) | the [404 page](#not-found) |

The name is used in small letters: `OrderHistory.lynd` is `/orderhistory`. Underscores stay. URLs are matched exactly, so
`/About` is a 404. `/about/` and `//about` redirect to `/about` (308).

When a file has several components, the page is the one named like the file (`BlogIndex` doesn't count for `index.lynd`, `Index`
does), or else the **first one in the file**. `lynd list` shows what each URL leads to:

```text
Pages (3):
  /                            -> Index
  /about                       -> About
  /blog/[slug]                 -> BlogPost
```

## Choosing the URL yourself

`@Route` on a component sets its URL, in any folder:

```dart
// ui/pages/products.lynd
@Route('/products/{sku}')
LynNode Product(String sku, [String tab = 'info']) {
  return (<main><h1>{sku}</h1><p>Tab: {tab}</p></main>);
}

@Route('/files/{...path}')
LynNode Files(String path) {
  return (<p>{path}</p>);
}
```

`{name}` matches one segment, `{...name}` the rest of the path. Fixed URLs win over ones with parameters.

## Parameters

Segments and the query string fill the component's parameters by name. `/products/mug?tab=price` calls `Product` with
`sku: 'mug'` and `tab: 'price'`.

- A path value wins over a query value of the same name.
- **Every parameter can be set from the query string.** Never use one to decide what a visitor may see; ask `Auth` instead.
- Text is converted to the parameter's type: `?page=2` gives an `int page` of `2`, and `?tag=a&tag=b` a `List<String> tag` of both. What
  doesn't fit is an error: `/orders/abc` is the 404 page, and `?page=abc` a 400 (`Argument "page" must be int`). `?page=` is as good as
  none. Markup and maps can't come from the URL.
- A number that fits may still name nothing. Check it:

```dart
// ui/pages/orders.lynd
const orders = {1: 'Green tea', 2: 'Mug'};

@Route('/orders/{id}')
LynNode Order(int id) {
  final item = orders[id];
  if (item == null) Page.notFound();
  Page.title('Order $id');
  return (<main><h1>Order {id}</h1><p>{item}</p></main>);
}
```

Values that aren't parameters can be read with `Page.query('q')`, `Page.query('q', 'default')` and `Page.param('id')`. They are
strings, and `''` when missing.

## The Page functions

| Call | Does |
| --- | --- |
| `Page.title('Orders')` | Sets `<title>`. Follows state when the text uses it |
| `Page.head('<link rel="icon" href="/icon.svg">')` | Adds HTML to `<head>`, as it is. Follows state too |
| `Page.meta('description', 'Our teas')` | Adds a `<meta>` tag (escaped). Server only |
| `Page.stylesheet('/app.css')`, `Page.script('/chart.js')` | Add a stylesheet or a deferred script |
| `Page.status(410)` | Sets the HTTP status |
| `Page.header('Cache-Control', 'no-store')` | Sets a response header |
| `Page.redirect('/login')` | Stops rendering and redirects (302; `status: 301` for another) |
| `Page.notFound()` | Stops rendering and shows the 404 page |
| `Page.path` | The current path, such as `/orders/1`. Follows navigation in the browser |

`Page.redirect` goes to a path of the app (`/…`, `?…` or `#…`). Anything else throws, so a `?next=` from a link can't send users
away: `External redirect blocked: "https://example.com". Pass external: true when redirecting off-site.`

Escape what you put in `Page.head`: `Page.head('<meta name="robots" content="${Html.escape(value)}">')`.

`Page.title` with state:

```dart
// ui/pages/inbox.lynd
LynNode Inbox() {
  var unread = state(3);
  Page.title('Inbox ($unread)');
  return (<button onClick={() { unread = max(0, unread - 1); }}>Read one</button>);
}
```

## Layouts

`layout.lynd` in a folder wraps every page in that folder and the folders below. It gets the page as `children`:

```dart
// ui/pages/layout.lynd
LynNode Layout(LynNode children) {
  Page.stylesheet('/app.css');
  if (Page.title().isEmpty) Page.title('Tea shop');
  var open = state(false);

  return (
    <div class="site">
      <nav>
        <button onClick={() { open = !open; }}>{open ? 'Close' : 'Menu'}</button>
        <a href="/">Home</a>
        <a href="/about">About</a>
      </nav>
      <main>{children}</main>
    </div>
  );
}
```

Layouts nest: a page in `ui/pages/blog/` gets the one of `ui/pages/blog/` inside the one of `ui/pages/`.

The page is rendered before its layouts. A plain `Page.title('Tea shop')` in a layout therefore replaces the title of every page: set
it only when there is none, as above, or use `title` in `lyn.json`.

## Not found

`not_found.lynd` in `ui/pages` is shown with status 404 for an unknown URL and after `Page.notFound()`:

```dart
// ui/pages/not_found.lynd
LynNode NotFound() {
  Page.title('Not found');
  return (<main><h1>Nothing here</h1><p>There is no page at {Page.path}</p></main>);
}
```

Without one the answer is the text `Not Found`.

## Navigation

Links are plain links: `<a href="/about">`. What a click does depends on `navigation` in `lyn.json`:

| Value | A click on a link within the app |
| --- | --- |
| `"ssr"` | Loads the page, as on any website |
| `"spa"` (the default) | Fetches the page and swaps what is inside the innermost layout both pages share |

**Use `"ssr"` in 0.8.1.** With `"spa"`, a page reached through a link starts without its state: the new page's `state()`, `live()` and
props don't arrive in the browser. A counter that should start at 1 shows `NaN`, a live list stays as it was, and some buttons do nothing
(`the "blocks" runtime module is not on the page`). A reload repairs the page. `"spa"` is safe only when every page you link to is static;
the layout may be interactive, and it keeps its state while the pages change.

With `"ssr"` a page without interactive parts has no `<script>` at all in production. With `"spa"` every page loads two small ones.

From a handler:

```dart
// ui/pages/go.lynd
LynNode Go() {
  var tab = state('info');
  return (
    <main>
      <button onClick={() { navigate('/about'); }}>Go</button>
      <button onClick={() { navigate('/about', replace: true); }}>Go, without a history entry</button>
      <button onClick={() { tab = 'price'; navigate('?tab=price', shallow: true); }}>Only change the URL</button>
      <p>{tab}</p>
    </main>
  );
}
```

| Option | Meaning |
| --- | --- |
| `replace: true` | Replace the history entry instead of adding one |
| `shallow: true` | Change the URL without loading anything. `title: 'New title'` sets the title as well |
| `reload: true` | Load the page in full, also with `"spa"`. Use it after signing in or out, so layouts render again |

`navigate` stays on the site. With `"spa"` there is more to know:

- A link is fetched ahead when the pointer rests on it. Put `data-no-prefetch` on a link that changes something when followed, or
  better, make it a button. Links to `/logout` and the like are never fetched ahead.
- `data-reload` on a link makes it a normal page load. So do `target`, `download` and `rel="external"`.
- The link to the current page gets `aria-current="page"`, and `<html>` has `data-lyn-loading` while a page is on its way.
- `document` gets the events `lyn:navigate` before (`preventDefault()` stops it) and `lyn:navigated` after a navigation.

## Errors

An exception while a page renders is a 500. `lynd serve` shows a page with the message and the stack trace; its lines are those of
the generated file in `.lyn-cache/gen`, whose code is nearly the same as yours. In production visitors see
`500 Internal Server Error` and nothing else. Nothing is logged, so add a
[middleware](auth-and-middleware.md#middleware) that does.

## Common mistakes

| What you see | Cause |
| --- | --- |
| The wrong component is the page | It isn't the first in the file, nor named like it. Check `lynd list` |
| Every page has the same title | The layout calls `Page.title` without looking. See [Layouts](#layouts) |
| `NaN`, or buttons that do nothing until a reload | The page was reached through a link with `"navigation": "spa"`. See [Navigation](#navigation) |
| The menu still shows the old user after signing in | With `"spa"`, the layout isn't rendered again. Use `navigate('/', reload: true)` |
| `Open redirect blocked: "//evil.example"` | The target came from the request. That is the protection working |
