/// Analyzes parsed .lynd files into components, server functions, endpoints, admin handlers,
/// reactive state, context, live(), call() and RBAC permissions. What depends on state is found out by Flow.
library;

import 'dart:math' as math;
import '../core/errors.dart';
import 'jsx_ast.dart';
import 'jsx_parser.dart';

class RouteAnn {
  final String path;
  final List<String> methods;
  const RouteAnn(this.path, this.methods);
}

class AuthAnn {
  final String? ability;
  const AuthAnn([this.ability]);
}

class RateLimitAnn {
  final int max;
  final int perSeconds;
  final String? by;
  const RateLimitAnn(this.max, this.perSeconds, [this.by]);
}

class ServiceAnn {
  final String name;
  const ServiceAnn(this.name);
}

/// An annotation that isn't one of Lyn's, as it is written: Dart's own, one of the app's, or a name that doesn't exist.
class OtherAnn {
  final String name;
  final String text;
  final int line;
  const OtherAnn(this.name, this.text, this.line);
}

class MiddlewareAnn {
  final String typeName;
  const MiddlewareAnn(this.typeName);
}

class PermissionAnn {
  final String key;
  final String label;
  final String group;
  final String description;
  final String fallback;
  final bool enforce;

  const PermissionAnn({
    required this.key,
    this.label = '',
    this.group = '',
    this.description = '',
    this.fallback = '',
    this.enforce = true,
  });
}

class AdminAnn {
  final String group;
  final String label;
  final String view;
  final String description;
  final String ability;
  final String icon;
  final int order;
  final bool confirm;
  final String confirmMessage;
  final bool hidden;
  final List<String> columns;
  final List<String> sampleHeaders;
  final String submitLabel;
  final bool exportCsv;
  final String doc;
  final Map<String, Map<String, dynamic>> fields;
  final bool danger;
  final bool? autoLoad;
  final int? groupOrder;

  const AdminAnn({
    this.group = 'General',
    this.label = '',
    this.view = 'auto',
    this.description = '',
    this.ability = '',
    this.icon = '',
    this.order = 100,
    this.confirm = false,
    this.confirmMessage = '',
    this.hidden = false,
    this.columns = const [],
    this.sampleHeaders = const [],
    this.submitLabel = 'Run',
    this.exportCsv = true,
    this.doc = '',
    this.fields = const {},
    this.danger = false,
    this.autoLoad,
    this.groupOrder,
  });

  Map<String, dynamic> toMap() => {
        'group': group,
        'label': label,
        'view': view,
        'description': description,
        'ability': ability,
        'icon': icon,
        'order': order,
        'confirm': confirm,
        'confirmMessage': confirmMessage,
        'hidden': hidden,
        'columns': columns,
        'sampleHeaders': sampleHeaders,
        'submitLabel': submitLabel,
        'exportCsv': exportCsv,
        'doc': doc,
        'fields': fields,
        'danger': danger,
        'autoLoad': autoLoad,
        'groupOrder': groupOrder,
      };
}

class ParamDef {
  final String type;
  final String name;
  final String? defaultExpr;
  final bool isNamed;
  final bool isOptionalPositional;
  final bool isRequired;

  const ParamDef({
    required this.type,
    required this.name,
    this.defaultExpr,
    this.isNamed = false,
    this.isOptionalPositional = false,
    this.isRequired = false,
  });
}

class StateVar {
  final String name;
  final String type;
  final String initCode;
  final int line;
  const StateVar(this.name, this.type, this.initCode, this.line);
}

class ContextVar {
  final String name;
  final String type;
  final String keyCode;
  final String defaultCode;
  final int line;
  const ContextVar(this.name, this.type, this.keyCode, this.defaultCode, this.line);
}

class LiveVar {
  final String name;
  final String type;
  final String? channelCode; // null for 1-arg auto-tracked live(listOrders())
  final String initCode;
  final int line;
  const LiveVar(this.name, this.type, this.channelCode, this.initCode, this.line);
}

class CallSpec {
  final String varName;
  final String targetCode;
  final Map<String, String> options;
  final bool isCallback;
  final Map<String, String> destructuredVars; // slot -> varName when using record destructuring
  final int line;

  const CallSpec({
    required this.varName,
    required this.targetCode,
    required this.options,
    required this.isCallback,
    this.destructuredVars = const {},
    this.line = 1,
  });
}

class LocalHelperFn {
  final String name;
  final List<ParamDef> params;
  final String body;
  final int line;
  const LocalHelperFn(this.name, this.params, this.body, this.line);
}

/// A use of a permission key, for the admin console's list.
typedef PermissionUse = ({String key, String kind, String tag, String component, int line});

class CompDef {
  final String name;
  final List<ParamDef> params;
  final String body;
  final int bodyLine;
  final List<String> stmts;
  final List<int> stmtLines;
  final int line;
  final RouteAnn? route;
  final AuthAnn? auth;
  final List<RateLimitAnn> rateLimits;
  final List<PermissionAnn> permissions;
  final List<MiddlewareAnn> middlewares;
  final List<OtherAnn> annotations;
  final String docSummary;

  final List<StateVar> stateVars = [];
  final List<ContextVar> contextVars = [];
  final List<LiveVar> liveVars = [];
  final List<CallSpec> callSpecs = [];
  final List<LocalHelperFn> localFns = [];
  final Set<String> discoveredPermissions = {};

  /// Where: see PermissionObjectDef.sources.
  final List<PermissionUse> permissionUses = [];

  /// Whether it has state or handlers, so JavaScript (ComponentCompiler says so in the end).
  bool isInteractive = false;
  bool usesServer = false;

  /// Whether some visitors don't get to see it.
  bool get isGuarded => auth != null || permissions.any((p) => p.enforce);

  CompDef({
    required this.name,
    required this.params,
    required this.body,
    this.bodyLine = 1,
    required this.stmts,
    required this.stmtLines,
    required this.line,
    this.route,
    this.auth,
    this.rateLimits = const [],
    this.permissions = const [],
    this.middlewares = const [],
    this.annotations = const [],
    this.docSummary = '',
  });
}

class FnDef {
  final String returnType;
  final String name;
  final List<ParamDef> params;
  final String body;
  final int line;
  final int bodyLine;
  final bool isAsync;
  final bool isPrivate;
  final RouteAnn? route;
  final AuthAnn? auth;
  final List<RateLimitAnn> rateLimits;
  final ServiceAnn? service;
  final List<PermissionAnn> permissions;
  final List<MiddlewareAnn> middlewares;
  final AdminAnn? admin;
  final List<OtherAnn> annotations;
  final String docSummary;
  bool calledFromHandlers = false;

  FnDef({
    required this.returnType,
    required this.name,
    required this.params,
    required this.body,
    required this.line,
    required this.bodyLine,
    this.isAsync = false,
    this.isPrivate = false,
    this.route,
    this.auth,
    this.rateLimits = const [],
    this.service,
    this.permissions = const [],
    this.middlewares = const [],
    this.admin,
    this.annotations = const [],
    this.docSummary = '',
  });
}

