# Dart in the Browser

Event handlers, derived values and markup that changes are translated from Dart to JavaScript. The translator knows a part of Dart.
This page lists that part, and what to write instead of the rest.

**What it doesn't know isn't reported.** `lynd check` passes, and the page's script fails in the browser. Look at the browser's
console after changing a handler, and keep real work in server functions.

## When a page stops reacting

| Console | Meaning |
| --- | --- |
| `Uncaught SyntaxError: …` | Some code on the page couldn't be translated. No component of the page works |
| `[Lyn] <Cart> click handler failed: TypeError: s.rows.removeAt is not a function` | The code runs, but uses a method JavaScript doesn't have |
| `[Lyn] <Cart> rendering block 0 failed: ReferenceError: kinds is not defined` | Markup reads a top-level variable. Only the component's own variables are sent |

View the page's source to see the result: the script near the end has one `__lyn.register("Cart", …)` per component.

## Expressions that work

| Dart | Notes |
| --- | --- |
| `+ - * /`, `%`, `~/`, `== != < > <= >=`, `&& \|\| !` | `%` of a negative number keeps its sign: `-7 % 3` is `-1` in the browser and `2` on the server |
| `a ?? b`, `a?.b`, `a ??= b`, `x++`, `x += 1`, `-= *= /=` | |
| `c ? a : b` | |
| `'Hi $name, ${a + b}'`, `'''…'''`, `r'\d'` | |
| `[a, ...rest]`, `{'k': v, ...map}` | `[for …]` and `[if …]` don't work |
| `rows[0]`, `row['name']`, `row['name'] = x`, `rows[0]['name'] = x` | A missing key or index gives `null` |
| `x as int`, `x!` | Ignored |
| `(x) => …`, `(x) { … }` | Don't call a parameter `s` or `p`: it hides the component's state and props |

### Methods and properties

