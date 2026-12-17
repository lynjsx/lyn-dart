/// 1:1 Source map registry mapping generated .dart lines back to original .lynd source lines.
library;

class SourceMapEntry {
  final String generatedFile;
  final String sourceFile;
  final String displayPath;
  final List<int> lineMap;

  const SourceMapEntry({
    required this.generatedFile,
    required this.sourceFile,
    required this.displayPath,
    required this.lineMap,
  });

  int sourceLine(int generatedLine) =>
      generatedLine > 0 && generatedLine < lineMap.length
          ? lineMap[generatedLine]
          : 0;
}

class MappedFrame {
  final String sourceFile;
  final String displayPath;
  final int line;
  final String symbol;

  const MappedFrame({
    required this.sourceFile,
    required this.displayPath,
    required this.line,
    required this.symbol,
  });
}

class LynSourceMap {
  static final Map<String, SourceMapEntry> _byKey = {};

  static void register(
    String key,
    String sourceFile,
    String displayPath,
    List<int> lineMap,
  ) {
    _byKey[key] = SourceMapEntry(
      generatedFile: key,
      sourceFile: sourceFile,
      displayPath: displayPath,
      lineMap: lineMap,
    );
  }

  static void unregister(String key) => _byKey.remove(key);

  static void clear() => _byKey.clear();

  static SourceMapEntry? lookup(String key) => _byKey[key];

  /// The entry of a generated file, given its path.
  static SourceMapEntry? forFile(String path) => _byKey[path.split(RegExp(r'[/\\]')).last];

  /// Attempts to map a Dart stack trace back to the first matching `.lynd` source location.
  static MappedFrame? mapStackTrace(StackTrace trace) {
    final lines = trace.toString().split('\n');
    final frameRe = RegExp(r'#\d+\s+([^\s(]+).*?\((?:file://)?([^()]+?):(\d+)(?::\d+)?\)');
    for (final raw in lines) {
      final m = frameRe.firstMatch(raw);
      if (m == null) continue;
      final symbol = m.group(1) ?? '';
      final fileRef = m.group(2) ?? '';
      final genLine = int.tryParse(m.group(3) ?? '') ?? 0;
      for (final entry in _byKey.values) {
        if (fileRef.endsWith(entry.generatedFile) ||
            fileRef.contains(entry.generatedFile)) {
          final srcLine = entry.sourceLine(genLine);
          if (srcLine > 0) {
            return MappedFrame(
              sourceFile: entry.sourceFile,
              displayPath: entry.displayPath,
              line: srcLine,
              symbol: symbol,
            );
          }
        }
      }
    }
    return null;
  }
}