class Analysis {
  final String file;
  final String rawSource;
  final String dartSource;
  final List<JsxNode> jsxNodes;
  final List<String> imports;
  final List<int> importLines;
  final List<String> topDecls; // top-level classes, fields, typedefs, enums

  /// Of each of [topDecls]: the line it begins at, and the annotations above it, with the lines between.
  final List<(int, String)> declStarts;

  /// Every annotation in the file that isn't one of Lyn's.
  final List<OtherAnn> otherAnnotations;
  final List<CompDef> components;
  final List<FnDef> functions;
  final Set<String> discoveredPermissions;
  final List<PermissionUse> permissionUses;

  const Analysis({
    required this.file,
    required this.rawSource,
    required this.dartSource,
    required this.jsxNodes,
    required this.imports,
    this.importLines = const [],
    required this.topDecls,
    this.declStarts = const [],
    this.otherAnnotations = const [],
    required this.components,
    required this.functions,
    required this.discoveredPermissions,
    this.permissionUses = const [],
  });
}

class Analyzer {
  static const _lynAnnotations = {'Route', 'Auth', 'RateLimit', 'Service', 'Middleware', 'Permission', 'Admin', 'AdminField'};

  /// The one of Lyn's annotations that somebody who wrote [name] may have meant.
  static String? lynAnnotationLike(String name) {
    final given = name.toLowerCase();
    if (const {'get', 'post', 'put', 'patch', 'delete'}.contains(given)) return "Route('/path', methods: ['${given.toUpperCase()}'])";
    String letters(String s) => (s.toLowerCase().split('')..sort()).join();
    for (final a in _lynAnnotations) {
      final known = a.toLowerCase();
      if (letters(given) == letters(known) || known.length > 3 && given.length > 3 && (given.startsWith(known) || known.startsWith(given))) return a;
      // One letter more, less or another
      var start = 0, end = 0;
      final short = math.min(given.length, known.length);
      while (start < short && given[start] == known[start]) {
        start++;
      }
      while (end < short - start && given[given.length - 1 - end] == known[known.length - 1 - end]) {
        end++;
      }
      if (math.max(given.length, known.length) - start - end <= 1) return a;
    }
    return null;
  }

  final String _raw;
  final String _file;

  Analyzer(this._raw, [this._file = '<eval>']);

