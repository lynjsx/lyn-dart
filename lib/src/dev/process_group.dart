/// The process groups of Unix, which Dart's own library doesn't know: to stop a program with all that it started.
library;

import 'dart:ffi';
import 'dart:io';

abstract final class ProcessGroup {
  /// Makes this process the leader of a group of its own.
  static void own() {
    if (Platform.isWindows) return;
    DynamicLibrary.process().lookupFunction<Int32 Function(), int Function()>('setsid')();
  }

  /// Stops the process [pid] with its group, if it leads one.
  static void kill(int pid) {
    if (!Platform.isWindows) {
      DynamicLibrary.process().lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>('kill')(-pid, 9);
    }
    Process.killPid(pid, ProcessSignal.sigkill);
  }
}
