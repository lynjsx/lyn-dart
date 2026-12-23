/// AST nodes for JSX markup embedded in .lynd Dart source files.
library;

class JsxAttr {
  final String name;
  final String? value; // literal text or Dart expression code
  final bool isExpr;
  final bool isBoolShorthand;
  final int line;
  final int col;

  /// The line where [value] begins, when it is code.
  final int codeLine;

  const JsxAttr({
    required this.name,
    this.value,
    this.isExpr = false,
    this.isBoolShorthand = false,
    this.line = 1,
    this.col = 1,
    int? codeLine,
  }) : codeLine = codeLine ?? line;

  bool get isEvent =>
      name.length > 2 &&
      name.startsWith('on') &&
      name.codeUnitAt(2) >= 65 &&
      name.codeUnitAt(2) <= 90;

  String get eventName {
    final lower = name.substring(2).toLowerCase();
    return lower == 'doubleclick' ? 'dblclick' : lower;
  }
}

sealed class JsxNode {
  final int line;
  final int col;
  const JsxNode(this.line, this.col);
}

class JsxElement extends JsxNode {
  final String tag; // '' for fragment <>...</>
  final List<JsxAttr> attrs;
  final List<JsxNode> children;
  final bool selfClosing;

  const JsxElement({
    required this.tag,
    required this.attrs,
    required this.children,
    this.selfClosing = false,
    int line = 1,
    int col = 1,
  }) : super(line, col);

  bool get isFragment => tag.isEmpty;

  static const _asksComponent = 'component';

  /// What the server asks before it renders the element: its `permission="..."`, and whether a component with a guard of its
  /// own ([guarded]) lets the visitor in. Without that, what stands inside isn't rendered either.
  Iterable<JsxAttr> conditions(Set<String> guarded) => [
        for (final a in attrs) if (a.name == 'permission') a,
        if (isComponent && guarded.contains(tag)) _gate,
      ];
  JsxAttr get _gate => _gates[this] ??= JsxAttr(name: _asksComponent, value: tag, line: line, col: col);
  static final Expando<JsxAttr> _gates = Expando();

  /// The condition as Dart.
  static String conditionCode(JsxAttr a) {
    if (a.name == _asksComponent) return "mayRender('${a.value}')";
    return a.isExpr ? 'isAllowed(${a.value})' : "isAllowed(r'''${a.value}''')";
  }

  bool get isComponent =>
      tag.isNotEmpty &&
      tag.codeUnitAt(0) >= 65 &&
      tag.codeUnitAt(0) <= 90;

  JsxAttr? attr(String name) {
    for (final a in attrs) {
      if (a.name == name) return a;
    }
    return null;
  }
}

class JsxText extends JsxNode {
  final String text;
  const JsxText(this.text, {int line = 1, int col = 1}) : super(line, col);
}

class JsxExpr extends JsxNode {
  final String code;

  /// The line where [code] begins, which can be below the `{`.
  final int codeLine;
  const JsxExpr(this.code, {int line = 1, int col = 1, int? codeLine})
      : codeLine = codeLine ?? line,
        super(line, col);
}