  Analysis analyze() {
    final parsed = JsxParser(_raw, _file).parse();
    final src = parsed.dartSource;
    final jsx = parsed.nodes;

    final imports = <String>[];
    final importLines = <int>[];
    final topDecls = <String>[];
    final declStarts = <(int, String)>[];
    final otherAnnotations = <OtherAnn>[];
    final components = <CompDef>[];
    final functions = <FnDef>[];
    final discoveredPerms = <String>{};

    RouteAnn? pendingRoute;
    AuthAnn? pendingAuth;
    final pendingRates = <RateLimitAnn>[];
    ServiceAnn? pendingService;
    AdminAnn? pendingAdmin;
    final pendingAdminFields = <String, Map<String, dynamic>>{};
    final pendingPerms = <PermissionAnn>[];
    final pendingMws = <MiddlewareAnn>[];
    final pendingOther = <OtherAnn>[];
    final lyns = <String, int>{}; // Lyn's own annotations here, and their lines
    int? annotatedFrom;
    var pendingDoc = '';

    /// Lyn's annotations are for what a request reaches. Anywhere else one would guard nothing, without a word.
    void refuseLyns(String what) {
      for (final MapEntry(key: name, value: line) in lyns.entries) {
        throw CompileError('@$name is for functions and components. Here it stands above $what, where it does nothing', _file, line, 1);
      }
    }

    void clearPending() {
      pendingOther.clear();
      lyns.clear();
      annotatedFrom = null;
      pendingRoute = null;
      pendingAuth = null;
      pendingRates.clear();
      pendingService = null;
      pendingAdmin = null;
      pendingAdminFields.clear();
      pendingPerms.clear();
      pendingMws.clear();
      pendingDoc = '';
    }

    void addDecl(String what, int start, int end) {
      refuseLyns(what);
      final from = annotatedFrom ?? start;
      topDecls.add(src.substring(start, end).trim());
      declStarts.add((lineAt(src, from), src.substring(from, start)));
    }

    var pos = 0;
    final len = src.length;
    String? library;

    while (pos < len) {
      final beforeSkip = pos;
      pos = skipWsAndComments(src, pos);
      final doc = _extractDocSummary(src, beforeSkip, pos);
      if (doc.isNotEmpty) pendingDoc = doc;
      if (pos >= len) break;

      final line = lineAt(src, pos);
      final rest = src.substring(pos);

      // The file's namespace, `library shop.ui.pages;`. The generated file has imports of its own above this line, so
      // the directive isn't copied there. Functions are found by name.
      if (RegExp(r'^library\s*(;|[A-Za-z_])').hasMatch(rest)) {
        if (library != null) throw CompileError('A file has one library line: this one is in $library already', _file, line, 1);
        if (imports.isNotEmpty ||
            topDecls.isNotEmpty ||
            components.isNotEmpty ||
            functions.isNotEmpty ||
            pendingRoute != null ||
            pendingAuth != null ||
            pendingRates.isNotEmpty ||
            pendingService != null ||
            pendingAdmin != null ||
            pendingPerms.isNotEmpty ||
            pendingMws.isNotEmpty) {
          throw CompileError('library goes first in a .lynd file, above everything but comments', _file, line, 1);
        }
        final m = RegExp(r'^library\s+([A-Za-z_]\w*(?:\.[A-Za-z_]\w*)*)\s*;').firstMatch(rest);
        if (m == null) throw CompileError('Write the namespace as library shop.ui.pages;', _file, line, 1);
        library = m.group(1);
        pendingDoc = '';
        pos += m.end;
        continue;
      }

      // Directives: import / export / part
      if (RegExp(r'^(import|export|part)\s').hasMatch(rest)) {
        final end = findStatementEnd(src, pos);
        refuseLyns('an import');
        imports.add(src.substring(pos, end).trim());
        importLines.add(line);
        clearPending();
        pos = end;
        continue;
      }

      // Dart annotations: @Route(...), @Auth(...), @RateLimit(...), @Permission(...), @Admin(...), @AdminField(...), @Service(...), @Middleware(...)
      if (src[pos] == '@') {
        final annStart = pos + 1;
        // (meta.immutable, and Json.key() of a class)
        var p = annStart + (RegExp(r'[\w$]+(?:\s*\.\s*[\w$]+)*').matchAsPrefix(src.substring(annStart, math.min(len, annStart + 400)))?.end ?? 0);
        final aName = src.substring(annStart, p);
        annotatedFrom ??= pos;
        if (_lynAnnotations.contains(aName)) lyns.putIfAbsent(aName, () => line);
        var argsInner = '';
        if (p < len && src[p] == '(') {
          final pair = readParens(src, p);
          argsInner = pair.$1;
          p = pair.$2;
        }
        switch (aName) {
          case 'Route':
            pendingRoute = _parseRouteAnn(argsInner);
            pos = p;
            continue;
          case 'Auth':
            pendingAuth = _parseAuthAnn(argsInner);
            pos = p;
            continue;
          case 'RateLimit':
            pendingRates.add(_parseRateLimitAnn(argsInner));
            pos = p;
            continue;
          case 'Service':
            pendingService = ServiceAnn(unquote(argsInner.trim()));
            pos = p;
            continue;
          case 'Middleware':
            pendingMws.add(MiddlewareAnn(argsInner.trim()));
            pos = p;
            continue;
          case 'Permission':
            final pa = _parsePermissionAnn(argsInner);
            pendingPerms.add(pa);
            discoveredPerms.add(pa.key);
            pos = p;
            continue;
          case 'Admin':
            pendingAdmin = _parseAdminAnn(argsInner, pendingAdminFields);
            pos = p;
            continue;
          case 'AdminField':
            final af = _parseAdminFieldAnn(argsInner);
            if (af != null) pendingAdminFields[af.$1] = af.$2;
            pos = p;
            continue;
          default:
            final other = OtherAnn(aName, src.substring(pos, p), line);
            pendingOther.add(other);
            otherAnnotations.add(other);
            pos = p;
            continue;
        }
      }

      // Top-level class / enum / mixin / extension / typedef
      if (RegExp(r'^(?:(?:abstract|base|final|interface|sealed|mixin)\s+)*(class|enum|mixin|extension)\s').hasMatch(rest)) {
        final braceIdx = findNextTopChar(src, pos, '{');
        if (braceIdx >= 0) {
          final closeIdx = findMatchingBrace(src, braceIdx);
          addDecl(rest.split(RegExp(r'\s*\{')).first.trim(), pos, closeIdx + 1);
          clearPending();
          pos = closeIdx + 1;
          continue;
        }
      }
      if (rest.startsWith('typedef ')) {
        final end = findStatementEnd(src, pos);
        addDecl('a typedef', pos, end);
        clearPending();
        pos = end;
        continue;
      }

      // Top-level function declaration: [ReturnType] name(params) [async] { ... } or => ...;
      final fnMatch = _tryParseFunction(src, pos);
      if (fnMatch != null) {
        final (retType, name, paramsRaw, isAsync, body, bodyLine, endPos) = fnMatch;
        final params = parseParams(paramsRaw);
        final isComponent = name.isNotEmpty &&
            name.codeUnitAt(0) >= 65 &&
            name.codeUnitAt(0) <= 90 &&
            (retType == 'LynNode' || retType == 'dynamic' || retType.isEmpty);

        // Merge pendingAdminFields into pendingAdmin if needed
        var effectiveAdmin = pendingAdmin;
        if (effectiveAdmin != null && pendingAdminFields.isNotEmpty) {
          effectiveAdmin = AdminAnn(
            group: effectiveAdmin.group,
            label: effectiveAdmin.label,
            view: effectiveAdmin.view,
            description: effectiveAdmin.description,
            ability: effectiveAdmin.ability,
            icon: effectiveAdmin.icon,
            order: effectiveAdmin.order,
            confirm: effectiveAdmin.confirm,
            confirmMessage: effectiveAdmin.confirmMessage,
            hidden: effectiveAdmin.hidden,
            columns: effectiveAdmin.columns,
            sampleHeaders: effectiveAdmin.sampleHeaders,
            submitLabel: effectiveAdmin.submitLabel,
            exportCsv: effectiveAdmin.exportCsv,
            doc: effectiveAdmin.doc,
            fields: Map<String, Map<String, dynamic>>.from(pendingAdminFields),
            danger: effectiveAdmin.danger,
            autoLoad: effectiveAdmin.autoLoad,
            groupOrder: effectiveAdmin.groupOrder,
          );
        }

        if (!isComponent && effectiveAdmin == null && lyns.containsKey('AdminField')) {
          throw CompileError('@AdminField describes a parameter of a function with @Admin, which $name() doesn\'t have', _file, lyns['AdminField']!, 1);
        }

        if (isComponent) {
          final stmtsWithLines = splitTopStatementsWithLines(body, bodyLine);
          final comp = CompDef(
            name: name,
            params: params,
            body: body,
            bodyLine: bodyLine,
            stmts: stmtsWithLines.map((e) => e.$1).toList(),
            stmtLines: stmtsWithLines.map((e) => e.$2).toList(),
            line: line,
            route: pendingRoute,
            auth: pendingAuth,
            rateLimits: List.of(pendingRates),
            permissions: List.of(pendingPerms),
            middlewares: List.of(pendingMws),
            annotations: List.of(pendingOther),
            docSummary: pendingDoc,
          );
          for (final name in const ['Service', 'Admin', 'AdminField']) {
            if (lyns[name] case final line?) throw CompileError('@$name is for functions. <${comp.name} /> is a component, where it does nothing', _file, line, 1);
          }
          _analyzeComponent(comp, jsx, discoveredPerms);
          components.add(comp);
        } else {
          final fn = FnDef(
            returnType: retType.isEmpty ? 'dynamic' : retType,
            name: name,
            params: params,
            body: body,
            line: line,
            bodyLine: bodyLine,
            isAsync: isAsync,
            isPrivate: name.startsWith('_'),
            route: pendingRoute,
            auth: pendingAuth,
            rateLimits: List.of(pendingRates),
            service: pendingService,
            permissions: List.of(pendingPerms),
            middlewares: List.of(pendingMws),
            admin: effectiveAdmin,
            annotations: List.of(pendingOther),
            docSummary: pendingDoc,
          );
          // Discover isAllowed('...') calls inside functions too
          discoveredPerms.addAll(_allowedKeys(body));
          functions.add(fn);
        }

        clearPending();
        pos = endPos;
        continue;
      }

      // Top-level field / variable statement
      final end = findStatementEnd(src, pos);
      final stmt = src.substring(pos, end).trim();
      if (stmt.isNotEmpty) addDecl('a variable', pos, end);
      clearPending();
      pos = end;
    }

    refuseLyns('the end of the file');
    if (pendingOther.isNotEmpty) throw CompileError('${pendingOther.first.text} stands above the end of the file, and belongs to nothing', _file, pendingOther.first.line, 1);

    // Cross-link functions called from component handlers, live(), or call()
    final fnByName = {for (final f in functions) f.name: f};
    for (final comp in components) {
      _markCalledServerFns(comp, jsx, fnByName);
    }

    return Analysis(
      file: _file,
      rawSource: _raw,
      dartSource: src,
      jsxNodes: jsx,
      imports: imports,
      importLines: importLines,
      topDecls: topDecls,
      declStarts: declStarts,
      otherAnnotations: otherAnnotations,
      components: components,
      functions: functions,
      discoveredPermissions: discoveredPerms,
      permissionUses: [
        for (final c in components) ...[
          for (final p in c.permissions) (key: p.key, kind: 'component_attr', tag: '@Permission', component: c.name, line: c.line),
          ...c.permissionUses,
        ],
        for (final f in functions) ...[
          for (final p in f.permissions) (key: p.key, kind: 'component_attr', tag: '@Permission', component: f.name, line: f.line),
          for (final key in _allowedKeys(f.body)) (key: key, kind: 'component_body', tag: 'isAllowed()', component: f.name, line: f.line),
        ],
      ],
    );
  }

