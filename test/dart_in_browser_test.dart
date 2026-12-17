/// Dart in the browser: each expression and handler gives what it gives on the server, or is a compile error.
library;

import 'dart:convert';
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'harness.dart';
import 'page_test.dart';

const _state = {
  'items': ('List<dynamic>', "[{'id': 1, 'title': 'One'}, {'id': 2, 'title': 'Two'}]"),
  'text': ('String', "'abc'"),
  'n': ('int', '7'),
  'price': ('double', '2.5'),
  'nums': ('List<int>', '[3, 1, 2]'),
  'd': ('Map<String, dynamic>', "{'a': 1, 'b': 'x'}"),
  'maybe': ('String?', 'null'),
  'flag': ('bool', 'false'),
};

/// What the browser hasn't: a compile error with a part of this.
const _refused = {
  "DateTime.now().year > 2000": "can't be used in the browser",
  "text.hashCode": ".hashCode can't be used",
};

const _expressions = [
  r"""n + 1""",
  r"""n ~/ 2""",
  r"""n % 3""",
  r"""-7 ~/ 2""",
  r"""-7 % 3""",
  r"""n / 2""",
  r"""7.0""",
  r"""n == 7 ? 'seven' : 'no'""",
  r"""n.isEven""",
  r"""n.toString()""",
  r"""n.toDouble()""",
  r"""n.abs()""",
  r"""n.clamp(0, 5)""",
  r"""n.round()""",
  r"""1.5.round()""",
  r"""price.toStringAsFixed(1)""",
  r"""price.floor()""",
  r"""price""",
  r"""price * 2""",
  r"""'$n items'""",
  r"""'${price * 2} total'""",
  r"""'a' + 'b'""",
  r"""'a' 'b'""",
  r'''"it's"''',
  r"""r'\d'""",
  r"""text.length""",
  r"""text.isEmpty""",
  r"""text.isNotEmpty""",
  r"""text.toUpperCase()""",
  r"""text.trim()""",
  r"""text.contains('b')""",
  r"""text.startsWith('a')""",
  r"""text.endsWith('c')""",
  r"""text.indexOf('b')""",
  r"""text.split(',')""",
  r"""text.split('')""",
  r"""text.substring(1)""",
  r"""text.substring(0, 2)""",
  r"""text.replaceAll('b', 'X')""",
  r"""text.replaceFirst('b', 'X')""",
  r"""text.padLeft(6, '0')""",
  r"""text[0]""",
  r"""text * 2""",
  r"""text.compareTo('b')""",
  r"""text.codeUnitAt(0)""",
  r"""text.hashCode""",
  r"""items.length""",
  r"""items.isEmpty""",
  r"""items.first""",
  r"""items.last""",
  r"""items[0]""",
  r"""items[0]['title']""",
  r"""items.firstWhere((i) => i['id'] == 2)""",
  r"""items.where((i) => i['id'] > 1).toList()""",
  r"""items.where((i) => i['id'] > 1).length""",
  r"""items.where((i) => i['id'] > 1).isEmpty""",
  r"""items.map((i) => i['title']).toList()""",
  r"""items.map((i) => i['title']).join(', ')""",
  r"""items.any((i) => i['id'] == 2)""",
  r"""items.every((i) => i['id'] > 0)""",
  r"""items.fold(0, (a, i) => a + (i['id'] as int))""",
  r"""nums.reduce((a, b) => a + b)""",
  r"""items.take(1).toList()""",
  r"""items.skip(1).toList()""",
  r"""nums.reversed.toList()""",
  r"""nums.contains(2)""",
  r"""nums.indexOf(2)""",
  r"""nums.sublist(1)""",
  r"""nums.sublist(0, 2)""",
  r"""nums.toSet().length""",
  r"""nums.toSet().toList()""",
  r"""items.expand((i) => [i['id'], i['id']]).toList()""",
  r"""[...nums, 9]""",
  r"""[for (final x in nums) x * 2]""",
  r"""[if (n > 3) 'a', 'b']""",
  r"""{...d, 'z': 1}""",
  r"""{'k': n}""",
  r"""d['a']""",
  r"""d['missing']""",
  r"""d.keys.toList()""",
  r"""d.values.toList()""",
  r"""d.entries.map((e) => e.key).toList()""",
  r"""d.containsKey('a')""",
  r"""d.length""",
  r"""d.isEmpty""",
  r"""d['missing'] ?? 'dflt'""",
  r"""maybe?.length""",
  r"""maybe ?? 'none'""",
  r"""maybe == null""",
  r"""items.length > 1 && n > 3""",
  r"""!flag""",
  r"""flag ? 1 : 2""",
  r"""n > 3 || flag""",
  r"""n is int""",
  r"""text is String""",
  r"""n as int""",
  r"""items..add({'id': 9})""",
  r"""(nums..sort()).first""",
  r"""nums.toList()..sort((a, b) => b.compareTo(a))""",
  r"""n.toString().padLeft(3, '0')""",
  r"""DateTime.now().year > 2000""",
  r"""int.parse('42')""",
  r"""int.tryParse('x')""",
  r"""double.parse('1.5')""",
  r"""int.parse('x')""",
  r"""truthy(text)""",
  r"""str(n)""",
  r"""str(price)""",
  r"""str(null)""",
  r"""toInt('12')""",
  r"""toDouble('1.5')""",
  r"""intDiv(7, 2)""",
  r"""ceilDiv(7, 2)""",
  r"""eq(1, '1')""",
  r"""get(d, 'a')""",
  r"""get(d, 'q', 'f')""",
  r"""get(items, 1)""",
  r"""size(items)""",
  r"""len(text)""",
  r"""isEmpty(nums)""",
  r"""upper(text)""",
  r"""substring(text, 1, 3)""",
  r"""join(', ', nums)""",
  r"""join(nums, '-')""",
  r"""split('a,b', ',')""",
  r"""map(nums, (x) => x * 2)""",
  r"""filter(nums, (x) => x > 1)""",
  r"""find(items, (i) => i['id'] == 2)""",
  r"""find(items, (i) => i['id'] == 99)""",
  r"""any(nums, (x) => x > 2)""",
  r"""count(nums)""",
  r"""count(nums, (x) => x > 1)""",
  r"""fold(nums, 0, (a, b) => a + b)""",
  r"""sort(nums)""",
  r"""sort(nums, (a, b) => b - a)""",
  r"""sortBy(items, 'title')""",
  r"""sortBy(items, 'id', true)""",
  r"""reverse(nums)""",
  r"""concat(nums, 4)""",
  r"""keys(d)""",
  r"""values(d)""",
  r"""min(1, 2)""",
  r"""max(1, 2)""",
  r"""clamp(9, 0, 5)""",
  r"""sum(nums)""",
  r"""sum(items, (i) => i['id'])""",
  r"""abs(-3)""",
  r"""round(2.5)""",
  r"""round(1.234, 2)""",
  r"""floor(1.7)""",
  r"""ceil(1.2)""",
  r"""formatNumber(1234.5)""",
  r"""formatNumber(1234.5, 0)""",
  r"""fmt(1234.5)""",
  r"""range(1, 4)""",
  r"""slice(nums, 1)""",
  r"""slice(nums, 0, 2)""",
  r"""unique([1, 1, 2])""",
  r"""flatten([[1], [2, 3]])""",
  r"""chunk([1, 2, 3], 2)""",
  r"""dict('a', 1, 'b', 2)""",
  r"""withKey(d, 'q', 5)""",
  r"""without(nums, 2)""",
  r"""urlencode('a b&c')""",
  r"""zIndex('modal')""",
  r"""zIndex('modal', 2)""",
  r"""contains(nums, 2)""",
  r"""contains(text, 'b')""",
  r"""indexOf(nums, 3)""",
  r"""replace(text, 'a', 'z')""",
  r"""padLeft(n, 3, '0')""",
  r"""n & 1""",
  r"""n << 1""",
  r"""n ^ 1""",
  r"""switch (n) { 7 => 'x', _ => 'y' }""",
  r"""text.contains(RegExp('b'))""",
  r"""const [1, 2]""",
  r"""<int>[1, 2]""",
  r"""<String, int>{'a': 1}""",
  r"""(1, 2).$1""",
  r"""items.isNotEmpty ? items.first['title'] : '-'""",
  r"""items.indexWhere((i) => i['id'] == 2)""",
  r"""items.lastWhere((i) => i['id'] > 0)""",
  r"""d.map((k, v) => MapEntry(k, v)).length""",
  r"""nums.elementAt(1)""",
  r"""nums.asMap().entries.map((e) => e.key).toList()""",
  r"""text == 'abc'""",
  r"""nums == [1]""",
  r"""identical(n, 7)""",
  r"""jsonEncode(d)""",
  r"""'''multi
line'''""",
  r"""'$maybe and $nums and $d'""",
  r"""'${price * 2}/${n * 2}'""",
  r"""items.map((i) => '${i['id']}').join()""",
  r"""nums.where((x) => x > 1).map((x) => x * 2).toList()""",
  r"""maybe?.toUpperCase() ?? 'nothing'""",
  r"""nums.lastIndexOf(2)""",
  r"""d.entries.map((e) => '${e.key}=${e.value}').join('&')""",
  r"""(-7) % 3""",
  r"""(-2.5).round()""",
  r"""'a,b'.split(',').last""",
  r"""[for (final i in items) if (i['id'] == 2) i['title']]""",
  r"""{for (final x in nums) 'k$x': x}""",
  r"""nums.takeWhile((x) => x > 1).toList()""",
  r"""items.firstWhere((i) => i['id'] == 9, orElse: () => {'id': 0})""",
  r"""nums.fold(0.0, (a, b) => a + b)""",
  r"""fmt(1234567.125)""",
  r"""fmt(3)""",
  r"""'abc'.replaceAll(RegExp('[ab]'), '-')""",
  r"""RegExp(r'^\d+$').hasMatch('12')""",
  r"""nums
  .map((x) => x + 1)
  .toList()""",
];

