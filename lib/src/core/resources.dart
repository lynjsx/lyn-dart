/// The pages of Studio and the admin console, which are files of the framework.
library;

import 'dart:io';
import '../runtime/browser_runtime.dart';

class Resources {
  /// The file [path] below `lib/src`: from the framework's folder, or, for a built app, from the folder it stands in.
  static String? read(String path) {
    final dist = BrowserRuntime.resolveDistDir();
    final home = Platform.environment['LYN_DART_HOME'];
    final program = File.fromUri(Platform.script).parent.path;
    for (final root in [
      if (dist != null) Directory(dist).parent.parent.path,
      if (home != null && home.isNotEmpty) home,
      program,
      '$program/..',
      Directory.current.path,
    ]) {
      final f = File('$root/lib/src/$path');
      if (f.existsSync()) return f.readAsStringSync();
    }
    return null;
  }

  /// [html] with its `__NAME__` places filled, or a page that says which folder is missing.
  static String page(String path, Map<String, String> places) {
    final html = read(path);
    if (html == null) {
      return '<!doctype html><title>Lyn</title><p>The file <code>lib/src/$path</code> of lyn-dart is missing here. '
          'Copy that folder next to the app: see the guide "Building and Deploying".</p>';
    }
    return html.replaceAllMapped(RegExp(places.keys.map(RegExp.escape).join('|')), (m) => places[m[0]]!);
  }
}