  void _analyzeComponent(
    CompDef comp,
    List<JsxNode> jsx,
    Set<String> globalPerms,
  ) {
    for (final pa in comp.permissions) {
      comp.discoveredPermissions.add(pa.key);
      globalPerms.add(pa.key);
    }

    for (var i = 0; i < comp.stmts.length; i++) {
      final st = comp.stmts[i].trim();
      final sLine = i < comp.stmtLines.length ? comp.stmtLines[i] : comp.line;
      if (st.isEmpty) continue;

      // Local helper function inside component: void inc() { ... }
      final localFn = _tryParseLocalFn(st, sLine);
      if (localFn != null) {
        comp.localFns.add(localFn);
        continue;
      }

      // Dart 3 record destructuring: final (data, status, error, loading, run, progress) = call(...)
      final recMatch = RegExp(
        r'^(?:final|var)\s*\(([^)]+)\)\s*=\s*call\s*\(([\s\S]*)\)\s*;?$',
      ).firstMatch(st);
      if (recMatch != null) {
        final names = recMatch.group(1)!.split(',').map((s) => s.trim()).toList();
        final args = splitArgs(recMatch.group(2)!);
        final slots = ['data', 'status', 'error', 'loading', 'run', 'progress'];
        final dvars = <String, String>{};
        for (var j = 0; j < names.length && j < slots.length; j++) {
          if (names[j].isNotEmpty && names[j] != '_') {
            dvars[slots[j]] = names[j];
          }
        }
        final baseVar = dvars['data'] ?? '__call_${comp.callSpecs.length}';
        final spec = _buildCallSpec(baseVar, args, sLine, destructured: dvars);
        comp.callSpecs.add(spec);
        comp.isInteractive = true;
        continue;
      }

      // Variable declaration: [final|var|Type] name = rhs;
      final varMatch = _matchVarDecl(st);
      if (varMatch != null) {
        final (vType, vName, rhs) = varMatch;

        // state(init)
        final stCall = _matchSimpleCall(rhs, 'state');
        if (stCall != null) {
          comp.stateVars.add(StateVar(vName, vType, stCall.trim(), sLine));
          comp.isInteractive = true;
          continue;
        }

        // context(key, default)
        final ctxCall = _matchSimpleCall(rhs, 'context');
        if (ctxCall != null) {
          final args = splitArgs(ctxCall);
          final keyCode = args.isNotEmpty ? args[0].trim() : "''";
          final defCode = args.length > 1 ? args[1].trim() : 'null';
          comp.contextVars.add(ContextVar(vName, vType, keyCode, defCode, sLine));
          comp.isInteractive = true;
          continue;
        }

        // live(channel, init) OR 1-arg live(listOrders())
        final liveCall = _matchSimpleCall(rhs, 'live');
        if (liveCall != null) {
          final args = splitArgs(liveCall);
          if (args.length >= 2) {
            comp.liveVars.add(LiveVar(vName, vType, args[0].trim(), args[1].trim(), sLine));
          } else if (args.length == 1) {
            comp.liveVars.add(LiveVar(vName, vType, null, args[0].trim(), sLine));
          }
          comp.isInteractive = true;
          comp.usesServer = true;
          continue;
        }

        // call(target, [options])
        final callArgs = _matchSimpleCall(rhs, 'call');
        if (callArgs != null) {
          final args = splitArgs(callArgs);
          final spec = _buildCallSpec(vName, args, sLine);
          comp.callSpecs.add(spec);
          comp.isInteractive = true;
          continue;
        }

        // (what depends on state after this, and how, is for Flow to find out)
      }
    }

    for (final key in _allowedKeys(comp.body)) {
      comp.discoveredPermissions.add(key);
      comp.permissionUses.add((key: key, kind: 'component_body', tag: 'isAllowed()', component: comp.name, line: comp.line));
    }
    for (final m in RegExp(r'__lyn_jsx__\((\d+)\)').allMatches(comp.body)) {
      _scanJsxNode(comp, jsx[int.parse(m.group(1)!)], jsx);
    }

    globalPerms.addAll(comp.discoveredPermissions);
  }

  /// The permissions markup asks for, and whether it has handlers.
  void _scanJsxNode(CompDef comp, JsxNode node, List<JsxNode> allJsx) {
    void code(String text) {
      for (final key in _allowedKeys(text)) {
        comp.discoveredPermissions.add(key);
        comp.permissionUses.add((key: key, kind: 'jsx_flow', tag: 'isAllowed()', component: comp.name, line: node.line));
      }
      for (final m in RegExp(r'__lyn_jsx__\((\d+)\)').allMatches(text)) {
        _scanJsxNode(comp, allJsx[int.parse(m.group(1)!)], allJsx);
      }
    }

    if (node is JsxExpr) code(node.code);
    if (node is! JsxElement) return;
    for (final attr in node.attrs) {
      final value = attr.value;
      if (attr.name == 'permission' && !attr.isExpr && value != null) {
        for (final key in _keys(value)) {
          comp.discoveredPermissions.add(key);
          comp.permissionUses
              .add((key: key, kind: node.isComponent ? 'jsx_component' : 'jsx_tag', tag: '<${node.tag} permission>', component: comp.name, line: node.line));
        }
      }
      if (!attr.isExpr || value == null) continue;
      if (attr.isEvent) comp.isInteractive = true;
      code(value);
    }
    for (final child in node.children) {
      _scanJsxNode(comp, child, allJsx);
    }
  }

  void _markCalledServerFns(
    CompDef comp,
    List<JsxNode> jsx,
    Map<String, FnDef> fnByName,
  ) {
    final localFnNames = comp.localFns.map((f) => f.name).toSet();

    late final void Function(JsxNode) scanNode;

    void scanCode(String code) {
      for (final m in RegExp(r'\b([a-z_][A-Za-z0-9_]*)\s*\(').allMatches(code)) {
        final name = m.group(1)!;
        if (localFnNames.contains(name)) continue;
        final fn = fnByName[name];
        if (fn != null) {
          fn.calledFromHandlers = true;
          comp.usesServer = true;
        }
      }
      for (final m in RegExp(r'__lyn_jsx__\((\d+)\)').allMatches(code)) {
        scanNode(jsx[int.parse(m.group(1)!)]);
      }
    }

    scanNode = (JsxNode node) {
      if (node is JsxElement) {
        for (final a in node.attrs) {
          if (a.isEvent && a.isExpr && a.value != null) scanCode(a.value!);
          if (a.isExpr && a.value != null) {
            for (final m in RegExp(r'__lyn_jsx__\((\d+)\)').allMatches(a.value!)) {
              scanNode(jsx[int.parse(m.group(1)!)]);
            }
          }
        }
        for (final ch in node.children) {
          scanNode(ch);
        }
      } else if (node is JsxExpr) {
        for (final m in RegExp(r'__lyn_jsx__\((\d+)\)').allMatches(node.code)) {
          scanNode(jsx[int.parse(m.group(1)!)]);
        }
      }
    };

    for (final lv in comp.liveVars) {
      scanCode(lv.initCode);
    }
    for (final cs in comp.callSpecs) {
      scanCode(cs.targetCode);
    }
    for (final lf in comp.localFns) {
      scanCode(lf.body);
    }
    for (final m in RegExp(r'__lyn_jsx__\((\d+)\)').allMatches(comp.body)) {
      scanNode(jsx[int.parse(m.group(1)!)]);
    }
  }

