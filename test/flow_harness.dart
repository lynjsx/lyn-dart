/// Runs components whose body has conditions in every state, on the server and in the browser runtime, and compares.
///
/// Each body sees `n` (state, 0 to 2), `m` (state, true or false), `admin` (decided by the server) and two values only
/// some may see. The server renders it once for every state it can start in: that is what the browser has to show when
/// its state gets there, and what says which data a visitor can come to see at all.
library;

import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'harness.dart';

const secret = 'S3CRET';
const public = 'PUBL1C';

/// Markup with the buttons that change the state around [inner].
String view(String inner, {String tag = 'section'}) => '<$tag><button id="inc" onClick={() { n = (n + 1) % 3; }}>inc</button>'
    '<button id="tog" onClick={() { m = !m; }}>tog</button><p>$inner</p></$tag>';

class FlowApp {
  final Directory dir;
  final LynProject project;
  FlowApp._(this.dir, this.project);

  /// [bodies]: what stands between the state and the end of each component. `VIEW(x)` is [view] of x.
  static Future<FlowApp> start(Map<String, String> bodies) async {
    final dir = Directory.systemTemp.createTempSync('lyn_flow_');
    File('${dir.path}/lyn.json').writeAsStringSync('{"ui": "ui", "pages": "ui/pages", "cache": ".lyn-cache"}');
    Directory('${dir.path}/ui/pages').createSync(recursive: true);
    File('${dir.path}/ui/Allow.lynd').writeAsStringSync('bool allow(bool who) { return who; }\n');
    bodies.forEach((name, body) {
      final low = name.toLowerCase();
      final code = body.replaceAllMapped(RegExp(r'VIEW<(.*?)>VIEW'), (m) => view(m[1]!));
      File('${dir.path}/ui/pages/$low.lynd').writeAsStringSync('''
LynNode Box$name({int start = 0, bool on = false, bool admin = false, String secret = '', String other = '', List<dynamic> rows = const [], List<dynamic> people = const [], Map<String, dynamic> person = const {}}) {
  var n = state(start);
  var m = state<bool>(on);
$code
}

LynNode $name() {
  final admin = Page.query('admin') == '1';
  Map<String, dynamic> one(int id, String name, String city) => {
    'id': id, 'name': name, 'since': 2000 + id, 'pass': ['S3C', 'RET'].join(), 'tags': [name, 'x'], 'none': null,
    'home': {'city': city, 'door': ['S3C', 'RET'].join()},
  };
  final people = [one(1, 'Ada', 'Cebu'), one(2, 'Bo', 'Iloilo'), one(3, 'Cy', 'Davao')];
  return (<main><Box$name start={int.parse(Page.query('n', '0'))} on={Page.query('m') == '1'} admin={admin}
    secret={['S3C', 'RET'].join()} other={['PUB', 'L1C'].join()} rows={[1, 2, 3]} people={people} person={people[0]} /></main>);
}
''');
    });
    final project = LynProject(LynConfig.load(dir.path, dev: false));
    final report = project.compileAll();
    if (!report.ok) throw TestFailure('does not compile: ${report.diagnostics}');
    await project.startWorker();
    return FlowApp._(dir, project);
  }

  void stop() {
    project.dispose();
    dir.deleteSync(recursive: true);
  }

  Future<String> html(String name, {int n = 0, bool m = false, bool admin = false}) async {
    final res = await project
        .handleInWorker(LynRequest(method: 'GET', rawUri: '/${name.toLowerCase()}?n=$n&m=${m ? 1 : 0}&admin=${admin ? 1 : 0}'));
    if (res.status != 200)
      throw TestFailure('$name: ${res.status} ${res.body.length > 900 ? res.body.substring(0, 900) : res.body}');
    return res.body;
  }

  static String _text(String html) => _plain(html
      .substring(html.indexOf('<main>') + 6, html.indexOf('</main>'))
      .replaceAll(RegExp(r'<!--.*?-->|<script.*?</script>|<[^>]*>', dotAll: true), ''));
  static String _title(String html) => _plain(RegExp(r'<title>(.*?)</title>').firstMatch(html)![1]!);
  static String _plain(String text) => text
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&#039;', "'")
      .replaceAll('&quot;', '"')
      .replaceAll('&amp;', '&');

