/// Emits strongly-typed Dart SSR classes extending LynBase + deterministic BindingPlans + 1:1 LineMarks.
library;

import '../core/json_util.dart';
import 'analyzer.dart';
import 'jsx_ast.dart';

class EventBind {
  final int el;
  final String event;
  final String code;
  const EventBind(this.el, this.event, this.code);
}

class TextBind {
  final int slot;
  final String code;
  const TextBind(this.slot, this.code);
}

class AttrBind {
  final int el;
  final String attr;
  final String code;
  const AttrBind(this.el, this.attr, this.code);
}

class BlockBind {
  final int slot;
  final String code;
  const BlockBind(this.slot, this.code);
}

class BindingPlan {
  final CompDef comp;
  final Set<String> stateVars = {};
  final Map<String, String> derivedVars = {};
  final Set<String> propVars = {};
  final Map<String, int> callVars = {};
  final Map<String, (int, String)> destructuredCallVars = {};
  final List<EventBind> events = [];
  final List<TextBind> texts = [];
  final List<AttrBind> attrs = [];
  final List<BlockBind> blocks = [];
  int elSeq = 0;
  int textSeq = 0;
  int blockSeq = 0;
  bool rootTagged = false;

  static const List<String> _callSlotNames = [
    'data', 'status', 'error', 'loading', 'progress',
  ];

  BindingPlan(this.comp) {
    for (final p in comp.params) {
      propVars.add(p.name);
    }
    for (final sv in comp.stateVars) {
      stateVars.add(sv.name);
    }
    for (final cv in comp.contextVars) {
      stateVars.add(cv.name);
    }
    for (final lv in comp.liveVars) {
      stateVars.add(lv.name);
    }
    for (var i = 0; i < comp.callSpecs.length; i++) {
      final cs = comp.callSpecs[i];
      if (cs.destructuredVars.isNotEmpty) {
        cs.destructuredVars.forEach((slot, vn) {
          destructuredCallVars[vn] = (i, slot);
          if (slot != 'run') stateVars.add(vn);
        });
      } else {
        callVars[cs.varName] = i;
        for (final slot in _callSlotNames) {
          stateVars.add('${cs.varName}_$slot');
        }
      }
    }
    for (final dv in comp.derivedVars) {
      derivedVars[dv.name] = dv.exprCode;
    }
  }
}

class LineMark {
  final int genLine;
  final int srcLine;
  final bool linear;
  const LineMark(this.genLine, this.srcLine, this.linear);
}

class DartEmitResult {
  final String className;
  final String dartCode;
  final Map<String, BindingPlan> plans;
  final List<LineMark> lineMarks;

  const DartEmitResult({
    required this.className,
    required this.dartCode,
    required this.plans,
    required this.lineMarks,
  });
}

class DartEmitter {
  final Analysis _analysis;
  final String _className;
  final List<LineMark> _marks = [];
  int _scannedUpTo = 0;
  int _scannedLine = 1;

  DartEmitter(this._analysis, this._className);

  int _genLine(StringBuffer sb) {
    final s = sb.toString();
    for (; _scannedUpTo < s.length; _scannedUpTo++) {
      if (s.codeUnitAt(_scannedUpTo) == 10) _scannedLine++;
    }
    return _scannedLine;
  }

  void _mark(StringBuffer sb, int sourceLine, bool linear) {
    final g = _genLine(sb);
    if (_marks.isNotEmpty && _marks.last.genLine == g) {
      _marks.removeLast();
    }
    _marks.add(LineMark(g, sourceLine, linear));
  }