  CallSpec _buildCallSpec(
    String varName,
    List<String> args,
    int line, {
    Map<String, String> destructured = const {},
  }) {
    final target = args.isNotEmpty ? args[0].trim() : "''";
    final isCb = target.contains('=>') ||
        (target.startsWith('(') && target.contains('{'));
    final options = <String, String>{};
    for (var i = 1; i < args.length; i++) {
      final a = args[i].trim();
      // Named Dart args: method: 'POST', lazy: true, body: ..., headers: ..., credentials: ...
      final namedMatch = RegExp(r'^([a-zA-Z_]\w*)\s*:\s*([\s\S]+)$').firstMatch(a);
      if (namedMatch != null) {
        options[namedMatch.group(1)!] = namedMatch.group(2)!.trim();
      } else if (a.startsWith('dict(') && a.endsWith(')')) {
        final pairs = splitArgs(a.substring(5, a.length - 1));
        for (var j = 0; j + 1 < pairs.length; j += 2) {
          options[unquote(pairs[j].trim())] = pairs[j + 1].trim();
        }
      } else if (a.startsWith('{') && a.endsWith('}')) {
        final entries = splitArgs(a.substring(1, a.length - 1));
        for (final e in entries) {
          final colon = findTopChar(e, ':');
          if (colon > 0) {
            options[unquote(e.substring(0, colon).trim())] =
                e.substring(colon + 1).trim();
          }
        }
      }
    }
    return CallSpec(
      varName: varName,
      targetCode: target,
      options: options,
      isCallback: isCb,
      destructuredVars: destructured,
      line: line,
    );
  }

  // ---- Annotation parsers ----

  RouteAnn _parseRouteAnn(String argsInner) {
    final args = splitArgs(argsInner);
    final path = args.isNotEmpty ? unquote(args[0].trim()) : '/';
    var methods = <String>['GET'];
    for (var i = 1; i < args.length; i++) {
      final a = args[i].trim();
      final mVal = a.startsWith('methods:')
          ? a.substring('methods:'.length).trim()
          : a;
      if (mVal.startsWith('[') && mVal.endsWith(']')) {
        methods = splitArgs(mVal.substring(1, mVal.length - 1))
            .map((e) => unquote(e.trim()).toUpperCase())
            .where((e) => e.isNotEmpty)
            .toList();
      } else if (mVal.startsWith("'") || mVal.startsWith('"')) {
        methods = [unquote(mVal).toUpperCase()];
      }
    }
    return RouteAnn(path, methods);
  }

  AuthAnn _parseAuthAnn(String argsInner) {
    final t = argsInner.trim();
    if (t.isEmpty) return const AuthAnn();
    final args = splitArgs(t);
    var ab = args.first.trim();
    if (ab.startsWith('ability:')) ab = ab.substring('ability:'.length).trim();
    return AuthAnn(unquote(ab));
  }

  RateLimitAnn _parseRateLimitAnn(String argsInner) {
    var max = 60;
    var perSeconds = 60;
    String? by;
    final args = splitArgs(argsInner);
    for (var i = 0; i < args.length; i++) {
      final a = args[i].trim();
      if (a.startsWith('max:')) {
        max = int.tryParse(a.substring(4).trim()) ?? max;
      } else if (a.startsWith('perSeconds:')) {
        perSeconds = int.tryParse(a.substring(11).trim()) ?? perSeconds;
      } else if (a.startsWith('decaySeconds:')) {
        perSeconds = int.tryParse(a.substring(13).trim()) ?? perSeconds;
      } else if (a.startsWith('by:')) {
        by = unquote(a.substring(3).trim());
      } else if (i == 0) {
        max = int.tryParse(a) ?? max;
      } else if (i == 1) {
        perSeconds = int.tryParse(a) ?? perSeconds;
      }
    }
    return RateLimitAnn(max, perSeconds, by);
  }

  PermissionAnn _parsePermissionAnn(String argsInner) {
    final args = splitArgs(argsInner);
    var key = '';
    var label = '';
    var group = '';
    var description = '';
    var fallback = '';
    var enforce = true;
    for (var i = 0; i < args.length; i++) {
      final a = args[i].trim();
      final nm = RegExp(r'^([a-zA-Z_]\w*)\s*:\s*([\s\S]+)$').firstMatch(a);
      if (nm != null) {
        final k = nm.group(1)!;
        final v = nm.group(2)!.trim();
        switch (k) {
          case 'key':
            key = unquote(v);
          case 'label':
            label = unquote(v);
          case 'group':
            group = unquote(v);
          case 'description':
            description = unquote(v);
          case 'fallback':
            fallback = unquote(v);
          case 'enforce':
            enforce = v != 'false';
        }
      } else if (i == 0) {
        key = unquote(a);
      }
    }
    if (key.trim().isEmpty) {
      throw CompileError('@Permission key cannot be empty', _file, 1, 1);
    }
    return PermissionAnn(
      key: key.trim(),
      label: label.trim(),
      group: group.trim(),
      description: description.trim(),
      fallback: fallback,
      enforce: enforce,
    );
  }