/// Handlers: the state they leave.
const _handlers = [
  r"""() { var t = 0; for (final x in nums) { t += x; } n = t; }""",
  r"""() { var t = 0; for (var i = 0; i < 3; i++) { t += i; } n = t; }""",
  r"""() { var i = 0; while (i < 3) { i++; } n = i; }""",
  r"""() { var i = 0; do { i++; } while (i < 3); n = i; }""",
  r"""() { switch (n) { case 7: text = 'x'; break; default: text = 'y'; } }""",
  r"""() { if (n > 3) { text = 'big'; } else if (n > 1) { text = 'mid'; } else { text = 'low'; } }""",
  r"""() { if (n > 3) text = 'big'; else text = 'low'; }""",
  r"""() { if (n > 3) return; text = 'no'; }""",
  r"""() { try { throw 'boom'; } catch (e) { text = str(e); } finally { n = 1; } }""",
  r"""() { try { throw Exception('boom'); } catch (e) { text = e.toString(); } }""",
  r"""() { n++; n += 2; n--; }""",
  r"""() { n ~/= 2; }""",
  r"""() { n %= 4; }""",
  r"""() { maybe ??= 'z'; }""",
  r"""() { d['a'] = 5; }""",
  r"""() { d['a'] += 5; }""",
  r"""() { items[0]['title'] = 'Z'; }""",
  r"""() { nums.add(4); }""",
  r"""() { nums.remove(1); }""",
  r"""() { nums.removeAt(0); }""",
  r"""() { nums.insert(0, 9); }""",
  r"""() { nums.sort(); }""",
  r"""() { nums.clear(); }""",
  r"""() { nums.addAll([8, 9]); }""",
  r"""() { d.remove('a'); }""",
  r"""() { nums.removeWhere((x) => x > 1); }""",
  r"""() { nums = [...nums, 4]; }""",
  r"""() { items.forEach((i) { n += i['id'] as int; }); }""",
  r"""() { for (final i in items) { if (i['id'] == 1) continue; text = i['title']; } }""",
  r"""() { for (final i in items) { if (i['id'] == 1) break; text = 'no'; } }""",
  r"""() { final add = (int a) => a + 1; n = add(n); }""",
  r"""() { int add(int a) { return a + 1; } n = add(n); }""",
  r"""() { final (a, b) = (1, 2); n = a + b; }""",
  r"""() { const k = 3; n = k; }""",
  r"""() { late String z; z = 'q'; text = z; }""",
  r"""() { String? z; z = 'q'; text = z; }""",
  r"""() { int z = 4; n = z; }""",
  r"""() { assert(n > 1); }""",
  r"""() => n = n + 1""",
  r"""() => text = text.isEmpty ? 'a' : 'b'""",
  r"""() { // comment
 n = 1; /* c */ }""",
  r"""() { n = 1; // trailing
 }""",
  r"""() { for (final x in nums.toList()..sort()) { if (x == 2) continue; text += '$x'; } }""",
  r"""() { switch (text) { case 'abc' when n > 8: n = 1; case 'abc' || 'x': n = 2; default: n = 3; } }""",
  r"""() { d.putIfAbsent('z', () => 4); d.remove('a'); n = d.length; }""",
  r"""() { nums.retainWhere((x) => x != 1); n = nums.first; }""",
  r"""() { final row = {...items.first, 'title': 'T'}; items = [row, ...items.skip(1)]; }""",
  r"""() { String twice(String s, {int times = 2}) => s * times; text = twice('ab', times: 3); }""",
  r"""() { var i = 0; while (true) { if (++i > 4) break; } n = i; }""",
  r"""() { n = text.length > 2 ? nums.reduce((a, b) => a > b ? a : b) : 0; }""",
  r"""() { d['list'] = [1]; d['list'].add(2); n -= 3; price *= 2; }""",
];