| On | Works |
| --- | --- |
| Strings | `length`, `isEmpty`, `isNotEmpty`, `toUpperCase`, `toLowerCase`, `trim`, `contains`, `startsWith`, `endsWith`, `indexOf`, `split`, `substring`, `replaceAll`, `padLeft`, `padRight`, `s[0]` |
| Numbers | `toString`, `toStringAsFixed` |
| Lists | `length`, `isEmpty`, `isNotEmpty`, `map`, `where`, `every`, `contains`, `indexOf`, `join`, `reduce`, `forEach`, `toList`, `add`, `remove` |
| Maps | `m['key']`, `isEmpty`, `isNotEmpty`, `containsKey` |
| Functions | `int.parse`, `double.parse` (give `0` for text that isn't a number), `Uri.encodeComponent` |

### And instead of

| This fails in the browser | Write |
| --- | --- |
| `[for (final x in xs) f(x)]` | `xs.map((x) => f(x)).toList()` |
| `xs.first`, `xs.last` | `xs[0]`, `xs[xs.length - 1]` |
| `xs.any(f)` | `any(xs, f)` |
| `xs.firstWhere(f)` | `find(xs, f)` (gives `null` when there is none) |
| `xs.fold(0, f)` | `fold(xs, 0, f)` |
| `xs.take(3)`, `xs.skip(3)`, `xs.sublist(1, 3)` | `slice(xs, 0, 3)`, `slice(xs, 3)`, `slice(xs, 1, 3)` |
| `xs.reversed` | `reverse(xs)` |
| `xs.toSet()` | `unique(xs)` |
| `xs.expand(f)` | `flatten(map(xs, f))` |
| `xs.removeAt(i)`, `xs.insert(0, x)`, `xs.clear()`, `xs.addAll(ys)` | `xs = without(xs, xs[i])`, `xs = [x, ...xs]`, `xs = []`, `xs = [...xs, ...ys]` |
| `xs.sort()` | `xs = sort(xs, (a, b) => a - b)`. (`sort()` alone compares as text) |
| `m.keys`, `m.values`, `m.length`, `m.remove(k)` | `keys(m)`, `values(m)`, `size(m)`, build a new map |
| `n.round()`, `n.abs()`, `n.clamp(0, 5)`, `n.toDouble()` | `round(n)`, `abs(n)`, `clamp(n, 0, 5)`, `toDouble(n)` |
| `n.isEven` | `n % 2 == 0` |
| `s * 2`, `s.replaceFirst`, `s.contains(RegExp(…))`, `s.compareTo(t)` | A server function |
| `x is String` | Keep the kind in the data |
| A chain with a line break before a dot (`xs.where(f)`, next line `.map(g)`) | Keep the dots on one line, or use a variable for each step |
| `'a' 'b'` | `'a' + 'b'` |
| `items..add(x)` | Two statements |
| `DateTime.now()`, `Timer(…)`, `jsonEncode(…)` | In a handler: `window.Date.now()`, `setTimeout(() { … }, 1000)`, `window.JSON.stringify(…)` |
| `switch` (both forms) | `if` / `else if`, or `? :` |

## Statements that work

| Works | Doesn't |
| --- | --- |
| `final x = …`, `var x = …`, `int x = …`, `String? x = …` | `const x = …`, `late`, a variable without a value (`String? x;`), `final (a, b) = …` |
| `if (…) { … } else if (…) { … } else { … }` | `if (…) a; else b;` without braces |
| `for (final x in xs) { … }`, `for (var i = 0; i < 3; i++) { … }`, `while (…) { … }`, `break`, `continue` | `do … while`, `switch` |
| `try { … } catch (e) { … } finally { … }`, `throw '…'` | `on X catch (e)` catches everything |
| `return` | |
| `final f = (int a) => a + 1;` | `int f(int a) { … }` inside a handler |
| `row['n'] = row['n'] + 1` | `row['n'] += 1`, `n %= 2`, `n ~/= 2` |
| `// comment` | `/* comment */` |

A function at the top level of the component (next to `state()`) works with the usual syntax: `void clear() { … }`. Give its parameters
other names than the variables you pass: calling `label(x)` fails when the parameter is also called `x`.

## Helper functions

These are available in every `.lynd` file, on the server and in the browser. They accept `null`.

| Group | Functions |
| --- | --- |
| Values | `truthy(v)`, `str(v)`, `toInt(v)`, `toDouble(v)`, `eq(a, b)`, `ne(a, b)` (`eq(1, '1')` is true), `get(mapOrList, key, [fallback])`, `size(v)`, `len(v)`, `isEmpty(v)`, `isNotEmpty(v)` |
| Text | `upper`, `lower`, `trim`, `trimLeft`, `trimRight`, `padLeft(v, 3, '0')`, `padRight`, `contains(textOrList, x)`, `startsWith`, `endsWith`, `indexOf`, `replace(text, from, to)`, `substring(text, 1, 3)`, `split(text, ',')`, `join(list, ', ')`, `urlencode` |
| Lists | `map(xs, f)`, `filter(xs, f)`, `where(xs, f)`, `find(xs, f)`, `any(xs, [f])`, `every(xs, f)`, `count(xs, [f])`, `fold(xs, start, f)`, `sort(xs, [f])`, `sortBy(rows, 'name', [descending])`, `reverse(xs)`, `concat(xs, itemOrList)`, `without(xs, item)`, `slice(xs, from, [to])`, `unique(xs)`, `flatten(xs)`, `chunk(xs, 3)`, `range(1, 5)` (1 to 5, both included) |
| Maps | `dict('a', 1, 'b', 2)` (up to 10 pairs), `withKey(map, key, value)` (a copy with one key changed), `keys(map)`, `values(map)` |
| Numbers | `min(a, b)`, `max(a, b)`, `clamp(n, low, high)`, `sum(xs, [f])`, `abs(n)`, `round(n, [digits])`, `floor(n)`, `ceil(n)`, `intDiv(a, b)`, `ceilDiv(a, b)`, `formatNumber(1234.5)` (`1,234.50`; the second argument is the number of decimals) |
| Lyn | `navigate(url, …)`, `isAllowed('key')`, `fieldErrors(error)`, `zIndex`, `zIndexNext`, `zIndexRelease` |

On the server `min`, `max` and `clamp` return `num`, and `sum` and `round` return `double`. Wrap them where an `int` is needed:
`final int pages = toInt(max(1, n));`.

`fmt(n)` exists on the server only, although it is listed as a browser helper: markup that changes can't use it.

Only the helpers a page uses are sent to it.

## Your own functions

- A function **inside the component** works in handlers and in markup. It can read the state.
- A **top-level** function is a server function to the browser. A handler may call it and waits for the answer. Markup that changes
  can't call it, and neither can a function inside the component.
- A **top-level variable or constant** doesn't reach the browser. Copy it into the component first:

```dart
// ui/pages/filter.lynd
const kinds = ['all', 'tea', 'mug'];

LynNode Filter() {
  var kind = state('all');
  final list = kinds;
  String label(String name) => name == 'all' ? 'Everything' : upper(name);

  return (
    <main>
      <p>{label(kind)}</p>
      {list.map((k) {
        final on = k == kind;
        return <button class={on ? 'on' : ''} onClick={() { kind = k; }}>{label(k)}</button>;
      }).toList()}
    </main>
  );
}
```

## Types are only checked on the server

The Dart compiler sees the component's body and the functions in it, and not the handlers in attributes. A misspelled name in a handler
shows up as a `ReferenceError` when it runs.

## Other differences

- Whole `double`s lose their `.0`: `'${2.5 * 2}'` is `5` in the browser and `5.0` on the server. Use `toStringAsFixed`.
- Numbers are exact up to 2^53.
- `==` on lists and maps compares identity, as in Dart.
- `urlencode(' ')` is `%20` in the browser and `+` on the server; both are read the same way in a query string.