  AdminAnn _parseAdminAnn(
    String argsInner,
    Map<String, Map<String, dynamic>> fields,
  ) {
    var group = 'General';
    var label = '';
    var view = 'auto';
    var description = '';
    var ability = '';
    var icon = '';
    var order = 100;
    var confirm = false;
    var confirmMessage = '';
    var hidden = false;
    var columns = <String>[];
    var sampleHeaders = <String>[];
    var submitLabel = 'Run';
    var exportCsv = true;
    var doc = '';
    var danger = false;
    bool? autoLoad;
    int? groupOrder;

    for (final raw in splitArgs(argsInner)) {
      final a = raw.trim();
      final nm = RegExp(r'^([a-zA-Z_]\w*)\s*:\s*([\s\S]+)$').firstMatch(a);
      if (nm == null) {
        if (label.isEmpty && a.isNotEmpty) label = unquote(a);
        continue;
      }
      final k = nm.group(1)!;
      final v = nm.group(2)!.trim();
      switch (k) {
        case 'group':
          group = unquote(v);
        case 'label':
          label = unquote(v);
        case 'view':
          view = unquote(v);
        case 'description':
          description = unquote(v);
        case 'ability':
          ability = unquote(v);
        case 'icon':
          icon = unquote(v);
        case 'order':
          order = int.tryParse(v) ?? 100;
        case 'confirm':
          confirm = v == 'true';
        case 'confirmMessage':
          confirmMessage = unquote(v);
        case 'hidden':
          hidden = v == 'true';
        case 'columns':
          columns = _parseStringList(v);
        case 'sampleHeaders':
          sampleHeaders = _parseStringList(v);
        case 'submitLabel':
          submitLabel = unquote(v);
        case 'exportCsv':
          exportCsv = v != 'false';
        case 'doc':
          doc = unquote(v);
        case 'danger':
          danger = v == 'true';
        case 'autoLoad':
          autoLoad = const {'true': true, 'false': false}[v];
        case 'groupOrder':
          groupOrder = int.tryParse(v);
      }
    }

    return AdminAnn(
      group: group,
      label: label,
      view: view,
      description: description,
      ability: ability,
      icon: icon,
      order: order,
      confirm: confirm,
      confirmMessage: confirmMessage,
      hidden: hidden,
      columns: columns,
      sampleHeaders: sampleHeaders,
      submitLabel: submitLabel,
      exportCsv: exportCsv,
      doc: doc,
      fields: Map<String, Map<String, dynamic>>.from(fields),
      danger: danger,
      autoLoad: autoLoad,
      groupOrder: groupOrder,
    );
  }

  (String, Map<String, dynamic>)? _parseAdminFieldAnn(String argsInner) {
    final args = splitArgs(argsInner);
    if (args.isEmpty) return null;
    final name = unquote(args[0].trim());
    final meta = <String, dynamic>{'name': name};
    for (var i = 1; i < args.length; i++) {
      final a = args[i].trim();
      final nm = RegExp(r'^([a-zA-Z_]\w*)\s*:\s*([\s\S]+)$').firstMatch(a);
      if (nm == null) continue;
      final k = nm.group(1)!;
      final v = nm.group(2)!.trim();
      if (k == 'options') {
        meta[k] = _parseStringList(v);
      } else if (k == 'required') {
        meta[k] = v == 'true';
      } else if (k == 'defaultValue') {
        meta['default'] = v == 'true' ? true : v == 'false' ? false : num.tryParse(v) ?? (v == 'null' ? null : unquote(v));
      } else {
        meta[k] = unquote(v);
      }
    }
    return (name, meta);
  }

  List<String> _parseStringList(String v) {
    final t = v.trim();
    if (!t.startsWith('[') || !t.endsWith(']')) return [];
    return splitArgs(t.substring(1, t.length - 1))
        .map((e) => unquote(e.trim()))
        .where((e) => e.isNotEmpty)
        .toList();
  }

  // ---- Parsing helpers ----

  (String, String, String, bool, String, int, int)? _tryParseFunction(
    String src,
    int pos,
  ) {
    final rest = src.substring(pos);
    // Reject control/decl keywords
    if (RegExp(r'^(?:final|var|const|late|class|enum|mixin|extension|typedef|import|export|part)\b')
        .hasMatch(rest)) {
      return null;
    }
    final m = RegExp(
      r'^(?:([A-Za-z_][A-Za-z0-9_.<>?,\s]*?)\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*\(',
    ).firstMatch(rest);
    if (m == null) return null;
    final retType = (m.group(1) ?? '').trim();
    final name = m.group(2)!;
    final parenStart = pos + m.end - 1;
    final (paramsRaw, afterParen) = readParens(src, parenStart);
    if (afterParen == src.length && src[afterParen - 1] != ')') {
      throw CompileError('The ( after $name is never closed', _file, lineAt(src, parenStart), 1);
    }
    var p = skipWsAndComments(src, afterParen);
    var isAsync = false;
    if (src.startsWith('async', p) &&
        (p + 5 >= src.length || !_isIdentChar(src.codeUnitAt(p + 5)))) {
      isAsync = true;
      p = skipWsAndComments(src, p + 5);
    }

    if (p < src.length && src[p] == '{') {
      final close = findMatchingBrace(src, p);
      final body = src.substring(p + 1, close);
      final bodyLine = lineAt(src, p + 1);
      return (retType, name, paramsRaw, isAsync, body, bodyLine, close + 1);
    }
    if (p + 1 < src.length && src[p] == '=' && src[p + 1] == '>') {
      final exprStart = p + 2;
      final end = findStatementEnd(src, exprStart);
      var expr = src.substring(exprStart, end).trim();
      if (expr.endsWith(';')) expr = expr.substring(0, expr.length - 1).trim();
      final bodyLine = lineAt(src, exprStart);
      return (retType, name, paramsRaw, isAsync, 'return $expr;', bodyLine, end);
    }
    return null;
  }

  LocalHelperFn? _tryParseLocalFn(String stmt, int line) {
    final m = RegExp(
      r'^(?:(?:void|dynamic|bool|int|double|num|String|Map<[^>]+>|List<[^>]+>|Dict)\s+)?([a-z_][A-Za-z0-9_]*)\s*\(',
    ).firstMatch(stmt);
    if (m == null) return null;
    final name = m.group(1)!;
    if (const {'if', 'for', 'while', 'switch', 'return', 'catch'}.contains(name)) {
      return null;
    }
    final parenIdx = m.end - 1;
    final (paramsRaw, afterParen) = readParens(stmt, parenIdx);
    final rest = stmt.substring(afterParen).trim();
    if (rest.startsWith('{') && rest.endsWith('}')) {
      return LocalHelperFn(
        name,
        parseParams(paramsRaw),
        rest.substring(1, rest.length - 1).trim(),
        line,
      );
    }
    if (rest.startsWith('=>')) {
      var expr = rest.substring(2).trim();
      if (expr.endsWith(';')) expr = expr.substring(0, expr.length - 1).trim();
      return LocalHelperFn(name, parseParams(paramsRaw), 'return $expr;', line);
    }
    return null;
  }

  static (String, String, String)? _matchVarDecl(String st) {
    var clean = st.trim();
    if (clean.endsWith(';')) clean = clean.substring(0, clean.length - 1).trim();
    final m = RegExp(
      r'^(final|var|late\s+final|late\s+var|(?:final\s+)?[A-Za-z_][A-Za-z0-9_.<>?,\s]*?)\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*([\s\S]+)$',
    ).firstMatch(clean);
    if (m == null) return null;
    final type = m.group(1)!.trim();
    final name = m.group(2)!.trim();
    final rhs = m.group(3)!.trim();
    if (const {'return', 'if', 'else', 'for', 'while', 'switch'}.contains(type)) {
      return null;
    }
    return (type, name, rhs);
  }