String _component(String name, String handler) => '''
LynNode $name() {
  ${_state.entries.map((s) => '${s.value.$1} ${s.key} = state(${s.value.$2});').join(' ')}
  var result = state<dynamic>(null);
  return (<button onClick={$handler}>go</button>);
}
''';

/// What [handlers] leave in the state, in the browser: JSON, "THROWS", or "REFUSED ...".
Future<List<String>> _inBrowser(List<String> handlers) async {
  final js = <String>[];
  final helpers = <String>{};
  for (final h in handlers) {
    try {
      final cf = FileCompiler.compileSource(_component('T', h), file: 'T.lynd');
      js.add(cf.jsComponents['T']!);
      helpers.addAll(cf.meta['T']!.dartHelpers);
    } on CompileError catch (e) {
      js.add('REFUSED ${e.message}');
    }
  }
  final start = {for (final s in _state.entries) s.key: s.value.$2};
  final script = File('${Directory.systemTemp.createTempSync('lyn_expr_').path}/run.js')..writeAsStringSync('''
globalThis.window = globalThis;
globalThis.document = { querySelectorAll: () => [], querySelector: () => null, addEventListener() {}, createElement: () => ({}) };
${BrowserRuntime.assetJs('lyn')}
${BrowserRuntime.emitDartHelpers(helpers)}
let def; __lyn.register = (name, d) => { def = d; };
(async () => {
  const out = [];
  for (const js of ${jsonEncode(js)}) {
    if (js.startsWith('REFUSED')) { out.push(js); continue; }
    const s = { ${start.entries.map((s) => '${s.key}: ${s.value.replaceAll("'id'", 'id').replaceAll("'title'", 'title')}').join(', ')}, result: null };
    try { (0, eval)(js); await def.events[0].fn(s, {}, {}); out.push(JSON.stringify(s)); }
    catch (err) { out.push(err instanceof SyntaxError || err instanceof ReferenceError || /is not a function/.test(err) ? 'BROKEN ' + err + js : 'THROWS ' + err); }
  }
  console.log(JSON.stringify(out));
})();
''');
  final ran = Process.runSync('node', [script.path]);
  script.parent.deleteSync(recursive: true);
  if (ran.exitCode != 0) throw TestFailure('${ran.stderr}');
  return (jsonDecode(ran.stdout as String) as List).cast<String>();
}

