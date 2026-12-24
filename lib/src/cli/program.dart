/// How this command is started again, for what needs a process of its own.
library;

import 'dart:io';

/// The Dart VM with the script that runs, or the compiled program. (Of the isolate that `main` runs in: others have a script
/// of their own.)
List<String> get thisProgram {
  final script = Platform.script.toFilePath();
  return RegExp(r'\.(dart|snapshot|dill|jit)$').hasMatch(script)
      ? [Platform.resolvedExecutable, ...Platform.executableArguments, script]
      : [Platform.resolvedExecutable];
}
