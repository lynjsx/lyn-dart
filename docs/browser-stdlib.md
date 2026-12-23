# Dart in the Browser

Event handlers, derived values and markup that changes are translated from Dart to JavaScript. What the translator takes means in the
browser what it means on the server: the tests of Lyn Dart run about two hundred expressions and handlers in both and compare the results.
What it can't translate is a compile error at its line, in `lynd check`, `lynd serve` and `lynd build`.

## What works

| | |
| --- | --- |
| Values | Text with `$name` and `${a + b}`, `'''…'''`, `r'\d'`; numbers; lists, maps and records; `[...rest]`, `[for (final x in xs) f(x)]`, `[if (a) b]` |
| Operators | `+ - * / ~/ % == != < > <= >= && \|\| ! ?? ?. ! & \| ^ << >> .. as is`, and `= += -= *= ~/= %= ??= ++ --` |
| Choices | `? :`, `if` and `else` with or without braces, `switch` as a statement and as an expression: constants, `1 \|\| 2`, `> 3`, `when`, `_` |
| Loops | `for`, `for … in`, `while`, `do … while`, `break`, `continue` |
| Errors | `try`, `catch`, `finally`, `throw`, `assert` |
| Variables | `var`, `final`, `const`, `late`, a type, or no value yet; `final (a, b) = …` |
| Functions | `(x) => …`, `(x) { … }`, functions inside a handler or the component, named parameters and defaults |
| Text | `length`, `isEmpty`, `toUpperCase`, `trim`, `contains`, `startsWith`, `endsWith`, `indexOf`, `split`, `substring`, `replaceAll`, `replaceFirst`, `padLeft`, `padRight`, `compareTo`, `codeUnitAt`, `s[0]`, `s * 2`, with `RegExp` too (`hasMatch`, `firstMatch`) |
| Numbers | `round`, `floor`, `ceil`, `abs`, `clamp`, `toInt`, `toDouble`, `toStringAsFixed`, `isEven`, `isOdd`; `int.parse`, `int.tryParse`, `double.parse`; `math.max` and other functions of `dart:math` |
| Lists | `first`, `last`, `reversed`, `map`, `where`, `expand`, `any`, `every`, `fold`, `reduce`, `firstWhere` (with `orElse`), `indexWhere`, `take`, `skip`, `sublist`, `takeWhile`, `join`, `toSet`, `contains`, `asMap`, `add`, `addAll`, `insert`, `remove`, `removeAt`, `removeWhere`, `clear`, `sort` |
| Maps | `keys`, `values`, `entries`, `length`, `containsKey`, `map`, `putIfAbsent`, `remove` |
| JSON | `jsonEncode`, `jsonDecode` |
| Of the browser | `window`, `document`, `setTimeout`, `setInterval`, `confirm`, `Date.now()`, and the event a handler gets |

## What is a compile error

| Dart | Instead |
| --- | --- |
| `DateTime.now()`, `DateTime.parse(…)` | Compute it on the server, or use `Date.now()` |
| `Timer(…)`, `Duration(…)` | `setTimeout(() { … }, 1000)` |
| An object of your classes | Maps and lists |
| `LynNode.raw(…)` | Markup, or `html={…}` on an element |
| `hashCode`, `replaceAllMapped`, `shuffle`, `whereType`, `toRadixString` and a few other methods: `.gcd() can't be used in the browser` | Another way, or a server function |
| A `switch` whose patterns take a value apart | Compare with constants |
| A server function in markup, or with named arguments | See [Components](components.md#what-cant-follow-state) |

## Names and types in handlers

The Dart compiler sees the component's body and the functions in it, and not the handlers in attributes. There, these aren't found before
the handler runs:

- a misspelled name (`ReferenceError: twise is not defined` in the browser's console)
- a value of the wrong type (`n = 'x'` for an `int n`)
- a method that doesn't exist (`rows.ad(1)`)
- `on FormatException catch (e)`: it catches every error, whatever type is named

Put longer code in a function of the component, and real work in server functions, where all this is checked.

## Helper functions

These are available in every `.lynd` file, on the server and in the browser. They accept `null`.

| Group | Functions |
| --- | --- |
| Values | `truthy(v)`, `str(v)`, `toInt(v)`, `toDouble(v)`, `eq(a, b)`, `ne(a, b)` (`eq(1, '1')` is true), `get(mapOrList, key, [fallback])`, `size(v)`, `len(v)`, `isEmpty(v)`, `isNotEmpty(v)` |
| Text | `upper`, `lower`, `trim`, `trimLeft`, `trimRight`, `padLeft(v, 3, '0')`, `padRight`, `contains(textOrList, x)`, `startsWith`, `endsWith`, `indexOf`, `replace(text, from, to)`, `substring(text, 1, 3)`, `split(text, ',')`, `join(list, ', ')`, `urlencode` |
| Lists | `map(xs, f)`, `filter(xs, f)`, `where(xs, f)`, `find(xs, f)`, `any(xs, [f])`, `every(xs, f)`, `count(xs, [f])`, `fold(xs, start, f)`, `sort(xs, [f])`, `sortBy(rows, 'name', [descending])`, `reverse(xs)`, `concat(xs, itemOrList)`, `without(xs, item)`, `slice(xs, from, [to])`, `unique(xs)`, `flatten(xs)`, `chunk(xs, 3)`, `range(1, 5)` (1 to 5, both included) |
| Maps | `dict('a', 1, 'b', 2)` (up to 10 pairs), `withKey(map, key, value)` (a copy with one key changed), `keys(map)`, `values(map)` |
| Numbers | `min(a, b)`, `max(a, b)`, `clamp(n, low, high)`, `sum(xs, [f])`, `abs(n)`, `round(n, [digits])`, `floor(n)`, `ceil(n)`, `intDiv(a, b)`, `ceilDiv(a, b)`, `formatNumber(1234.5)` (`1,234.50`; the second argument is the number of decimals), `fmt(n)` |
| Lyn | `navigate(url, …)`, `isAllowed('key')`, `fieldErrors(error)`, `zIndex`, `zIndexNext`, `zIndexRelease` |

On the server `min`, `max` and `clamp` return `num`, and `sum` and `round` return `double`. Wrap them where an `int` is needed:
`final int pages = toInt(max(1, n));`.

Only the helpers a page uses are sent to it.

## Your own functions

- A function **inside the component** works in handlers and in markup. It can read the state. Handlers may use one that calls a server
  function; markup can't.
- A **top-level** function is a server function to the browser. A handler may call it and waits for the answer.
- A **top-level variable or constant** can be read. The page gets its value, as it is when the page renders.

```dart
// ui/pages/filter.lynd
const kinds = ['all', 'tea', 'mug'];

LynNode Filter() {
  var kind = state('all');
  String label(String name) => name == 'all' ? 'Everything' : upper(name);

  return (
    <main>
      <p>{label(kind)}</p>
      {kinds.map((k) => <button class={k == kind ? 'on' : ''} onClick={() { kind = k; }}>{label(k)}</button>)}
    </main>
  );
}
```

## Small differences

- JavaScript has one kind of number: a whole `double` that came from a row or JSON shows without `.0`, and integers are exact up to 2^53.
  A server function whose rows may have larger ones (ids, for example) returns `LynJson.exact(rows)`: those are texts then, and an `int` parameter takes such a text.
- In a map, keys such as `'10'` come first, in order of size.
- `==` on lists and maps compares identity, as in Dart.