  static String? _matchSimpleCall(String expr, String fnName) {
    final t = expr.trim();
    if (!t.startsWith(fnName)) return null;
    var p = fnName.length;
    if (p < t.length && _isIdentChar(t.codeUnitAt(p))) return null;
    while (p < t.length && (t[p] == ' ' || t[p] == '\t' || t[p] == '\n' || t[p] == '\r')) {
      p++;
    }
    // Optional nested generic type args, e.g. state<List<Map<String, dynamic>>>([])
    if (p < t.length && t[p] == '<') {
      var depth = 0;
      while (p < t.length) {
        if (t[p] == '<') {
          depth++;
        } else if (t[p] == '>') {
          depth--;
          if (depth == 0) {
            p++;
            break;
          }
        }
        p++;
      }
      if (depth != 0) return null;
      while (p < t.length && (t[p] == ' ' || t[p] == '\t' || t[p] == '\n' || t[p] == '\r')) {
        p++;
      }
    }
    if (p >= t.length || t[p] != '(') return null;
    final (inner, endPos) = readParens(t, p);
    if (endPos != t.length) return null;
    return inner;
  }

  static Iterable<String> _keys(String keys) => keys.split(RegExp(r'[|,]+')).map((k) => k.trim()).where((k) => k.isNotEmpty);

  static Iterable<String> _allowedKeys(String code) =>
      RegExp(r'''\b(?:isAllowed|is_allowed)\s*\(\s*['"]([^'"]+)['"]\s*\)''').allMatches(code).expand((m) => _keys(m[1]!));

  static String _extractDocSummary(String src, int from, int to) {
    if (to <= from) return '';
    final slice = src.substring(from, to);
    final lines = slice.split('\n');
    final buf = <String>[];
    for (final l in lines) {
      final t = l.trim();
      if (t.startsWith('///')) {
        buf.add(t.substring(3).trim());
      } else if (t.isNotEmpty && !t.startsWith('//')) {
        buf.clear();
      }
    }
    return buf.join(' ').trim();
  }

  // ---- Shared static utilities used across compiler ----

  static List<ParamDef> parseParams(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return const [];
    final out = <ParamDef>[];
    final parts = splitArgs(trimmed);
    var inNamed = false;
    var inOptPos = false;
    for (var part in parts) {
      var p = part.trim();
      if (p.isEmpty) continue;
      if (p.startsWith('{')) {
        inNamed = true;
        p = p.substring(1).trim();
      } else if (p.startsWith('[')) {
        inOptPos = true;
        p = p.substring(1).trim();
      }
      if (inNamed && p.endsWith('}')) {
        p = p.substring(0, p.length - 1).trim();
      } else if (inOptPos && p.endsWith(']')) {
        p = p.substring(0, p.length - 1).trim();
      }
      // Handle multiple params inside a single `{...}` or `[...]` block split above
      if (p.isEmpty) continue;
      final subParts = (p.contains(',') && (inNamed || inOptPos))
          ? splitArgs(p)
          : [p];
      for (final sp in subParts) {
        var s = sp.trim();
        if (s.isEmpty) continue;
        var isRequired = false;
        if (s.startsWith('required ')) {
          isRequired = true;
          s = s.substring(9).trim();
        }
        String? defVal;
        final eqIdx = findTopChar(s, '=');
        if (eqIdx >= 0) {
          defVal = s.substring(eqIdx + 1).trim();
          s = s.substring(0, eqIdx).trim();
        }
        final lastSpace = s.lastIndexOf(RegExp(r'\s+'));
        final type = lastSpace >= 0 ? s.substring(0, lastSpace).trim() : 'dynamic';
        final name = lastSpace >= 0 ? s.substring(lastSpace + 1).trim() : s;
        out.add(ParamDef(
          type: type,
          name: name,
          defaultExpr: defVal,
          isNamed: inNamed,
          isOptionalPositional: inOptPos,
          isRequired: isRequired,
        ));
      }
    }
    return out;
  }

  static List<String> splitTopStatements(String body) =>
      splitTopStatementsWithLines(body, 1).map((e) => e.$1).toList();

  static List<(String, int)> splitTopStatementsWithLines(
    String body,
    int startLine,
  ) {
    final out = <(String, int)>[];
    var p = 0;
    final len = body.length;
    var curLine = startLine;
    var stmtStart = 0;
    var stmtLine = startLine;
    var paren = 0;
    var bracket = 0;
    var brace = 0;

    void advanceLine(String ch) {
      if (ch == '\n') curLine++;
    }

    while (p < len) {
      final ch = body[p];
      if (paren == 0 && bracket == 0 && brace == 0 && stmtStart == p && _isWs(ch)) {
        advanceLine(ch);
        p++;
        stmtStart = p;
        stmtLine = curLine;
        continue;
      }

      if (ch == '/' && p + 1 < len && body[p + 1] == '/') {
        while (p < len && body[p] != '\n') {
          p++;
        }
        if (paren == 0 && bracket == 0 && brace == 0 &&
            body.substring(stmtStart, p).trim().startsWith('//')) {
          stmtStart = p;
          stmtLine = curLine;
        }
        continue;
      }
      if (ch == '/' && p + 1 < len && body[p + 1] == '*') {
        p += 2;
        while (p < len - 1 && !(body[p] == '*' && body[p + 1] == '/')) {
          advanceLine(body[p]);
          p++;
        }
        p = (p + 2).clamp(0, len);
        continue;
      }
      if (ch == "'" || ch == '"') {
        final end = skipString(body, p);
        for (var i = p; i < end; i++) {
          if (body[i] == '\n') curLine++;
        }
        p = end;
        continue;
      }
      if (ch == '(') {
        paren++;
      } else if (ch == ')') {
        paren--;
      } else if (ch == '[') {
        bracket++;
      } else if (ch == ']') {
        bracket--;
      } else if (ch == '{') {
        brace++;
      } else if (ch == '}') {
        brace--;
        if (paren == 0 && bracket == 0 && brace == 0) {
          final slice = body.substring(stmtStart, p + 1).trim();
          // Peek ahead for `else` / `catch` / `finally` / `on`
          var look = skipWsAndComments(body, p + 1);
          final nextRest = body.substring(look);
          if (!RegExp(r'^(else|catch|finally|on)\b').hasMatch(nextRest)) {
            if (slice.isNotEmpty) out.add((slice, stmtLine));
            p++;
            stmtStart = p;
            stmtLine = curLine;
            continue;
          }
        }
      } else if (ch == ';' && paren == 0 && bracket == 0 && brace == 0) {
        final slice = body.substring(stmtStart, p + 1).trim();
        if (slice.isNotEmpty) out.add((slice, stmtLine));
        p++;
        stmtStart = p;
        stmtLine = curLine;
        continue;
      }
      advanceLine(ch);
      p++;
    }

    final tail = body.substring(stmtStart).trim();
    if (tail.isNotEmpty) out.add((tail, stmtLine));
    return out;
  }