/// The same on the server.
Future<List<String>> _onServer(List<String> handlers) async {
  late List<String> out;
  final code = handlers.map((h) => '  t(() { final h = $h; h(); });').join('\n');
  final page = '''
LynNode Values() {
  final out = <String>[];
  void t(void Function() f) => out.add('');
${_state.entries.map((s) => '  late ${s.value.$1} ${s.key};').join('\n')}
  dynamic result;
  void run(void Function() f) {
${_state.entries.map((s) => '    ${s.key} = ${s.value.$2};').join('\n')}
    result = null;
    try {
      f();
      out.add(jsonEncode({${[..._state.keys, 'result'].map((k) => "'$k': $k").join(', ')}}));
    } catch (e) {
      out.add('THROWS \$e');
    }
  }
${code.replaceAll('  t(() {', '  run(() {')}
  return <pre>{jsonEncode(out)}</pre>;
}
''';
  await withApp({'pages/values.lynd': "import 'dart:convert';\n$page"}, (app) async {
    final html = await pageOf(app, '/values');
    final text = RegExp(r'<pre>(.*)</pre>', dotAll: true).firstMatch(html)![1]!;
    out = (jsonDecode(text
            .replaceAll('&quot;', '"')
            .replaceAll('&#039;', "'")
            .replaceAll('&lt;', '<')
            .replaceAll('&gt;', '>')
            .replaceAll('&amp;', '&')) as List)
        .cast<String>();
  });
  return out;
}

