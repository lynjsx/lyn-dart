/// Compiles a single .lynd source file into Dart SSR code + tree-shaken JS island bundles + 1:1 line map.
library;

import 'dart:io';
import '../core/crypto.dart';
import '../core/json_util.dart';
import 'analyzer.dart';
import 'component_compiler.dart';
import 'dart_emitter.dart';
import 'js_source_map.dart';

class CompiledFile {
  final String file;
  final String className;
  final String hash;
  final String dartCode;
  final Map<String, String> jsComponents;
  final Map<String, CompMeta> meta;
  final Analysis analysis;
  final List<int> lineMap;

  /// Components with markup in them that the component around them keeps alive: (the component, the line)
  final List<(String, int)> aliveIn;

  const CompiledFile({
    required this.file,
    required this.className,
    required this.hash,
    required this.dartCode,
    required this.jsComponents,
    required this.meta,
    required this.analysis,
    required this.lineMap,
    this.aliveIn = const [],
  });

  int sourceLine(int generatedLine) =>
      generatedLine > 0 && generatedLine < lineMap.length
          ? lineMap[generatedLine]
          : 0;
}

class FileCompiler {
  static CompiledFile compileSource(
    String source, {
    String file = '<eval>',
    String? className,
    Set<String> extraServerFns = const {},
    Set<String> guardedComponents = const {},
  }) {
    final hash = sha1Hex(source);
    final cls = (className != null && className.trim().isNotEmpty)
        ? className.trim()
        : 'LynCompiled_${sha1Hex('$file\u0000$hash').substring(0, 12)}';

    final analysis = Analyzer(source, file).analyze();
    final emitted = DartEmitter(analysis, cls, serverFns: extraServerFns, guarded: guardedComponents).emit();
    final meta = emitted.components.map((name, c) => MapEntry(name, c.meta));

    final metaBlock = _emitMetaMethods(meta);
    final dartCode = emitted.dartCode.replaceFirst(
      '  // __LYN_META_SLOT__',
      metaBlock,
    );

    final lineMap = buildLineMap(emitted.lineMarks, dartCode);
    return CompiledFile(
      file: file,
      className: cls,
      hash: hash,
      dartCode: dartCode,
      jsComponents: emitted.components.map((name, c) => MapEntry(name, c.js)),
      meta: meta,
      analysis: analysis,
      lineMap: lineMap,
      aliveIn: [for (final c in emitted.components.values) ...c.aliveIn],
    );
  }

  static CompiledFile compileFile(
    String path, {
    String? className,
    Set<String> extraServerFns = const {},
  }) {
    final abs = File(path).absolute.path;
    final src = File(abs).readAsStringSync();
    return compileSource(
      src,
      file: abs,
      className: className,
      extraServerFns: extraServerFns,
    );
  }

  /// The JavaScript of the components of [cf] that have handlers, with source maps, for `lynd serve`: [JsSourceMap].
  static Map<String, String> withSourceMaps(
    CompiledFile cf,
    String source, {
    Set<String> extraServerFns = const {},
    Set<String> guardedComponents = const {},
  }) {
    if (!JsSourceMap.usable(source) || cf.jsComponents.values.every((js) => js.isEmpty)) return const {};
    final emitted =
        DartEmitter(Analyzer(source, cf.file).analyze(), cf.className, serverFns: extraServerFns, guarded: guardedComponents, marks: true)
            .emit();
    return {
      for (final MapEntry(key: name, value: c) in emitted.components.entries)
        if (JsSourceMap.finish(c.js, cf.jsComponents[name]!, component: name, file: cf.file, source: source, functions: c.marked)
            case final js?)
          name: js,
    };
  }

  static List<int> buildLineMap(List<LineMark> marks, String dartCode) {
    var lines = 1;
    for (var i = 0; i < dartCode.length; i++) {
      if (dartCode.codeUnitAt(i) == 10) lines++;
    }
    final map = List<int>.filled(lines + 1, 0);
    for (var k = 0; k < marks.length; k++) {
      final m = marks[k];
      final end = k + 1 < marks.length ? marks[k + 1].genLine : lines + 1;
      for (var g = m.genLine; g < end && g <= lines; g++) {
        map[g] = m.srcLine == 0
            ? 0
            : (m.linear ? m.srcLine + (g - m.genLine) : m.srcLine);
      }
    }
    return map;
  }

  static String _emitMetaMethods(Map<String, CompMeta> meta) {
    final sb = StringBuffer();
    sb.writeln('  static List<String> __metaModules(String name) {');
    sb.writeln('    switch (name) {');
    meta.forEach((k, v) {
      final items = v.modules.map(LynJson.quote).join(', ');
      sb.writeln('      case ${LynJson.quote(k)}: return const [$items];');
    });
    sb.writeln('      default: return const [];');
    sb.writeln('    }');
    sb.writeln('  }');
    sb.writeln();
    sb.writeln('  static List<String> __metaDart(String name) {');
    sb.writeln('    switch (name) {');
    meta.forEach((k, v) {
      final items = v.dartHelpers.map(LynJson.quote).join(', ');
      sb.writeln('      case ${LynJson.quote(k)}: return const [$items];');
    });
    sb.writeln('      default: return const [];');
    sb.writeln('    }');
    sb.writeln('  }');
    return sb.toString();
  }
}