  // Through every state: n twice round for each m
  // (a button #go is pressed at every step; reading something the page doesn't have is an error)
  static const _walk = r'''
const out = [], missing = new Set();
const code = [...document.querySelectorAll('script')].map((s) => s.textContent).join(' ');
for (const [, key] of code.matchAll(/\bp\.(\w+)/g)) {
  if (key in Object.prototype) continue;
  Object.defineProperty(Object.prototype, key, {
    get() { missing.add(key); }, set(v) { Object.defineProperty(this, key, { value: v, writable: true, enumerable: true, configurable: true }); }, configurable: true,
  });
}
const text = (n) => n.nodeType === 3 ? n.nodeValue : n.nodeType === 8 || n.nodeName === 'SCRIPT' ? '' : [...n.childNodes].map(text).join('');
const look = () => out.push([text(document.querySelector('main')), document.title]);
look();
for (let i = 0; i < 9; i++) {
  const b = document.querySelector(i % 4 === 3 ? '#tog' : '#inc');
  if (!b) { out.push(['no button', '']); break; }
  b.click();
  await flush();
  look();
  const go = document.querySelector('#go');
  if (go) { go.click(); await flush(); }
}
return { out, missing: [...missing] };
''';

  /// What the pages show in every state, to a guest and to an admin, and what their source gives away. Returns what is
  /// wrong. [gives]: also look for data that can't be shown in the source.
  Future<List<String>> problems(Iterable<String> names,
      {bool gives = true, List<(int, bool)> from = const [(0, false), (1, true)]}) async {
    final out = <String>[];
    final started = <String>[];
    final checks = <void Function(BrowserEvalResult)>[];
    for (final name in names) {
      for (final admin in const [false, true]) {
        await _look(name, admin, gives, from, out, started, checks);
      }
    }
    final ran =
        await BrowserSession(runtimeDistDir: BrowserRuntime.resolveDistDir()!).runPages(htmls: started, scriptBody: _walk);
    for (final (i, check) in checks.indexed) {
      check(ran[i]);
    }
    return out;
  }

  Future<void> _look(String name, bool admin, bool gives, List<(int, bool)> from, List<String> out, List<String> started,
      List<void Function(BrowserEvalResult)> checks) async {
    final shown = <(int, bool), String>{};
    final titles = <(int, bool), String>{};
    final pages = <(int, bool), String>{};
    for (final n in const [0, 1, 2]) {
      for (final m in const [false, true]) {
        final page = pages[(n, m)] = await html(name, n: n, m: m, admin: admin);
        shown[(n, m)] = _text(page);
        titles[(n, m)] = _title(page);
      }
    }
    final who = admin ? 'admin' : 'guest';
    for (final word in gives ? const [secret, public] : const <String>[]) {
      final may = pages.values.any((p) => p.contains('"go"')) ||
          shown.values.any((t) => t.contains(word)) ||
          titles.values.any((t) => t.contains(word));
      if (may) continue;
      pages.forEach((at, page) {
        if (page.contains(word)) out.add('$name ($who): $word is in the page at $at and can never be shown');
      });
    }
    for (final at in from) {
      started.add(pages[at]!);
      checks.add((r) {
        if (!r.ok) {
          out.add('$name ($who) from $at: ${r.consoleErrors.take(2)}');
          return;
        }
        if ((r.data['missing'] as List).isNotEmpty)
          out.add('$name ($who) from $at: the browser reads ${r.data['missing']}, which it didn\'t get');
        var (n, m) = at;
        final seen = r.data['out'] as List;
        // (#go may change the state)
        for (var i = 0; i < (pages[at]!.contains('"go"') ? 0 : seen.length); i++) {
          final [text, title] = seen[i] as List;
          if (text == 'no button') {
            out.add('$name ($who) from $at: no buttons after $i clicks');
            break;
          }
          if (text != shown[(n, m)]) out.add('$name ($who) from $at at ($n, $m): shows "$text", the server "${shown[(n, m)]}"');
          if (title != titles[(n, m)])
            out.add('$name ($who) from $at at ($n, $m): title "$title", the server "${titles[(n, m)]}"');
          if (i % 4 == 3) {
            m = !m;
          } else {
            n = (n + 1) % 3;
          }
        }
      });
    }
  }
}
