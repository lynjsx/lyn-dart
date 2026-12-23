/// Emits strongly-typed Dart SSR classes extending LynBase + deterministic BindingPlans + 1:1 LineMarks.
library;

import '../core/json_util.dart';
import 'analyzer.dart';
import 'component_compiler.dart';
import 'jsx_ast.dart';

class LineMark {
  final int genLine;
  final int srcLine;
  final bool linear;
  const LineMark(this.genLine, this.srcLine, this.linear);
}

class DartEmitResult {
  final String className;
  final String dartCode;
  final Map<String, CompiledComponent> components;
  final List<LineMark> lineMarks;

  const DartEmitResult({
    required this.className,
    required this.dartCode,
    required this.components,
    required this.lineMarks,
  });
}

class DartEmitter {
  final Analysis _analysis;
  final String _className;
  final Set<String> _serverFns;
  final Map<String, CompiledComponent> _components = {};

  /// The components of the project with @Auth or @Permission.
  final Set<String> guarded;

  /// [serverFns]: the functions of other files, which handlers can call too. [guarded]: the guarded components there.
  DartEmitter(this._analysis, this._className, {Set<String> serverFns = const {}, Set<String> guarded = const {}})
      : _serverFns = {..._analysis.functions.map((f) => f.name), ...serverFns},
        guarded = {...guarded, ..._analysis.components.where((c) => c.isGuarded).map((c) => c.name)};

  /// Says in generated code which line of the .lynd file what follows is from; 0: none, Lyn wrote it. [linear]: the lines
  /// after it are from the lines after that one. [_resolve] takes the marks out again.
  static String at(int sourceLine, {bool linear = true}) => '\u0001${linear ? '' : '-'}$sourceLine\u0002';

  static final _markRe = RegExp('\u0001(-?)([0-9]+)\u0002');

  void _mark(StringBuffer sb, int sourceLine, bool linear) => sb.write(at(sourceLine, linear: linear));

  /// The code without its marks, and the line that each of its lines is from. Where a mark names another line than the one
  /// the code is at, a new line begins.
  static (String, List<LineMark>) _resolve(String marked) {
    final out = StringBuffer();
    final marks = <LineMark>[];
    var gen = 1, src = 0, linear = false, empty = true;
    void text(String t) {
      var from = 0;
      for (var end = t.indexOf('\n'); end >= 0; end = t.indexOf('\n', from)) {
        from = end + 1;
        gen++;
        if (linear && src > 0) src++;
        empty = true;
      }
      if (t.substring(from).trim().isNotEmpty) empty = false;
      out.write(t);
    }

    var pos = 0;
    for (final m in _markRe.allMatches(marked)) {
      text(marked.substring(pos, m.start));
      pos = m.end;
      final to = int.parse(m[2]!), toLinear = m[1]!.isEmpty;
      if (to == src && toLinear == linear) continue;
      if (to != src && !empty) {
        out.write('\n');
        gen++;
        empty = true;
      }
      src = to;
      linear = toLinear;
      if (marks.isNotEmpty && marks.last.genLine == gen) marks.removeLast();
      marks.add(LineMark(gen, src, linear));
    }
    text(marked.substring(pos));
    return (out.toString(), marks);
  }