  static List<String> splitArgs(String s) {
    final out = <String>[];
    var p = 0;
    var start = 0;
    var paren = 0;
    var bracket = 0;
    var brace = 0;
    var angle = 0;
    while (p < s.length) {
      final ch = s[p];
      if (ch == "'" || ch == '"') {
        p = skipString(s, p);
        continue;
      }
      if (ch == '(') paren++;
      else if (ch == ')') paren--;
      else if (ch == '[') bracket++;
      else if (ch == ']') bracket--;
      else if (ch == '{') brace++;
      else if (ch == '}') brace--;
      else if (ch == '<' && p + 1 < s.length && _isIdentStart(s.codeUnitAt(p + 1))) {
        angle++;
      } else if (ch == '>' && angle > 0) {
        angle--;
      } else if (ch == ',' && paren == 0 && bracket == 0 && brace == 0 && angle == 0) {
        out.add(s.substring(start, p).trim());
        start = p + 1;
      }
      p++;
    }
    final tail = s.substring(start).trim();
    if (tail.isNotEmpty) out.add(tail);
    return out;
  }

  static int findTopChar(String s, String target) {
    var p = 0;
    var paren = 0;
    var bracket = 0;
    var brace = 0;
    while (p < s.length) {
      final ch = s[p];
      if (ch == "'" || ch == '"') {
        p = skipString(s, p);
        continue;
      }
      if (ch == '(') paren++;
      else if (ch == ')') paren--;
      else if (ch == '[') bracket++;
      else if (ch == ']') bracket--;
      else if (ch == '{') brace++;
      else if (ch == '}') brace--;
      else if (ch == target && paren == 0 && bracket == 0 && brace == 0) {
        return p;
      }
      p++;
    }
    return -1;
  }

  static int findNextTopChar(String src, int from, String target) {
    var p = from;
    var paren = 0;
    var bracket = 0;
    while (p < src.length) {
      final ch = src[p];
      if (ch == "'" || ch == '"') {
        p = skipString(src, p);
        continue;
      }
      if (ch == '(') paren++;
      else if (ch == ')') paren--;
      else if (ch == '[') bracket++;
      else if (ch == ']') bracket--;
      else if (ch == target && paren == 0 && bracket == 0) return p;
      p++;
    }
    return -1;
  }

  static (String, int) readParens(String src, int openIdx) {
    var p = openIdx + 1;
    var depth = 1;
    while (p < src.length && depth > 0) {
      final ch = src[p];
      if (ch == "'" || ch == '"') {
        p = skipString(src, p);
        continue;
      }
      if (ch == '/' && p + 1 < src.length && src[p + 1] == '/') {
        while (p < src.length && src[p] != '\n') {
          p++;
        }
        continue;
      }
      if (ch == '(') depth++;
      else if (ch == ')') depth--;
      p++;
    }
    return (src.substring(openIdx + 1, p - 1), p);
  }

  static int findMatchingBrace(String src, int openIdx) {
    var p = openIdx + 1;
    var depth = 1;
    while (p < src.length && depth > 0) {
      final ch = src[p];
      if (ch == "'" || ch == '"') {
        p = skipString(src, p);
        continue;
      }
      if (ch == '/' && p + 1 < src.length && src[p + 1] == '/') {
        while (p < src.length && src[p] != '\n') {
          p++;
        }
        continue;
      }
      if (ch == '/' && p + 1 < src.length && src[p + 1] == '*') {
        p += 2;
        while (p < src.length - 1 && !(src[p] == '*' && src[p + 1] == '/')) {
          p++;
        }
        p += 2;
        continue;
      }
      if (ch == '{') depth++;
      else if (ch == '}') depth--;
      if (depth == 0) return p;
      p++;
    }
    return src.length - 1;
  }

  static int findStatementEnd(String src, int from) {
    var p = from;
    var paren = 0;
    var bracket = 0;
    var brace = 0;
    while (p < src.length) {
      final ch = src[p];
      if (ch == "'" || ch == '"') {
        p = skipString(src, p);
        continue;
      }
      if (ch == '/' && p + 1 < src.length && src[p + 1] == '/') {
        while (p < src.length && src[p] != '\n') {
          p++;
        }
        continue;
      }
      if (ch == '(') paren++;
      else if (ch == ')') paren--;
      else if (ch == '[') bracket++;
      else if (ch == ']') bracket--;
      else if (ch == '{') brace++;
      else if (ch == '}') brace--;
      else if (ch == ';' && paren == 0 && bracket == 0 && brace == 0) {
        return p + 1;
      }
      p++;
    }
    return src.length;
  }

  static int skipWsAndComments(String src, int pos) {
    var p = pos;
    while (p < src.length) {
      final ch = src[p];
      if (_isWs(ch)) {
        p++;
      } else if (ch == '/' && p + 1 < src.length && src[p + 1] == '/') {
        while (p < src.length && src[p] != '\n') {
          p++;
        }
      } else if (ch == '/' && p + 1 < src.length && src[p + 1] == '*') {
        p += 2;
        while (p < src.length - 1 && !(src[p] == '*' && src[p + 1] == '/')) {
          p++;
        }
        p = (p + 2).clamp(0, src.length);
      } else {
        break;
      }
    }
    return p;
  }

  static int skipString(String src, int start) {
    final isRaw = start > 0 &&
        src[start - 1] == 'r' &&
        (start == 1 || !_isIdentChar(src.codeUnitAt(start - 2)));
    final quote = src[start];
    final isTriple = start + 2 < src.length &&
        src[start + 1] == quote &&
        src[start + 2] == quote;
    var p = start + (isTriple ? 3 : 1);
    while (p < src.length) {
      if (!isRaw && src[p] == '\\') {
        p += 2;
        continue;
      }
      if (!isRaw && src[p] == r'$' && p + 1 < src.length && src[p + 1] == '{') {
        p = findMatchingBrace(src, p + 1) + 1;
        continue;
      }
      if (isTriple) {
        if (src[p] == quote &&
            p + 2 < src.length &&
            src[p + 1] == quote &&
            src[p + 2] == quote) {
          return p + 3;
        }
      } else if (src[p] == quote) {
        return p + 1;
      }
      p++;
    }
    return src.length;
  }

  static String unquote(String s) {
    final t = s.trim();
    if (t.length >= 2 &&
        ((t.startsWith("'") && t.endsWith("'")) ||
            (t.startsWith('"') && t.endsWith('"')))) {
      return t
          .substring(1, t.length - 1)
          .replaceAll(r"\'", "'")
          .replaceAll(r'\"', '"')
          .replaceAll(r'\\', r'\');
    }
    return t;
  }

  static int lineAt(String src, int offset) {
    var line = 1;
    final limit = offset.clamp(0, src.length);
    for (var i = 0; i < limit; i++) {
      if (src.codeUnitAt(i) == 10) line++;
    }
    return line;
  }

  static bool _isWs(String ch) =>
      ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r';

  static bool _isIdentStart(int c) =>
      (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95;

  static bool _isIdentChar(int c) =>
      _isIdentStart(c) || (c >= 48 && c <= 57);
}
