/// Emits minimal __lyn.register(...) JS bundles for interactive .lynd components (0 bytes for static).
library;

import 'dart:collection';
import 'dart:convert';
import '../core/errors.dart';
import '../core/json_util.dart';
import 'analyzer.dart';
import 'dart_emitter.dart';
import 'dart_to_js.dart';

class CompMeta {
  final bool interactive;
  final List<String> modules;
  final List<String> dartHelpers;
  final int jsBytes;

  const CompMeta({
    required this.interactive,
    required this.modules,
    required this.dartHelpers,
    required this.jsBytes,
  });
}

class JsEmitResult {
  final Map<String, String> components;
  final Map<String, CompMeta> meta;

  const JsEmitResult(this.components, this.meta);
}

class JsEmitter {
  static const List<String> _callOptions = [
    'method', 'body', 'headers', 'credentials', 'lazy',
  ];

  final Analysis _analysis;
  final Map<String, BindingPlan> _plans;
  final Set<String> _extraServerFns;

  JsEmitter(this._analysis, this._plans, {Set<String> extraServerFns = const {}})
      : _extraServerFns = extraServerFns;

  JsEmitResult emit() {
    final serverFns = {
      ..._analysis.functions.map((f) => f.name),
      ..._extraServerFns,
    };
    final compJs = <String, String>{};
    final compMeta = <String, CompMeta>{};

    for (final comp in _analysis.components) {
      try {
        _emitComponent(comp, serverFns, compJs, compMeta);
      } on UnsupportedCodeException catch (u) {
        throw _unsupportedAt(comp, u);
      }
    }
    return JsEmitResult(compJs, compMeta);
  }

  CompileError _unsupportedAt(CompDef comp, UnsupportedCodeException u) {
    final lines = _analysis.rawSource.split('\n');
    final from = (comp.line - 1).clamp(0, lines.length);
    for (var pass = 0; pass < 2; pass++) {
      for (var l = pass == 0 ? from : 0; l < lines.length; l++) {
        final col = lines[l].indexOf(u.needle);
        if (col >= 0) {
          return CompileError(u.message, _analysis.file, l + 1, col + 1);
        }
      }
    }
    return CompileError(u.message, _analysis.file, comp.line < 1 ? 1 : comp.line, 1);
  }

