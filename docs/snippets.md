# Snippets

Short recipes to copy. Each is a page you can put in `ui/pages/` and open.

## Counter

```dart
// ui/pages/counter.lynd
LynNode Counter() {
  var count = state(0);
  return (
    <main>
      <button onClick={() { count = count - 1; }}>−</button>
      <b>{count}</b>
      <button onClick={() { count = count + 1; }}>+</button>
    </main>
  );
}
```

## Form with errors per field

```dart
// ui/pages/contact.lynd
String sendMessage(Dict form) {
  final clean = validate(form, {'email': 'required|email', 'text': 'required|min:10|max:2000'});
  print('Message from ${clean['email']}');
  return 'Thank you';
}

LynNode Contact() {
  var email = state('');
  var text = state('');
  var errors = state(<String, String>{});
  var done = state('');

  return (
    <form onSubmit={(e) {
      e.preventDefault();
      errors = {};
      try {
        done = sendMessage({'email': email, 'text': text});
        text = '';
      } catch (err) {
        errors = fieldErrors(err);
        if (err.status != 422) { done = err.message; }
      }
    }}>
      <input value={email} onInput={(e) { email = e.target.value; }} placeholder="Email" />
      <small class="error">{get(errors, 'email')}</small>
      <textarea value={text} onInput={(e) { text = e.target.value; }}></textarea>
      <small class="error">{get(errors, 'text')}</small>
      <button>Send</button>
      <p>{done}</p>
    </form>
  );
}
```

## Filter a list while typing

```dart
// ui/pages/teas.lynd
LynNode Teas() {
  var query = state('');
  final teas = ['Assam', 'Darjeeling', 'Earl Grey', 'Sencha'];

  return (
    <main>
      <input type="search" value={query} onInput={(e) { query = e.target.value; }} placeholder="Filter" />
      <ul>
        {teas.where((t) => contains(lower(t), lower(trim(query)))).map((t) => <li key={t}>{t}</li>).toList()}
      </ul>
    </main>
  );
}
```

## Search on the server, after a pause

```dart
// ui/pages/find.lynd
List<String> findCities(String q) {
  const cities = ['Berlin', 'Bern', 'Lima', 'Lisbon', 'London'];
  return cities.where((c) => c.toLowerCase().startsWith(q.toLowerCase())).take(10).toList();
}

LynNode Find() {
  var q = state('');
  final (cities, _, _, loading, search, _) = call((text) { return findCities(text); }, lazy: true);

  return (
    <main>
      <input value={q} onInput={(e) {
        q = e.target.value;
        clearTimeout(window.findTimer);
        window.findTimer = setTimeout(() { search(q); }, 300);
      }} />
      <p>{loading ? 'Searching' : ''}</p>
      <ul>{map(cities, (c) => <li key={c}>{c}</li>)}</ul>
    </main>
  );
}
```

`call()` keeps the answer to the last search only, even if an older one arrives later.

## Dialog

```dart
// ui/pages/remove.lynd
LynNode Remove() {
  var open = state(false);
  var removed = state(false);

  return (
    <main>
      <button onClick={() { open = true; }}>Delete account</button>
      {open ? (
        <div class="overlay" style={{'z-index': zIndex('modal')}} onClick={() { open = false; }}>
          <div role="dialog" aria-modal="true" onClick={(e) { e.stopPropagation(); }}>
            <p>Are you sure?</p>
            <button onClick={() { removed = true; open = false; }}>Delete</button>
            <button onClick={() { open = false; }}>Cancel</button>
          </div>
        </div>
      ) : null}
      <p>{removed ? 'Deleted' : ''}</p>
    </main>
  );
}
```

For a plain question, `if (confirm('Are you sure?')) { … }` in a handler is enough.

## Tabs that stay in the URL

```dart
// ui/pages/info.lynd
LynNode Info([String tab = 'about']) {
  var current = state(tab);
  final tabs = ['about', 'price', 'reviews'];
  return (
    <main>
      <nav>
        {tabs.map((t) {
          final on = t == current;
          return <button key={t} class={on ? 'on' : ''} onClick={() {
            current = t;
            navigate('?tab=' + t, shallow: true, replace: true);
          }}>{t}</button>;
        }).toList()}
      </nav>
      <section hidden={current != 'about'}>About us</section>
      <section hidden={current != 'price'}>Prices</section>
      <section hidden={current != 'reviews'}>Reviews</section>
    </main>
  );
}
```

Components can stand in the sections, because the sections are always on the page.

## Remember a choice in the browser

```dart
// ui/pages/theme.lynd
LynNode Theme() {
  var theme = state('light');
  return (
    <div class={'page ' + theme} onMount={() { theme = window.localStorage.getItem('theme') ?? 'light'; }}>
      <button onClick={() {
        theme = theme == 'light' ? 'dark' : 'light';
        window.localStorage.setItem('theme', theme);
      }}>{theme == 'light' ? 'Dark' : 'Light'}</button>
    </div>
  );
}
```

## More rows on demand

```dart
// ui/pages/log.lynd
List<Dict> logRows(int after) => [for (var i = after + 1; i <= after + 20 && i <= 50; i++) {'id': i, 'text': 'Entry $i'}];

LynNode Log() {
  List<dynamic> rows = state(logRows(0));
  var more = state(true);
  return (
    <main>
      <ul>{rows.map((r) => <li key={r['id']}>{r['text']}</li>).toList()}</ul>
      <button hidden={!more} onClick={() {
        final next = logRows(rows[rows.length - 1]['id']);
        rows = [...rows, ...next];
        more = next.length == 20;
      }}>More</button>
    </main>
  );
}
```

## Keyboard shortcut

```dart
// ui/pages/keys.lynd
LynNode Keys() {
  var hits = state(0);
  return (
    <main onMount={() {
      final press = (e) { if (e.key == '/') { hits = hits + 1; } };
      document.addEventListener('keydown', press);
      return () { document.removeEventListener('keydown', press); };
    }}>
      <p>Pressed: <b>{hits}</b></p>
    </main>
  );
}
```

## A function for some users only

```dart
// ui/pages/articles.lynd
@Auth()
@RateLimit(max: 20, perSeconds: 60)
void publishArticle(int id) {
  if (!isAllowed('articles.publish')) throw RpcError('You may not publish', 403);
  print('Published $id');
}

LynNode Articles() {
  var message = state('');
  return (
    <main>
      <button permission="articles.publish" onClick={() {
        try {
          publishArticle(1);
          message = 'Published';
        } catch (err) {
          message = err.status == 401 ? 'Please sign in' : err.message;
        }
      }}>Publish</button>
      <p>{message}</p>
    </main>
  );
}
```

## JSON endpoint and CSV download

```dart
// ui/api/report.lynd
List<Dict> sales() => [{'month': 'May', 'total': 120}, {'month': 'June', 'total': 140}];

@Route('/api/sales')
Dict salesJson() => {'rows': sales()};

@Route('/sales.csv')
LynResponse salesCsv() => LynResponse.text(
      'month,total\n${sales().map((r) => '${r['month']},${r['total']}').join('\n')}\n',
      headers: {'Content-Type': 'text/csv; charset=utf-8', 'Content-Disposition': 'attachment; filename="sales.csv"'},
    );
```

## Elsewhere in the guides

- [Sign-in page](auth-and-middleware.md#signing-in)
- [Upload with progress](uploads-and-storage.md#progress)
- [List that updates for everyone](live.md)
- [Background job with a progress bar](queue-and-schedule.md#background-jobs)
- [Drag and drop](components.md#drag-and-drop)
- [Logging requests](auth-and-middleware.md#middleware)
