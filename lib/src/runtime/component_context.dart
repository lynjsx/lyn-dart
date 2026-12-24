/// Per-render Zone-scoped ComponentContext tracking reactive islands, minimal captured props (finding #14),
/// embedded state scripts (H-27), live subscriptions, and full HTML page shell rendering.
library;

import 'dart:async';
import 'dart:collection';
import '../core/crypto.dart';
import '../core/json_util.dart';
import '../core/page.dart';
import 'browser_runtime.dart';
import 'html.dart';
import 'lyn_node.dart';

typedef ComponentRenderer = LynNode Function(String name, Map<String, dynamic> props);

class IslandRecord {
  final String id;
  final String component;
  final Map<String, dynamic> state;
  final Map<String, dynamic> props;
  final Map<String, dynamic> live;
  final Map<String, dynamic> calls;
  final Iterable<String> modules;
  final Iterable<String> dartHelpers;

  /// What the browser starts the island with, as JSON that is safe inside markup (H-27).
  String stateScript() {
    final payload = <String, dynamic>{
      'state': state,
      'props': props,
      if (live.isNotEmpty) 'live': live,
      if (calls.isNotEmpty) 'calls': calls,
    };
    return '<script type="application/json" data-pe-state="${Html.escape(id)}">${LynJson.encodeEmbedded(payload)}</script>';
  }

  const IslandRecord({
    required this.id,
    required this.component,
    required this.state,
    required this.props,
    this.live = const {},
    this.calls = const {},
    this.modules = const [],
    this.dartHelpers = const [],
  });
}

class ComponentContext {
  static final Object _zoneKey = Object();

  final ComponentRenderer? componentLookup;

  /// Whether the visitor passes the guards of a component.
  final bool Function(String name)? mayRender;
  final Map<String, String> componentJsMap;
  final List<IslandRecord> islands = [];
  int _islandSeq = 0;

  /// The title of a page that sets none.
  final String defaultTitle;

  ComponentContext({
    this.defaultTitle = 'Lyn Dart App',
    this.componentLookup,
    this.mayRender,
    this.componentJsMap = const {},
  });

  static ComponentContext? get current =>
      Zone.current[_zoneKey] as ComponentContext?;

  static R runScoped<R>(ComponentContext ctx, R Function() fn) =>
      runZoned(fn, zoneValues: {_zoneKey: ctx});

  /// The title as it is now, for a component that sets another only while its state says so.
  static String get title => Page.current.titleValue.isNotEmpty ? Page.current.titleValue : current?.defaultTitle ?? '';

  /// Ids are of this rendering alone: navigation puts islands of several pages into one document.
  String nextIslandId() => 'i${++_islandSeq}-$_rendering';
  final String _rendering = randomHex(4);

  /// Registers an island and returns its markup with its state right after it, so that one goes where the other does
  /// (navigation swaps in a part of the page).
  static LynNode island(
    LynNode markup, {
    required String id,
    required String component,
    required Map<String, dynamic> state,
    required Map<String, dynamic> props,
    Map<String, dynamic> live = const {},
    Iterable<String> modules = const [],
    Iterable<String> dartHelpers = const [],
  }) {
    final context = current;
    if (context == null) return markup;
    context.registerIsland(
      id: id,
      component: component,
      state: state,
      props: props,
      live: live,
      modules: modules,
      dartHelpers: dartHelpers,
    );
    return LynNode('${markup.html}${context.islands.last.stateScript()}');
  }

  void registerIsland({
    required String id,
    required String component,
    required Map<String, dynamic> state,
    required Map<String, dynamic> props,
    Map<String, dynamic> live = const {},
    Map<String, dynamic> calls = const {},
    Iterable<String> modules = const [],
    Iterable<String> dartHelpers = const [],
  }) {
    islands.add(IslandRecord(
      id: id,
      component: component,
      state: state,
      props: props,
      live: live,
      calls: calls,
      modules: modules,
      dartHelpers: dartHelpers,
    ));
  }

  /// Whether the page gets something: [yes] when the server decided a condition as true, [no] when as false. A condition
  /// that wasn't asked, or failed, gives only what both have.
  static bool when(bool? decided, bool yes, bool no) => decided == null ? yes && no : (decided ? yes : no);

  /// Minimal state projection (finding #14): a server map, or a list of maps, with only the [keys] that browser code
  /// reads.
  static dynamic projectKeys(dynamic value, List<String> keys) {
    if (keys.isEmpty || value == null) return null;
    if (value is Iterable) return value.map((item) => item is Map ? projectKeys(item, keys) : item).toList();
    final map = _asMap(value);
    if (map == null) return value;
    return <String, dynamic>{
      for (final k in keys)
        if (map.containsKey(k)) k: map[k],
    };
  }

  /// In the shape [project] gets: every item of a list, or every value of a map.
  static const each = '\u0000each';

  /// In the shape [project] gets: how many items it has is read.
  static const size = '\u0000size';