/// (5.0 and 5 are one number in JavaScript, and a missing key is undefined there)
Object? _plain(Object? json) => switch (json) {
      final double d when d == d.roundToDouble() => d.toInt(),
      final List<dynamic> l => l.map(_plain).toList(),
      final Map<String, dynamic> m => {for (final e in m.entries) if (e.value != null) e.key: _plain(e.value)},
      _ => json,
    };

Future<void> _compare(List<String> code, String Function(String) handler) async {
  final kept = code.where((c) => !_refused.containsKey(c)).toList();
  final handlers = kept.map(handler).toList();
  final browser = await _inBrowser(handlers);
  final server = await _onServer(handlers);
  final wrong = <String>[];
  for (final (i, c) in kept.indexed) {
    final b = browser[i], s = server[i];
    final same = s.startsWith('THROWS')
        ? b.startsWith('THROWS')
        : b.startsWith('{') && jsonEncode(_plain(jsonDecode(b))) == jsonEncode(_plain(jsonDecode(s)));
    if (!same) wrong.add('$c\n    server  $s\n    browser $b');
  }
  if (wrong.isNotEmpty) throw TestFailure('${wrong.length} of ${kept.length} differ:\n${wrong.join('\n')}');
}

void registerDartInBrowserTests() {
  group('Dart in the browser', () {
    test('${_expressions.length} expressions give what they give on the server', () async {
      await _compare(_expressions, (e) => '() { result = $e; }');
    });

    test('${_handlers.length} handlers leave the state they leave on the server', () async {
      await _compare(_handlers, (h) => h);
    });

    test('what the browser hasn\'t is a compile error at its line', () {
      for (final MapEntry(key: code, value: message) in _refused.entries) {
        final e = expectThrows<CompileError>(() => FileCompiler.compileSource(_component('T', '() { result = $code; }'), file: 'T.lynd'));
        expectContains(e.message, message);
        expect(e.line, 4);
      }
    });
  });
}