  DartEmitResult emit() {
    final sb = StringBuffer();
    _mark(sb, 0, false);
    sb.writeln('// Generated from ${_analysis.file} by lyn-dart (.lynd) compiler.');
    sb.writeln('// ignore_for_file: unused_import, unused_local_variable, unused_element, unnecessary_cast, non_constant_identifier_names, prefer_typing_uninitialized_variables, dead_code');
    sb.writeln("import 'dart:async';");
    sb.writeln("import 'dart:math' as math;");
    sb.writeln("import 'package:lyn_dart/lyn_dart.dart';");
    sb.writeln('// __LYN_SHARED_IMPORT__');
    const builtinImports = {
      "import 'dart:async';",
      "import 'dart:math' as math;",
      "import 'package:lyn_dart/lyn_dart.dart';",
    };
    final emittedImports = <String>{...builtinImports};
    for (final imp in _analysis.imports) {
      final norm = imp.trim().replaceAll('"', "'");
      if (emittedImports.add(norm)) {
        sb.writeln(imp);
      }
    }
    sb.writeln();

    // Top-level classes / typedefs / fields outside the generated class
    final outerDecls = <String>[];
    final fieldDecls = <String>[];
    for (final d in _analysis.topDecls) {
      if (RegExp(r'^(?:(?:abstract|base|final|interface|sealed|mixin)\s+)*(class|enum|mixin|extension|typedef)\b')
          .hasMatch(d)) {
        outerDecls.add(d);
      } else {
        fieldDecls.add(d);
      }
    }
    for (final od in outerDecls) {
      sb.writeln(od);
      sb.writeln();
    }
    for (final fd in fieldDecls) {
      sb.writeln(fd);
    }
    if (fieldDecls.isNotEmpty) sb.writeln();

    sb.writeln('class $_className extends LynBase {');

    for (final fn in _analysis.functions) {
      _emitFunction(sb, fn);
      _mark(sb, 0, false);
      sb.writeln();
    }

    final plans = <String, BindingPlan>{};
    for (final comp in _analysis.components) {
      final plan = BindingPlan(comp);
      _emitComponent(sb, comp, plan);
      _mark(sb, 0, false);
      plans[comp.name] = plan;
      sb.writeln();
    }

    sb.writeln('  // __LYN_META_SLOT__');
    sb.writeln('}');

    // Top-level forwarders for public helper/server functions so sibling .lynd files can call them directly
    final publicFns = _analysis.functions.where((f) => !f.isPrivate && !f.name.startsWith('_')).toList();
    if (publicFns.isNotEmpty) {
      sb.writeln();
      sb.writeln('final $_className _inst_$_className = $_className();');
      for (final fn in publicFns) {
        final paramsStr = _formatParams(fn.params);
        final callArgs = fn.params
            .map((p) => p.isNamed ? '${p.name}: ${p.name}' : p.name)
            .join(', ');
        final ret = fn.isAsync && !fn.returnType.startsWith('Future')
            ? 'Future<${fn.returnType}>'
            : fn.returnType;
        sb.writeln('$ret ${fn.name}($paramsStr) => _inst_$_className.${fn.name}($callArgs);');
      }
    }

    return DartEmitResult(
      className: _className,
      dartCode: sb.toString(),
      plans: plans,
      lineMarks: List.of(_marks),
    );
  }

  void _emitFunction(StringBuffer sb, FnDef fn) {
    final paramsStr = _formatParams(fn.params);
    final body = _replaceStaticJsx(fn.body);
    _mark(sb, fn.line, false);
    final asyncKw = fn.isAsync ? ' async' : '';
    final ret = fn.isAsync && !fn.returnType.startsWith('Future')
        ? 'Future<${fn.returnType}>'
        : fn.returnType;
    sb.writeln('  $ret ${fn.name}($paramsStr)$asyncKw {');
    _mark(sb, fn.bodyLine, true);
    sb.writeln('    $body');
    sb.writeln('  }');
  }