  /// The part of [value] that browser code reads: [shape] is true for all of it, or says what of which field. What isn't
  /// read is left out, or null where the number of items counts.
  static dynamic project(dynamic value, Object? shape) {
    if (value == null || shape == true) return value;
    shape = shape as Map<String, Object>? ?? const <String, Object>{};
    final item = shape[each];
    final sized = shape.containsKey(size) || item != null;
    if (value is Iterable) return [for (final x in value) item == null ? null : project(x, item)];
    if (value is String || value is num || value is bool) return sized || shape.isNotEmpty ? value : true;
    final map = _asMap(value);
    if (map == null) return value;
    return <String, dynamic>{
      if (sized)
        for (final k in map.keys) '$k': item == null ? null : project(map[k], item),
      for (final MapEntry(key: name, value: part) in shape.entries)
        if (name != each && name != size && map.containsKey(name)) name: project(map[name], part),
    };
  }

  static Map? _asMap(dynamic value) {
    if (value is Map) return value;
    try {
      final json = (value as dynamic).toJson();
      return json is Map ? json : null;
    } catch (_) {
      return null;
    }
  }

  List<IslandRecord> _shown(String html) => islands.where((i) => html.contains('data-pe-state="${Html.escape(i.id)}"')).toList();

  /// Whether the browser code of what is in [html] asks what the visitor may do. Only then does the page carry the list of
  /// permissions, which takes the database.
  bool asksForPermissions(String html) => _shown(html).any((i) => i.dartHelpers.any(const {'isAllowed', 'is_allowed'}.contains));

  /// The runtime and the code for [html]: only for what is in it, so that markup which was rendered and then left out leaves
  /// nothing behind.
  String scriptsFor(String html, {String assetBase = '/_lyn/assets', bool dev = false, bool spa = false, String? nonce}) {
    final shown = _shown(html);
    return BrowserRuntime.runtimeTags(
      modules: SplayTreeSet.of(shown.expand((i) => i.modules)),
      usedDart: SplayTreeSet.of(shown.expand((i) => i.dartHelpers)),
      compJs: _componentJs({for (final i in shown) i.component}),
      assetBase: assetBase,
      dev: dev,
      spa: spa,
      hasIslands: shown.isNotEmpty,
      nonce: nonce,
    );
  }

  String _componentJs(Set<String> names) {
    final sb = StringBuffer();
    for (final comp in names) {
      final js = componentJsMap[comp];
      if (js != null && js.isNotEmpty) {
        // (each on its own: one that throws is reported by its name, and the others still start)
        sb.write('__lyn.guard(${LynJson.quote(comp)}, () => {\n$js});\n');
      }
    }
    return sb.toString();
  }

  /// Renders a full HTML5 document wrapping rendered page body, metadata, CSRF token,
  /// RBAC permissions meta, and tree-shaken runtime script tags (0 bytes on static pages).
  String renderDocument({
    required String bodyHtml,
    String navigation = 'spa',
    List<String> layouts = const [],
    String version = '',
    String? csrfToken,
    List<String>? permissions,
    bool dev = false,
    String hmrUrl = '/_lyn/hmr',
    String rpcUrl = '/_lyn/rpc',
    String assetBase = '/_lyn/assets',
    String? nonce,
  }) {
    final page = Page.current;
    final title = page.titleValue.isNotEmpty ? page.titleValue : defaultTitle;
    final spa = navigation == 'spa';
    final ver = version.isNotEmpty ? version : BrowserRuntime.version();

    final head = StringBuffer();
    head.writeln('  <meta charset="utf-8">');
    head.writeln('  <meta name="viewport" content="width=device-width, initial-scale=1">');
    head.writeln('  <title>${Html.escape(title)}</title>');
    if (spa) {
      head.writeln('  <meta name="lyn-navigation" content="spa">');
      head.writeln('  <meta name="lyn-layouts" content="${Html.escape(layouts.join(','))}">');
      head.writeln('  <meta name="lyn-version" content="${Html.escape(ver)}">');
    }
    if (rpcUrl != '/_lyn/rpc') {
      head.writeln('  <meta name="lyn-rpc" content="${Html.escape(rpcUrl)}">');
    }
    if (csrfToken != null && csrfToken.isNotEmpty) {
      head.writeln('  <meta name="csrf-token" content="${Html.escape(csrfToken)}">');
    }
    if (permissions != null) {
      head.writeln(
        '  <meta name="lyn-permissions" content="${Html.escape(LynJson.encode(permissions))}">',
      );
    }
    if (dev) {
      head.writeln('  <meta name="lyn-hmr" content="${Html.escape(hmrUrl)}">');
    }
    page.metaTags.forEach((k, v) {
      head.writeln('  <meta name="${Html.escape(k)}" content="${Html.escape(v)}">');
    });
    for (final raw in page.headTags) {
      head.writeln('  $raw');
    }

    final scripts = scriptsFor(bodyHtml, assetBase: assetBase, dev: dev, spa: spa, nonce: nonce);

    final wrappedBody = layouts.isEmpty && spa
        ? '<lyn-slot data-pe-slot="">$bodyHtml</lyn-slot>'
        : bodyHtml;

    return '<!doctype html>\n'
        '<html lang="en">\n'
        '<head>\n$head</head>\n'
        '<body>\n$wrappedBody\n$scripts</body>\n'
        '</html>\n';
  }
}
