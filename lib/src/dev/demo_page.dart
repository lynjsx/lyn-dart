/// The program that shows a demo, in a process of its own: see `remote_demo.dart`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../core/page.dart';
import '../runtime/browser_runtime.dart';
import '../runtime/component_context.dart';
import '../runtime/lyn_node.dart';
import 'process_group.dart';

/// Prints the page of the component Demo. [args]: the folder with the browser's files, and the title.
void runDemo(List<String> args, Map<String, LynNode Function([Map<String, dynamic>?])> components, Map<String, String> js) {
  ProcessGroup.own();
  BrowserRuntime.setDistDir(args[0]);
  try {
    final page = runZoned(() => Page.runScoped(() => _page(args[1], components, js)),
        zoneSpecification: ZoneSpecification(print: (_, __, ___, ____) {})); // (it would come before the doctype)
    stdout.add(utf8.encode(page));
    stdout.flush().whenComplete(() => exit(0));
  } catch (e) {
    stderr.writeln('$e');
    stderr.flush().whenComplete(() => exit(1));
  }
}

String _page(String title, Map<String, LynNode Function([Map<String, dynamic>?])> components, Map<String, String> js) {
  final context = ComponentContext(
    defaultTitle: title,
    componentJsMap: js,
    componentLookup: (name, props) => components[name]?.call(props) ?? LynNode.empty,
  );
  return ComponentContext.runScoped(context, () {
    final html = context.renderDocument(bodyHtml: components['Demo']!(const {}).html, navigation: 'mpa');
    // The frame has no address of its own that Studio's files could be loaded from
    return html
        .replaceAllMapped(RegExp(r'<script src="/_lyn/assets/([a-z]+)\.js\?v=[^"]*"( data-lyn-runtime)?></script>'),
            (m) => '<script${m[2] ?? ''}>\n${BrowserRuntime.escapeScriptBody(BrowserRuntime.assetJs(m[1]!))}</script>')
        .replaceFirst('<body>', '<body style="margin:0;padding:16px;background:#f8fafc;font-family:ui-sans-serif,system-ui,sans-serif">');
  });
}