  DartEmitResult emit() {
    final sb = StringBuffer();
    _mark(sb, 0, false);
    sb.writeln('// Generated from ${_analysis.file} by lyn-dart (.lynd) compiler.');
    sb.writeln('// ignore_for_file: unused_import, unused_local_variable, unused_element, unnecessary_cast, non_constant_identifier_names, prefer_typing_uninitialized_variables, dead_code, unnecessary_null_comparison');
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
    for (final (i, imp) in _analysis.imports.indexed) {
      final norm = imp.trim().replaceAll('"', "'");
      if (emittedImports.add(norm)) {
        _mark(sb, _analysis.importLines[i], true);
        sb.writeln(imp);
      }
    }
    _mark(sb, 0, false);
    sb.writeln();

    // Top-level classes / typedefs / fields outside the generated class
    final outerDecls = <(int, String)>[];
    final fieldDecls = <(int, String)>[];
    for (final (i, text) in _analysis.topDecls.indexed) {
      final (line, annotations) = _analysis.declStarts[i];
      final d = (line, '$annotations$text');
      if (RegExp(r'^(?:(?:abstract|base|final|interface|sealed|mixin)\s+)*(class|enum|mixin|extension|typedef)\b')
          .hasMatch(text)) {
        outerDecls.add(d);
      } else {
        fieldDecls.add(d);
      }
    }
    for (final (line, code) in [...outerDecls, ...fieldDecls]) {
      _mark(sb, line, true);
      sb.writeln(code);
    }
    _mark(sb, 0, false);
    if (outerDecls.isNotEmpty) sb.writeln();
    if (fieldDecls.isNotEmpty) sb.writeln();

    sb.writeln('class $_className extends LynBase {');

    for (final fn in _analysis.functions) {
      _emitFunction(sb, fn);
      _mark(sb, 0, false);
      sb.writeln();
    }

    for (final comp in _analysis.components) {
      _emitComponent(sb, comp);
      _mark(sb, 0, false);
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

    final (code, marks) = _resolve(sb.toString());
    return DartEmitResult(
      className: _className,
      dartCode: code,
      components: _components,
      lineMarks: marks,
    );
  }

  /// The annotations that aren't Lyn's: Dart's compiler says which don't exist.
  void _emitAnnotations(StringBuffer sb, List<OtherAnn> annotations) {
    for (final a in annotations) {
      _mark(sb, a.line, true);
      sb.writeln('  ${a.text}');
    }
  }

  void _emitFunction(StringBuffer sb, FnDef fn) {
    final paramsStr = _formatParams(fn.params);
    final body = replaceStaticJsx(fn.body);
    _emitAnnotations(sb, fn.annotations);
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

  void _emitComponent(StringBuffer sb, CompDef comp) {
    final compiled = ComponentCompiler(_analysis, comp, _serverFns, this).compile();
    _components[comp.name] = compiled;

    _emitAnnotations(sb, comp.annotations);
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
      sb.writeln('    final ${p.type} ${p.name} = prop<${p.type}>(__p, ${LynJson.quote(p.name)}, $defExpr);');
    }
    for (final line in compiled.before) {
      sb.writeln('    $line');
    }
    _mark(sb, comp.bodyLine, true);
    sb.writeln('    ${compiled.body}');
    _mark(sb, 0, false);
    sb.writeln('  }');
  }

  /// [code] with its markup as calls that render it, and marks where what stands in the markup is from another line.
  String replaceStaticJsx(String code) => code.replaceAllMapped(
        RegExp(r'__lyn_jsx__\((\d+)\)(\n*)'),
        (m) {
          final node = _analysis.jsxNodes[int.parse(m.group(1)!)];
          return '${staticNode(node)}${at(node.line + m.group(2)!.length)}';
        },
      );

  /// The code of a JsxExpr or JsxAttr, when the component changed it.
  final Map<Object, String> edited = Map.identity();

  static String decodeEntities(String s) => s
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

  /// Markup the server renders, without what makes it alive.
  String staticNode(JsxNode node) {
    if (node is JsxText) return textNode(node);
    if (node is JsxExpr) return _code(edited[node] ?? node.code, node.codeLine);
    final el = node as JsxElement;
    if (el.isFragment) return 'Html.fragment([${el.children.map(staticNode).join(', ')}])';
    if (el.isComponent) return componentCall(el, staticNode);
    final attrs = [
      for (final a in el.attrs)
        if (a.name != 'permission' && !a.isEvent) attrEntry(a),
    ];
    return ifAllowed(
        el, 'Html.element(${LynJson.quote(el.tag)}, <String, dynamic>{${attrs.join(', ')}}, [${el.children.map(staticNode).join(', ')}])');
  }

  String textNode(JsxText node) => 'LynNode(${LynJson.dartQuote(HtmlEscape.escapeText(decodeEntities(node.text)))})';

  String componentCall(JsxElement el, String Function(JsxNode) child) {
    final propsParts = <String>[];
    for (final a in el.attrs) {
      if (a.name == 'permission' || a.name == 'key') continue;
      if (a.isBoolShorthand) {
        propsParts.add('${LynJson.quote(a.name)}: true');
      } else if (a.isExpr) {
        propsParts.add('${LynJson.quote(a.name)}: ${attrCode(a)}');
      } else {
        propsParts.add('${LynJson.quote(a.name)}: ${LynJson.dartQuote(a.value ?? '')}');
      }
    }
    if (el.children.isNotEmpty) {
      propsParts.add("'children': Html.fragment([${el.children.map(child).join(', ')}])");
    }
    return ifAllowed(el, 'renderComponent(${LynJson.quote(el.tag)}, <String, dynamic>{${propsParts.join(', ')}})');
  }

  /// The Dart of an attribute's `{...}`.
  String attrCode(JsxAttr a) => _code(edited[a] ?? a.value ?? 'null', a.codeLine);

  /// (A comment behind it ends with its line, and not with what is written after it.)
  String _code(String code, int line) => '${at(line)}${replaceStaticJsx(code)}${code.contains('//') ? '\n' : ''}';

  /// `"class": "card"`: an attribute as the server writes it.
  String attrEntry(JsxAttr a) {
    if (a.isBoolShorthand) return '${LynJson.quote(a.name)}: true';
    if (a.isExpr) return '${LynJson.quote(a.name)}: ${attrCode(a)}';
    return '${LynJson.dartQuote(a.name)}: ${LynJson.dartQuote(decodeEntities(a.value ?? ''))}';
  }

  /// [call], which renders [el], only for who has its permission="...", and may see it if it is a component with a guard.
  /// Such a component renders what it shows to others without what stands inside it.
  String ifAllowed(JsxElement el, String call) {
    final permission = el.attr('permission');
    if (el.isComponent && guarded.contains(el.tag)) {
      call = "(mayRender('${el.tag}') ? $call : renderComponent('${el.tag}'))";
    }
    if (permission == null || permission.value == null) return call;
    final key = permission.isExpr ? attrCode(permission) : LynJson.quote(permission.value!);
    return '(isAllowed($key) ? $call : LynNode.empty)';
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
