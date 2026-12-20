/// Bodies for [FlowApp]: every way to write a condition. VIEW<x>VIEW is markup with x and the buttons.
library;

const _end = r'return VIEW<{label}>VIEW;';

const _buttons = '<button id="inc" onClick={() { n = (n + 1) % 3; }}>inc</button><button id="tog" onClick={() { m = !m; }}>tog</button>';

const flowCases = <String, String>{
  // Values
  'Assigned': "String label = 'zero'; if (n > 0) { label = 'some'; } $_end",
  'IfElse': "String label; if (n > 1) { label = 'two'; } else if (n == 1) label = 'one'; else { label = 'zero \$m'; } $_end",
  'Nested': "var label = 'a'; if (m) { if (n > 0) { label = 'b'; } else { label += '!'; } label = label + '?'; } $_end",
  'Steps': "var label = '<'; if (n > 0) label += other; if (m) { label += 'm'; } label = '\$label>'; $_end",
  'Counted': "var k = 0; if (n > 0) k++; if (m) { k += 10; } k--; final label = k * 2; $_end",
  'Markup': "var label = <b>none</b>; if (n > 0) { label = <i>{n} of {rows.length}</i>; } $_end",
  'StaticMarkup': "final button = <button id=\"x\" onClick={() { n = 2; }}>set</button>; final label = <b>{other}{button}</b>; $_end",
  'Ternaries': "final label = m ? (n > 0 ? 'x\$n' : other) : n == 0 ? null : 'z'; $_end",
  'SwitchStatement': "var label = ''; switch (n) { case 0: label = 'zero'; break; case 1 || 5: label = m ? 'one m' : 'one'; default: label = other; } $_end",
  'SwitchExpression': "final label = switch (n) { 0 => 'zero', > 0 && < 2 when m => 'one m', 1 => 'one', _ => other }; $_end",
  'SwitchMarkup': "return VIEW<{switch (n) { 0 => <b>zero</b>, 1 => <i>one</i>, _ => null }}>VIEW;",
  'TextAfterValue': "return VIEW<{n} items, {m ? 'on' : 'off'} now, {rows.length} rows>VIEW;",
  'StaticLoop': "var sum = 0; for (final r in rows) { sum += r as int; } final label = n > 0 ? sum : 0; $_end",
  'Handler': "var label = 'a'; if (n > 0) { label = 'b'; } var got = state('-'); "
      "return <section><button id=\"inc\" onClick={() { n = (n + 1) % 3; got = label; }}>inc</button>"
      "<button id=\"tog\" onClick={() { m = !m; }}>tog</button><p>{label}</p></section>;",
  'Function': "String word(int k) { if (k == 0) return 'none'; return k > 1 ? 'many' : 'one'; } final label = word(n) + word(m ? 2 : 0); $_end",

  // state() variables that the body computes
  'StateIfElse': "String label = state('zero'); if (n > 1) { label = 'two'; } else if (n == 1) label = 'one'; else { label = 'zero \$m'; } $_end",
  'StateOnServer': "var label = state('guest'); if (admin) { label = 'admin'; } $_end",
  'StateChain': "int twice = state(0); twice = n * 2; twice += 1; String label = state('-'); if (twice > 2) label = 'over \$twice'; $_end",
  'StateTyped': "var half = state<double>(1); if (n > 0) half = n / 2; final word = state<String>(); if (m) word = 'm'; final label = '\$half \$word'; $_end",
  'StateSwitch': "var label = state(''); switch (n) { case 0: label = 'zero'; case 1: label = m ? 'one m' : 'one'; default: label = other; } $_end",
  'StateLoop': "int sum = state(0); for (final r in rows) { sum += r as int; } final label = n > 0 ? sum : 0; $_end",
  'StateSecret': "String label = state('no'); if (admin) { label = secret; } return VIEW<{n > 0 ? label : '-'}>VIEW;",
  'StateAfterReturn': "var label = state('few'); if (n > 1) return VIEW<many>VIEW; if (!admin) return VIEW<{label}>VIEW; label = '\$secret \$n'; $_end",

  // Returns
  'EarlyReturn': "if (n > 1) return VIEW<many>VIEW; return VIEW<{n}>VIEW;",
  'BothReturn': "if (m) { return VIEW<on {n}>VIEW; } else { return VIEW<off <b>{n}</b>>VIEW; }",
  'NestedReturns': "if (m) { if (n == 0) return VIEW<a>VIEW; if (n == 1) { return VIEW<b>VIEW; } } final late = n * 10; return VIEW<c {late}>VIEW;",
  'ReturnTernary': "return n > 0 ? VIEW<some>VIEW : VIEW<none>VIEW;",
  'ReturnSwitch': "switch (n) { case 0: return VIEW<zero>VIEW; case 1: return VIEW<one>VIEW; default: return VIEW<more {m}>VIEW; }",
  'ReturnSwitchExpression': "return switch (n) { 0 => VIEW<zero>VIEW, _ => VIEW<{other}>VIEW };",
  'ReturnLocal': "final body = VIEW<{n} {m}>VIEW; return body;",
  'StaticReturns': "if (admin) return VIEW<admin {n}>VIEW; if (rows.isEmpty) return VIEW<empty>VIEW; return VIEW<guest {m}>VIEW;",
  'StaticTernary': "return admin ? VIEW<admin {n}>VIEW : VIEW<guest {m}>VIEW;",
  'ReturnInLoop': "for (final r in rows) { if (r == 2) return VIEW<found {r} {n}>VIEW; } return VIEW<none>VIEW;",
  'Fragment': "if (n == 1) return (<><button id=\"inc\" onClick={() { n = 2; }}>x</button><button id=\"tog\" onClick={() { m = !m; }}>y</button>one</>); return VIEW<{n}>VIEW;",

  // The page
  'Title': "Page.title('none'); if (n > 0) { Page.title('n is \$n'); } return VIEW<x>VIEW;",
  'TitleAfterReturn': "Page.title('first'); if (n > 1) return VIEW<many>VIEW; Page.title('then \$n'); return VIEW<few>VIEW;",
  'TitleGuarded': "if (!admin) return VIEW<denied {n}>VIEW; Page.title('for \$secret \$n'); return VIEW<{secret}>VIEW;",
  'TitleComputed': "Page.title(rows.map((r) => 'r\$r').join()); if (n > 0) Page.title('n'); return VIEW<x>VIEW;",

  // What only some may see
  'Inline': "return VIEW<{admin && n > 0 ? secret : 'no'}>VIEW;",
  'InlineOther': "return VIEW<{n > 0 && admin ? secret : 'no'}>VIEW;",
  'InlineOr': "return VIEW<{!admin || n == 0 ? 'no' : secret}>VIEW;",
  'InlineMarkup': "return VIEW<{n > 0 ? (admin ? <b>{secret}</b> : <i>{other}</i>) : null}>VIEW;",
  'InlineAnd': "return VIEW<{[if (admin && n > 0) secret, if (m) 'm'].join(',')}>VIEW;",
  'Compared': "final code = admin ? secret : 'x'; return VIEW<{n > 0 && admin && code == secret ? 'same' : 'no'}>VIEW;",
  'Denied': "if (!admin) return VIEW<denied>VIEW; if (n > 0) return VIEW<{secret}>VIEW; return VIEW<open>VIEW;",
  'DeniedLater': "if (n > 0 && !admin) return VIEW<denied>VIEW; if (n > 0) return VIEW<{secret}>VIEW; return VIEW<closed>VIEW;",
  'DeniedElse': "if (n > 0 && !admin) { return VIEW<denied>VIEW; } else if (n > 0) { return VIEW<{secret}>VIEW; } return VIEW<closed>VIEW;",
  'AskedTwice': "var label = 'no'; if (n > 0 && !admin) { label = 'denied'; } else if (n > 0) { label = secret; } $_end",
  'AskedTwiceOtherwise': "var label = 'no'; if (n > 0) { if (!admin) { return VIEW<denied>VIEW; } } if (0 < n) { label = secret; } $_end",
  'Opposite': "if (n == 0 || admin) { } else { return VIEW<denied>VIEW; } return VIEW<{n != 0 ? secret : 'zero'}>VIEW;",
  'MixedReturn': "if (admin && n > 0) return VIEW<{secret}>VIEW; return VIEW<{other}>VIEW;",
  'StaticValue': "var label = 'no'; if (admin) { label = secret; } return VIEW<{n > 0 ? label : '-'}>VIEW;",

  // A condition in a local
  'Flag': "final show = admin && n > 0; if (show) return VIEW<{secret}>VIEW; return VIEW<no>VIEW;",
  'FlagNot': "final hide = !admin || n == 0; if (!hide) return VIEW<{secret}>VIEW; return VIEW<no>VIEW;",
  'FlagNotBoth': "if (!(!admin || n == 0)) return VIEW<{secret}>VIEW; return VIEW<no>VIEW;",
  'FlagOfFlag': "final a = admin; final b = a && m; final show = b && n > 0; return VIEW<{show ? secret : 'no'}>VIEW;",
  'FlagAssigned': "var show = false; if (admin) { show = n > 0; } var label = 'no'; if (show) { label = secret; } $_end",
  'FlagElse': "bool show; if (admin) { show = n > 0; } else { show = false; } var label = 'no'; if (show) { label = secret; } $_end",
  'FlagReset': "var show = n > 0; if (!admin) { show = false; } var label = 'no'; if (show) { label = secret; } $_end",
  'FlagSteps': "var show = n > 0; show = show && admin; var label = 'no'; if (show) { label = secret; } $_end",
  'FlagAndAssign': "var show = n > 0; show &= admin; var label = 'no'; if (show) { label = secret; } $_end",
  'FlagHide': "var hide = false; if (!admin) { hide = true; } else if (n == 0) { hide = true; } var label = 'no'; if (!hide) { label = secret; } $_end",
  'FlagEarly': "var show = n > 0; if (!admin) { show = false; } if (!show) { return VIEW<{n}>VIEW; } final label = secret; $_end",
  'FlagTernary': "final show = admin ? n > 0 : false; final label = show ? secret : 'no'; $_end",
  'FlagSwitch': "final show = switch (admin) { true => n > 0, _ => false }; final label = show ? secret : 'no'; $_end",
  'FlagIsTrue': "final show = admin && n > 0; return VIEW<{show == true ? secret : 'no'}>VIEW;",
  'FlagIsTrueSwapped': "final show = admin && n > 0; return VIEW<{true == show ? secret : 'no'}>VIEW;",
  'FlagIsNotFalse': "final show = admin && n > 0; return VIEW<{show != false ? secret : 'no'}>VIEW;",
  'FlagIsFalse': "final show = admin && n > 0; if (show == false) return VIEW<no>VIEW; return VIEW<{secret}>VIEW;",
  'FlagNull': "bool? show; if (admin) { show = n > 0; } return VIEW<{show == null ? 'none' : show ? secret : 'no'}>VIEW;",
  'FlagOrElse': "bool? show; if (admin) { show = n > 0; } return VIEW<{show ?? false ? secret : 'no'}>VIEW;",
  'FlagNotNull': "String? label; if (admin && m) label = secret; return VIEW<{label != null ? label : 'no'}>VIEW;",
  'StateIsTrue': "if (m == true && !admin) return VIEW<denied>VIEW; return VIEW<{m ? secret : 'no'}>VIEW;",
  'Role': "final role = admin ? (n > 0 ? 'boss' : 'idle') : 'guest'; return VIEW<{role == 'boss' ? secret : role}>VIEW;",

  // Rows have more than what is read of them: their 'pass' and 'door' can never be shown
  'FieldOfRow': "return VIEW<{person['name'] != null && n > 0 ? person['since'] : ''}>VIEW;",
  'FieldNested': "return VIEW<{n > 0 ? person['home']['city'] : get(get(person, 'home', {}), 'city', '-')}>VIEW;",
  'FieldOfEach': "return VIEW<{n > 0 ? people.map((u) => u['since']).join(',') : ''}{people.map((u) => u['id'] == n ? <b>{u['name']}</b> : null)}>VIEW;",
  'FieldsWhere': "final shown = people.where((u) => u['since'] > 2000 + n); return VIEW<{shown.length}{shown.map((u) => <i>{u['home']['city']}</i>)}{shown.isEmpty ? 'none' : shown.first['name']}>VIEW;",
  'FieldsHelpers': "final shown = sortBy(filter(people, (u) => u['id'] != n), 'name', true); return VIEW<{size(shown)}{map(shown, (u) => <i>{get(u, 'id')}{size(u['tags'])}</i>)}>VIEW;",
  'FieldsFound': "return VIEW<{(people.firstWhere((u) => u['id'] == n + 1))['name']}{find(people, (u) => u['id'] == n)?['name'] ?? 'nobody'}>VIEW;",
  'FieldsFold': "return VIEW<{people.fold(n, (sum, u) => sum + (u['id'] as int))}{people.any((u) => u['id'] == n)}{people[n]['name']}>VIEW;",
  'FieldsIndirect': "String label(Map<String, dynamic> u, String tail) => '\${u['name']} of \${u['home']['city']}\$tail'; return VIEW<{people.map((u) => <i>{label(u, '\$n')}</i>)}>VIEW;",
  'FieldsChosen': "final u = m ? people[0] : person; final v = admin ? u : people.last; return VIEW<{v['name']} {n}>VIEW;",
  'FieldsCounted': "return VIEW<{n > 0 ? people.length : 'few'}{n > 1 && people.isNotEmpty ? 'some' : ''}{n > 0 && person['none'] == null ? 'x' : 'y'}>VIEW;",
  'FieldsLoop': "String names() { var out = ''; for (final u in people) { if (u['id'] > n) out += u['name']; } return out; } return VIEW<{names()}>VIEW;",
  'FieldsHandler': "var got = state('-'); return <section>${_buttons}<button id=\"go\" onClick={() { final u = people[n]; got = '\${u['name']} \${u['tags'].length}'; for (final x in people) { if (x['home'] != null) got += x['id'].toString(); } }}>go</button></section>;",
  'FieldsSpread': "return VIEW<{[...people.map((u) => u['name']), if (n > 0) '+'].join(' ')}{[for (final u in people) if (u['id'] > n) u['home']['city']].length}>VIEW;",
  'RowsOfState': "return VIEW<{[0, 1, 2].map((x) => <i class={x == n ? 'on' : 'off'}>{x == n ? '*' : x}</i>)}>VIEW;",

  // Handlers run later, and may change the state first
  'HandlerDenied': "var got = state('-'); return <section>${_buttons}<button id=\"go\" onClick={() { if (admin && n > 0) { got = secret; } else { got = 'no'; } }}>go</button></section>;",
  'HandlerFlag': "var got = state('-'); return <section>${_buttons}<button id=\"go\" onClick={() { final ok = admin && m; if (!ok) return; got = secret; }}>go</button></section>;",
  'HandlerFunction': "var got = state('-'); void save(String text, {bool loud = false}) { if (!admin) { got = other; return; } got = loud ? secret : text; } "
      "return <section>${_buttons}<button id=\"go\" onClick={() => save('x', loud: m)}>go</button></section>;",
  'HandlerAfterChange': "var got = state('-'); final label = n > 1 ? other : 'few'; if (n < 2) return <section>${_buttons}"
      "<button id=\"go\" onClick={() { n = 2; got = label; n = 0; }}>go</button></section>; return VIEW<{got}>VIEW;",
  'HandlerLater': "var got = state('-'); if (n > 0 && !admin) return <section>${_buttons}<button id=\"go\" onClick={() { if (m) { got = other; } else if (n > 5) { got = secret; } }}>go</button></section>; return VIEW<{n}>VIEW;",
  'HandlerSwitch': "var got = state('-'); return <section>${_buttons}<button id=\"go\" onClick={() { switch (n) { case 0: got = 'a'; case 1: got = other; default: for (final r in rows) { if (r == 2) continue; got = '\$got\$r'; } } }}>go</button></section>;",

  'HandlerAsks': "var got = state('-'); void act() { if (admin && m) got = (allow(admin) ? rows.isNotEmpty : rows.length > 5) ? 'b' : 'c'; } return <section>${_buttons}<button id=\"go\" onClick={() { act(); }}>go</button></section>;",

  // Conditions the server may not come to
  'LateCondition': "if (n > 1) return VIEW<many>VIEW; if (admin) { return VIEW<{secret} {n}>VIEW; } return VIEW<guest {n}>VIEW;",
  'LateCall': "final user = admin ? {'role': 'boss'} : null; if (n == 0) return VIEW<zero>VIEW; "
      "if (user != null && user['role'] == 'boss') return VIEW<{secret}>VIEW; return VIEW<guest>VIEW;",
  'GuardedByNull': "final user = admin ? {'name': secret} : null; return VIEW<{user != null && user['name']!.isNotEmpty && n > 0 ? user['name'] : 'no'}>VIEW;",
  'Asked': "if (n > 0 && allow(admin)) return VIEW<{secret}>VIEW; return VIEW<b>VIEW;",
  'CombinedLate': "var show = rows.isEmpty; if (n > 0 && !m) { show |= allow(admin); } final body = VIEW<{rows.isNotEmpty && show ? secret : 'b'}>VIEW; return body;",
  'AskedLate': "if (n == 1) return VIEW<one>VIEW; if (allow(admin) && m) return VIEW<{secret}>VIEW; return VIEW<{allow(!admin) && m ? other : 'b'}>VIEW;",
  'ListInside': "return VIEW<{rows.map((r) => admin && r == n ? <b>{secret}{r}</b> : <i>{r}</i>)}>VIEW;",
  'FieldsOnly': "final user = {'name': other, 'key': secret}; return VIEW<{m ? user['name'] : 'x'}{admin && m ? user['key'] : 'y'}>VIEW;",
};