  void _emitComponent(StringBuffer sb, CompDef comp, BindingPlan plan) {
    final interactive = comp.isInteractive;
    final reactive = <String>{
      ...plan.stateVars,
      ...plan.derivedVars.keys,
      ...plan.callVars.keys,
      ...plan.destructuredCallVars.keys,
    };

    _mark(sb, comp.line, false);
    sb.writeln('  LynNode ${comp.name}([Map<String, dynamic>? __props]) {');
    sb.writeln('    final __p = __props ?? const <String, dynamic>{};');

    // Enforce component-level @Permission annotations
    for (final pa in comp.permissions) {
      if (pa.enforce) {
        sb.writeln(
          '    if (!isAllowed(${LynJson.quote(pa.key)})) return ${pa.fallback.isEmpty ? 'LynNode.empty' : 'LynNode(${LynJson.quote(pa.fallback)})'};',
        );
      }
    }

    // Bind component parameters from `__p`
    for (final p in comp.params) {
      if (comp.params.length == 1 &&
          p.name == 'props' &&
          (p.type == 'Dict' || p.type.startsWith('Map<'))) {
        sb.writeln('    final ${p.type} props = Map<String, dynamic>.from(__p);');
        continue;
      }
      final defExpr = p.defaultExpr ?? _defaultForType(p.type);
      sb.writeln(
        '    final ${p.type == 'dynamic' ? 'dynamic' : p.type} ${p.name} = prop<${p.type == 'dynamic' ? 'dynamic' : p.type}>(__p, ${LynJson.quote(p.name)}, $defExpr);',
      );
    }

    if (interactive) {
      sb.writeln('    final __ctx = ComponentContext.current;');
      sb.writeln("    final __lynId = __ctx?.nextIslandId() ?? 'i1';");
      sb.writeln('    final __lynState = <String, dynamic>{};');
      sb.writeln('    final __lynLive = <String, dynamic>{};');
      sb.writeln('    final __lynCapture = <String, dynamic>{};');
    }

    final stateMap = {for (final s in comp.stateVars) s.name: s};
    final ctxMap = {for (final c in comp.contextVars) c.name: c};
    final liveMap = {for (final l in comp.liveVars) l.name: l};
    final callMap = {for (final c in comp.callSpecs) c.varName: c};

    for (var i = 0; i < comp.stmts.length; i++) {
      final st = comp.stmts[i].trim();
      final sLine = i < comp.stmtLines.length ? comp.stmtLines[i] : comp.line;
      if (st.isEmpty) continue;

      _mark(sb, sLine, true);

      // Destructured record `final (data, status, error, loading, run, progress) = call(...)`
      final recMatch = RegExp(
        r'^(?:final|var)\s*\(([^)]+)\)\s*=\s*call\s*\(([\s\S]*)\)\s*;?$',
      ).firstMatch(st);
      if (recMatch != null) {
        final names = recMatch.group(1)!.split(',').map((e) => e.trim()).toList();
        final slots = ['data', 'status', 'error', 'loading', 'run', 'progress'];
        CallSpec? matchedSpec;
        for (final cs in comp.callSpecs) {
          if (cs.line == sLine ||
              (names.isNotEmpty && cs.destructuredVars['data'] == names[0])) {
            matchedSpec = cs;
            break;
          }
        }
        final initData = matchedSpec?.options['initial'] ?? 'null';
        final defaults = [
          initData,
          "'idle'",
          'null',
          'false',
          '([dynamic _a, dynamic _b]) => null',
          '0',
        ];
        for (var j = 0; j < names.length && j < slots.length; j++) {
          final vn = names[j];
          if (vn.isEmpty || vn == '_') continue;
          sb.writeln('    dynamic $vn = ${defaults[j]};');
          if (interactive && slots[j] != 'run') {
            sb.writeln('    __lynState[${LynJson.quote(vn)}] = $vn;');
          }
        }
        continue;
      }

      final varMatch = _matchDecl(st);
      if (varMatch != null) {
        final (vType, vName, rhs) = varMatch;
        final declPrefix = _cleanVarDeclType(vType);

        if (stateMap.containsKey(vName)) {
          final sv = stateMap[vName]!;
          sb.writeln('    $declPrefix $vName = ${sv.initCode};');
          if (interactive) {
            sb.writeln('    __lynState[${LynJson.quote(vName)}] = $vName;');
          }
          continue;
        }

        if (ctxMap.containsKey(vName)) {
          final cv = ctxMap[vName]!;
          sb.writeln(
            '    $declPrefix $vName = Context.use(${cv.keyCode}, ${cv.defaultCode}, ${LynJson.quote(comp.name)});',
          );
          if (interactive) {
            sb.writeln('    __lynState[${LynJson.quote(vName)}] = $vName;');
          }
          continue;
        }

        if (liveMap.containsKey(vName)) {
          final lv = liveMap[vName]!;
          final rpcCall = RegExp(r'^([a-z_][A-Za-z0-9_]*)\s*\(([\s\S]*)\)$')
              .firstMatch(lv.initCode.trim());
          final rpcName = rpcCall?.group(1);
          final rpcArgs = rpcCall != null && rpcCall.group(2)!.trim().isNotEmpty
              ? '[${rpcCall.group(2)!.trim()}]'
              : 'const []';

          if (lv.channelCode != null) {
            sb.writeln('    $declPrefix $vName = ${lv.initCode};');
            if (interactive) {
              sb.writeln('    __lynState[${LynJson.quote(vName)}] = $vName;');
              sb.writeln(
                '    __lynLive[${LynJson.quote(vName)}] = <String, dynamic>{\'channel\': ${lv.channelCode}, \'cursor\': Live.latestCursor()${rpcName != null ? ", 'rpc': ${LynJson.quote(rpcName)}, 'args': $rpcArgs" : ''}};',
              );
            }
          } else {
            // 1-arg auto-tracked live(listOrders())
            sb.writeln('    final __liveRes_$vName = Live.trackReads(() => ${lv.initCode});');
            sb.writeln('    $declPrefix $vName = __liveRes_$vName.\$1;');
            if (interactive) {
              sb.writeln('    __lynState[${LynJson.quote(vName)}] = $vName;');
              sb.writeln(
                '    if (__liveRes_$vName.\$2.isNotEmpty) __lynLive[${LynJson.quote(vName)}] = <String, dynamic>{\'channels\': __liveRes_$vName.\$2, \'cursor\': Live.latestCursor()${rpcName != null ? ", 'rpc': ${LynJson.quote(rpcName)}, 'args': $rpcArgs" : ''}};',
              );
            }
          }
          continue;
        }

        if (callMap.containsKey(vName)) {
          sb.writeln('    final $vName = LynCallHandle();');
          if (interactive) {
            sb.writeln("    __lynState['${vName}_data'] = null;");
            sb.writeln("    __lynState['${vName}_status'] = 'idle';");
            sb.writeln("    __lynState['${vName}_error'] = null;");
            sb.writeln("    __lynState['${vName}_loading'] = false;");
            sb.writeln("    __lynState['${vName}_progress'] = 0;");
          }
          continue;
        }
      }

      // Return statement with JSX
      if (st.startsWith('return ') || st.startsWith('return(')) {
        var retExpr = st.substring(6).trim();
        if (retExpr.endsWith(';')) {
          retExpr = retExpr.substring(0, retExpr.length - 1).trim();
        }
        final renderedExpr = _replaceJsxInReturn(retExpr, comp, plan, reactive);
        if (interactive) {
          // Capture props and minimal server locals (finding #14)
          for (final p in comp.params) {
            sb.writeln('    __lynCapture[${LynJson.quote(p.name)}] = ${p.name};');
          }
          for (final sl in comp.serverLocals) {
            if (comp.wholeReads.contains(sl)) {
              sb.writeln('    __lynCapture[${LynJson.quote(sl)}] = $sl;');
            } else if (comp.minimalReads.containsKey(sl)) {
              final keysList = comp.minimalReads[sl]!
                  .map((k) => LynJson.quote(k))
                  .join(', ');
              sb.writeln(
                '    __lynCapture[${LynJson.quote(sl)}] = ComponentContext.projectKeys($sl, const [$keysList]);',
              );
            }
          }
          sb.writeln('    final __out = $renderedExpr;');
          sb.writeln(
            '    __ctx?.registerIsland(id: __lynId, component: ${LynJson.quote(comp.name)}, state: __lynState, props: __lynCapture, live: __lynLive, modules: __metaModules(${LynJson.quote(comp.name)}), dartHelpers: __metaDart(${LynJson.quote(comp.name)}));',
          );
          sb.writeln('    return __out;');
        } else {
          sb.writeln('    return $renderedExpr;');
        }
        continue;
      }

      // Any other statement (local helpers, derived vars, server locals, Page.title, etc.)
      final replaced = _replaceStaticJsx(st);
      sb.writeln('    $replaced${replaced.endsWith(';') || replaced.endsWith('}') ? '' : ';'}');
    }

