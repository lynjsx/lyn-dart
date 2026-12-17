/// Trusted HTML node wrapper returned by .lynd components.
library;

class LynNode {
  final String html;

  const LynNode(this.html);

  static const LynNode empty = LynNode('');

  static LynNode raw(String html) => LynNode(html);

  @override
  String toString() => html;

  @override
  bool operator ==(Object other) => other is LynNode && other.html == html;

  @override
  int get hashCode => html.hashCode;
}