/// What can't be followed: (the body, a part of the message)
const flowErrors = <String, (String, String)>{
  'changed in a loop': (
    "var label = ''; for (final r in rows) { if (r == n) label = 'x'; } return VIEW<{label}>VIEW;",
    'is changed in a loop'
  ),
  'a list that state adds to': ("final list = []; if (n > 0) { list.add(1); } return VIEW<{list.length}>VIEW;", 'is changed here'),
  'return in a loop': ("for (final r in rows) { if (r == n) return VIEW<x>VIEW; } return VIEW<y>VIEW;", 'stands in a loop'),
  'return in a try': ("if (n > 0) { try { return VIEW<x>VIEW; } catch (e) { } } return VIEW<y>VIEW;", 'stands in a "try"'),
  'title in a loop': ("for (final r in rows) { Page.title('\$n'); } return VIEW<y>VIEW;", 'Page.title()'),
  'computed after a return': (
    "if (n > 0) return VIEW<x>VIEW; final data = loadIt(); return VIEW<{data}>VIEW;",
    'loadIt() runs on the server'
  ),
  'a condition set after a return': (
    "var ok = false; if (rows.isEmpty) { ok = admin; if (n > 0) return VIEW<x>VIEW; } else { return VIEW<z>VIEW; } "
        "if (ok) return VIEW<a>VIEW; return VIEW<b>VIEW;",
    'reads "ok"'
  ),
  'the server in markup': ("return VIEW<{loadIt() + n.toString()}>VIEW;", 'loadIt() runs on the server'),
  'state after a return': ("if (n > 0) return VIEW<x>VIEW; var k = state(0); return VIEW<{k}>VIEW;", 'Move it above that return'),
  'state in an if': ("if (admin) { var k = state(0); } return VIEW<x>VIEW;", 'top of a component'),
  'state set by state': ("if (n > 0) { m = true; } return VIEW<x>VIEW;", 'state variable "m" is computed in the component body and also changed'),
  'a computed state changed in a local function of a handler': (
    "String label = state('a'); void set() { label = 'c'; } if (n > 0) label = 'b'; return <p><button onClick={() => set()}>{label}</button></p>;",
    'state variable "label" is computed in the component body and also changed in an event handler. Change it in one place'
  ),
  'a computed state changed in place in a handler': (
    "List<int> list = state([]); list = [n]; return <p>{[1].map((i) => <button onClick={() { list.add(i); }}>{list.length}</button>)}</p>;",
    'state variable "list" is computed'
  ),
  'a computed state changed when a call ends': (
    "var label = state('a'); final c = call('/x', onSuccess: (d) { label = 'c'; }); if (admin) label = 'b'; return VIEW<{label}{c.status}>VIEW;",
    'state variable "label" is computed'
  ),
  'context set by state': ("var theme = context('theme', 'a'); if (n > 0) { theme = 'b'; } return VIEW<{theme}>VIEW;", '"theme" is state'),
  'live data set by state': ("var found = live('found', 0); if (n > 0) { found = 1; } return VIEW<{found}>VIEW;", '"found" is state'),
  'a computed value set in a handler': (
    "var label = 'a'; if (n > 0) label = 'b'; return <p><button onClick={() { label = 'c'; }}>{label}</button></p>;",
    'is computed from state'
  ),
  'changed after its handler': (
    "var label = 'a'; final button = <button onClick={() { print(label); }}>x</button>; label = 'b'; return <p>{button}{n}</p>;",
    'after the handler'
  ),
  'names of arguments for the server': (
    "return <p><button onClick={() { loadIt(id: 1); }}>{n}</button></p>;",
    'give them by position'
  ),
  'the server in a local function of the markup': ("String w() => loadIt(); return VIEW<{w() + '\$n'}>VIEW;", "can't be called where the browser renders"),
  'a component that state chooses': ("if (n > 0) return <div><Other /></div>; return VIEW<x>VIEW;", '<Other> stands in markup'),
};