    sb.writeln('  }');
  }

  String _replaceStaticJsx(String code) => code.replaceAllMapped(
        RegExp(r'__lyn_jsx__\((\d+)\)'),
        (m) => _emitStaticNode(_analysis.jsxNodes[int.parse(m.group(1)!)]),
      );

  String _replaceJsxInReturn(
    String code,
    CompDef comp,
    BindingPlan plan,
    Set<String> reactive,
  ) =>
      code.replaceAllMapped(
        RegExp(r'__lyn_jsx__\((\d+)\)'),
        (m) => _emitComponentNode(
          _analysis.jsxNodes[int.parse(m.group(1)!)],
          comp,
          plan,
          reactive,
          isRoot: !plan.rootTagged,
        ),
      );

  static String _decodeJsxEntities(String s) => s
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&#39;', "'")
      .replaceAll('&nbsp;', '\u00A0')
      .replaceAll('&mdash;', '—')
      .replaceAll('&ndash;', '–')
      .replaceAll('&rarr;', '→')
      .replaceAll('&larr;', '←')
      .replaceAll('&times;', '×')
      .replaceAll('&copy;', '©')
      .replaceAll('&amp;', '&');

  String _emitStaticNode(JsxNode node) {
    if (node is JsxText) {
      return 'LynNode(${LynJson.dartQuote(HtmlEscape.escapeText(_decodeJsxEntities(node.text)))})';
    }
    if (node is JsxExpr) {
      return _replaceStaticJsx(node.code);
    }
    final el = node as JsxElement;
    if (el.isFragment) {
      final kids = el.children.map(_emitStaticNode).join(', ');
      return 'Html.fragment([$kids])';
    }
    if (el.isComponent) {
      return _emitComponentCall(el, isStatic: true);
    }

    final permAttr = el.attr('permission');
    final attrEntries = <String>[];
    for (final a in el.attrs) {
      if (a.name == 'permission' || a.isEvent) continue;
      if (a.isBoolShorthand) {
        attrEntries.add('${LynJson.quote(a.name)}: true');
      } else if (a.isExpr) {
        attrEntries.add('${LynJson.quote(a.name)}: ${_replaceStaticJsx(a.value ?? 'null')}');
      } else {
        attrEntries.add('${LynJson.dartQuote(a.name)}: ${LynJson.dartQuote(_decodeJsxEntities(a.value ?? ''))}');
      }
    }
    final attrsMap = '<String, dynamic>{${attrEntries.join(', ')}}';
    final kids = el.children.map(_emitStaticNode).join(', ');
    final call = 'Html.element(${LynJson.quote(el.tag)}, $attrsMap, [$kids])';

    if (permAttr != null && permAttr.value != null) {
      final permExpr = permAttr.isExpr
          ? _replaceStaticJsx(permAttr.value!)
          : LynJson.quote(permAttr.value!);
      return '(isAllowed($permExpr) ? $call : LynNode.empty)';
    }
    return call;
  }

  String _emitComponentNode(
    JsxNode node,
    CompDef comp,
    BindingPlan plan,
    Set<String> reactive, {
    bool isRoot = false,
  }) {
    if (node is JsxText) {
      return 'LynNode(${LynJson.dartQuote(HtmlEscape.escapeText(_decodeJsxEntities(node.text)))})';
    }
    if (node is JsxExpr) {
      final code = node.code;
      final isReactive = comp.isInteractive &&
          (_refsAny(code, reactive) || code.contains('Page.path'));
      if (!isReactive) {
        return _replaceStaticJsx(code);
      }
      final hasJsx = RegExp(r'__lyn_jsx__\(\d+\)').hasMatch(code);
      if (hasJsx || _looksLikeListOrBlock(code)) {
        final slot = plan.blockSeq++;
        plan.blocks.add(BlockBind(slot, code));
        final ssr = _replaceStaticJsx(code);
        return 'Html.fragment([LynNode(\'<!--pe:b:$slot-->\'), $ssr, LynNode(\'<!--/pe:b:$slot-->\')])';
      }
      final slot = plan.textSeq++;
      plan.texts.add(TextBind(slot, code));
      final ssr = _replaceStaticJsx(code);
      return 'Html.fragment([LynNode(\'<!--pe:t:$slot-->\'), $ssr])';
    }

    final el = node as JsxElement;
    if (el.isFragment) {
      final kids = el.children
          .map((c) => _emitComponentNode(c, comp, plan, reactive))
          .join(', ');
      if (isRoot && comp.isInteractive) {
        plan.rootTagged = true;
        return "Html.element('div', <String, dynamic>{'style': 'display:contents', 'data-pe-id': __lynId, 'data-pe-comp': ${LynJson.quote(comp.name)}}, [$kids])";
      }
      return 'Html.fragment([$kids])';
    }

    if (el.isComponent) {
      return _emitComponentCall(el, isStatic: false);
    }

    final permAttr = el.attr('permission');
    final attrEntries = <String>[];
    var needsElId = false;
    var elId = -1;

    int ensureElId() {
      if (!needsElId) {
        needsElId = true;
        elId = plan.elSeq++;
      }
      return elId;
    }

    if (isRoot && comp.isInteractive) {
      plan.rootTagged = true;
      attrEntries.add("'data-pe-id': __lynId");
      attrEntries.add("'data-pe-comp': ${LynJson.quote(comp.name)}");
    }

    for (final a in el.attrs) {
      if (a.name == 'permission') continue; // Stripped from SSR HTML!
      if (a.isEvent && a.isExpr) {
        final id = ensureElId();
        plan.events.add(EventBind(id, a.eventName, a.value ?? ''));
        continue;
      }
      if (a.isBoolShorthand) {
        attrEntries.add('${LynJson.quote(a.name)}: true');
      } else if (a.isExpr) {
        final code = a.value ?? 'null';
        if (comp.isInteractive &&
            (_refsAny(code, reactive) || code.contains('Page.path'))) {
          final id = ensureElId();
          plan.attrs.add(AttrBind(id, a.name, code));
        }
        attrEntries.add('${LynJson.quote(a.name)}: ${_replaceStaticJsx(code)}');
      } else {
        attrEntries.add('${LynJson.dartQuote(a.name)}: ${LynJson.dartQuote(_decodeJsxEntities(a.value ?? ''))}');
      }
    }

    if (needsElId) {
      attrEntries.add("'data-pe-e': '$elId'");
    }

    final attrsMap = '<String, dynamic>{${attrEntries.join(', ')}}';
    final kids = el.children
        .map((c) => _emitComponentNode(c, comp, plan, reactive))
        .join(', ');
    final call = 'Html.element(${LynJson.quote(el.tag)}, $attrsMap, [$kids])';

    if (permAttr != null && permAttr.value != null) {
      final permExpr = permAttr.isExpr
          ? _replaceStaticJsx(permAttr.value!)
          : LynJson.quote(permAttr.value!);
      return '(isAllowed($permExpr) ? $call : LynNode.empty)';
    }
    return call;
  }

  String _emitComponentCall(JsxElement el, {required bool isStatic}) {
    final permAttr = el.attr('permission');
    final propsParts = <String>[];
    for (final a in el.attrs) {
      if (a.name == 'permission' || a.name == 'key') continue;
      if (a.isBoolShorthand) {
        propsParts.add('${LynJson.quote(a.name)}: true');
      } else if (a.isExpr) {
        propsParts.add('${LynJson.quote(a.name)}: ${_replaceStaticJsx(a.value ?? 'null')}');
      } else {
        propsParts.add('${LynJson.quote(a.name)}: ${LynJson.quote(a.value ?? '')}');
      }
    }
    if (el.children.isNotEmpty) {
      final kids = el.children.map(_emitStaticNode).join(', ');
      propsParts.add("'children': Html.fragment([$kids])");
    }
    final call =
        'renderComponent(${LynJson.quote(el.tag)}, <String, dynamic>{${propsParts.join(', ')}})';
    if (permAttr != null && permAttr.value != null) {
      final permExpr = permAttr.isExpr
          ? _replaceStaticJsx(permAttr.value!)
          : LynJson.quote(permAttr.value!);
      return '(isAllowed($permExpr) ? $call : LynNode.empty)';
    }
    return call;
  }

  static bool _looksLikeListOrBlock(String code) =>
      RegExp(r'\b(map|filter|where|range|slice|chunk|flatten)\s*\(').hasMatch(code) ||
      code.contains('?');

  static bool _refsAny(String code, Set<String> vars) {
    for (final m in RegExp(r'\b([A-Za-z_][A-Za-z0-9_]*)\b').allMatches(code)) {
      if (vars.contains(m.group(1))) return true;
    }
    return false;
  }

  static (String, String, String)? _matchDecl(String st) {
    var clean = st.trim();
    if (clean.endsWith(';')) clean = clean.substring(0, clean.length - 1).trim();
    final m = RegExp(
      r'^(final|var|late\s+final|late\s+var|(?:final\s+)?[A-Za-z_][A-Za-z0-9_.<>?,\s]*?)\s+([A-Za-z_][A-Za-z0-9_]*)\s*=\s*([\s\S]+)$',
    ).firstMatch(clean);
    if (m == null) return null;
    final t = m.group(1)!.trim();
    if (const {'return', 'if', 'else', 'for', 'while', 'switch'}.contains(t)) {
      return null;
    }
    return (t, m.group(2)!.trim(), m.group(3)!.trim());
  }

  static String _cleanVarDeclType(String raw) {
    final t = raw.trim();
    if (t == 'final' || t == 'var') return 'var';
    if (t.startsWith('final ')) return t.substring(6).trim();
    return t;
  }

  static String _formatParams(List<ParamDef> params) {
    final pos = <String>[];
    final optPos = <String>[];
    final named = <String>[];
    for (final p in params) {
      final type = p.type == 'dynamic' ? 'dynamic' : p.type;
      var sig = '$type ${p.name}';
      if (p.isRequired) sig = 'required $sig';
      if (p.defaultExpr != null) sig += ' = ${p.defaultExpr}';
      if (p.isNamed) {
        named.add(sig);
      } else if (p.isOptionalPositional) {
        optPos.add(sig);
      } else {
        pos.add(sig);
      }
    }
    final all = [...pos];
    if (optPos.isNotEmpty) all.add('[${optPos.join(', ')}]');
    if (named.isNotEmpty) all.add('{${named.join(', ')}}');
    return all.join(', ');
  }

  static String _defaultForType(String type) {
    switch (type.trim()) {
      case 'int':
        return '0';
      case 'double':
        return '0.0';
      case 'num':
        return '0';
      case 'bool':
        return 'false';
      case 'String':
        return "''";
      case 'Dict':
      case 'Map<String, dynamic>':
        return '<String, dynamic>{}';
      case 'List<Dict>':
      case 'List<Map<String, dynamic>>':
        return '<Map<String, dynamic>>[]';
      case 'List<String>':
        return '<String>[]';
      case 'List<int>':
        return '<int>[]';
      case 'List<dynamic>':
      case 'List':
        return '<dynamic>[]';
      case 'LynNode':
        return 'LynNode.empty';
      default:
        return 'null';
    }
  }
}

class HtmlEscape {
  static String escapeText(String raw) => raw
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
}