  void _emitComponent(
    CompDef comp,
    Set<String> serverFns,
    Map<String, String> compJs,
    Map<String, CompMeta> compMeta,
  ) {
    final plan = _plans[comp.name];
    if (plan == null || !comp.isInteractive) {
      compJs[comp.name] = '';
      compMeta[comp.name] = const CompMeta(
        interactive: false,
        modules: [],
        dartHelpers: [],
        jsBytes: 0,
      );
      return;
    }

    final d2j = DartToJs(
      jsxNodes: _analysis.jsxNodes,
      stateVars: plan.stateVars,
      derivedVars: plan.derivedVars,
      propVars: {
        ...plan.propVars,
        ...comp.wholeReads,
        ...comp.minimalReads.keys,
      },
      callVars: plan.callVars,
      destructuredCallVars: plan.destructuredCallVars,
      serverFns: serverFns,
      localFns: {for (final lf in comp.localFns) lf.name: lf},
    );

    final modules = SplayTreeSet<String>();
    final defParts = <String>[];

    if (comp.contextVars.isNotEmpty) {
      modules.add('context');
      final cp = comp.contextVars.map(
        (cv) => '${LynJson.quote(cv.name)}: ${LynJson.quote(Analyzer.unquote(cv.keyCode))}',
      );
      defParts.add('context: { ${cp.join(', ')} }');
    }

    if (comp.liveVars.isNotEmpty) {
      modules.add('live');
      modules.add('server');
    }

    if (comp.callSpecs.isNotEmpty) {
      modules.add('call');
      final callObjs = <String>[];
      for (final cs in comp.callSpecs) {
        final fields = <String>[];
        if (cs.destructuredVars.isNotEmpty) {
          final vMap = <String>[];
          for (final slot in const ['data', 'status', 'error', 'loading', 'progress']) {
            final vn = cs.destructuredVars[slot];
            if (vn != null) {
              vMap.add('${LynJson.quote(slot)}: ${LynJson.quote(vn)}');
            }
          }
          fields.add('vars: { ${vMap.join(', ')} }');
        } else {
          final vn = cs.varName;
          fields.add(
            'vars: { "data": ${LynJson.quote('${vn}_data')}, "status": ${LynJson.quote('${vn}_status')}, "error": ${LynJson.quote('${vn}_error')}, "loading": ${LynJson.quote('${vn}_loading')}, "progress": ${LynJson.quote('${vn}_progress')} }',
          );
        }
        if (cs.isCallback) {
          final h = d2j.emitHandler(cs.targetCode, '...__args');
          final code = h.code.startsWith('async ') ? h.code : 'async ${h.code}';
          fields.add('fn: $code');
          final lazyOpt = cs.options['lazy'];
          if (lazyOpt != null) {
            fields.add('lazy: (s, p) => (${d2j.emitExpr(lazyOpt)})');
          }
        } else {
          fields.add('url: (s, p) => (${d2j.emitExpr(cs.targetCode)})');
          for (final opt in _callOptions) {
            final ov = cs.options[opt];
            if (ov != null) {
              fields.add('$opt: (s, p) => (${d2j.emitExpr(ov)})');
            }
          }
        }
        callObjs.add('{ ${fields.join(', ')} }');
      }
      defParts.add('calls: [ ${callObjs.join(', ')} ]');
    }

    if (plan.events.isNotEmpty) {
      final evs = plan.events.map((ev) {
        final h = d2j.emitHandler(ev.code, ev.event == 'mount' ? 'el' : 'e');
        return '{ el: ${ev.el}, event: ${LynJson.quote(ev.event)}, fn: ${h.code} }';
      });
      defParts.add('events: [ ${evs.join(', ')} ]');
    }

    if (plan.texts.isNotEmpty) {
      final txs = plan.texts.map(
        (tx) => '${LynJson.quote(tx.slot.toString())}: (s, p) => (${d2j.emitExpr(tx.code)})',
      );
      defParts.add('texts: { ${txs.join(', ')} }');
    }

    if (plan.attrs.isNotEmpty) {
      final ats = plan.attrs.map(
        (at) => '{ el: ${at.el}, attr: ${LynJson.quote(at.attr)}, fn: (s, p) => (${d2j.emitExpr(at.code)}) }',
      );
      defParts.add('attrs: [ ${ats.join(', ')} ]');
    }

    if (plan.blocks.isNotEmpty) {
      modules.add('blocks');
      final bls = plan.blocks.map(
        (bl) => '${LynJson.quote(bl.slot.toString())}: (s, p) => (${d2j.emitExpr(bl.code)})',
      );
      defParts.add('blocks: { ${bls.join(', ')} }');
    }

    if (comp.pageBindings.isNotEmpty) {
      final pbs = <String>[];
      for (final pb in comp.pageBindings) {
        pbs.add('{ kind: ${LynJson.quote(pb.kind)}, fn: (s, p) => (${d2j.emitExpr(pb.exprCode)}) }');
        if (pb.kind == 'redirect') modules.add('nav');
      }
      defParts.add('page: [ ${pbs.join(', ')} ]');
    }

    if (comp.usesPagePath) {
      modules.add('nav');
      defParts.add('nav: true');
    }
    if (comp.usesNav) modules.add('nav');
    modules.addAll(d2j.usedModules);

    final regJs = '__lyn.register(${LynJson.quote(comp.name)}, { ${defParts.join(', ')} });\n';
    final modList = modules.toList();
    final dartList = d2j.usedDart.toList()..sort();

    compJs[comp.name] = regJs;
    compMeta[comp.name] = CompMeta(
      interactive: true,
      modules: modList,
      dartHelpers: dartList,
      jsBytes: utf8.encode(regJs).length,
    );
  }
}
