/// Files that only this user can read, and locks that end with the process. Dart's own library has neither: it makes a file
/// readable by everybody before `chmod` can change that, and its locks are the process's, so that closing any other handle
/// of the file gives them up, and two isolates of one process don't keep each other out.
///
/// On Windows files are as the folder's rules say, and the locks are Dart's.
library;

import 'dart:ffi';
import 'dart:io';
import 'dart:convert';
import 'crypto.dart';

abstract final class PrivateFiles {
  static final DynamicLibrary _libc = DynamicLibrary.process();
  static final _malloc = _libc.lookupFunction<Pointer<Uint8> Function(Size), Pointer<Uint8> Function(int)>('malloc');
  static final _free = _libc.lookupFunction<Void Function(Pointer<Uint8>), void Function(Pointer<Uint8>)>('free');
  static final _open = _libc.lookupFunction<Int Function(Pointer<Uint8>, Int, VarArgs<(Int,)>), int Function(Pointer<Uint8>, int, int)>('open');
  static final _close = _libc.lookupFunction<Int Function(Int), int Function(int)>('close');
  static final _flock = _libc.lookupFunction<Int Function(Int, Int), int Function(int, int)>('flock');
  static final _mkdir = _libc.lookupFunction<Int Function(Pointer<Uint8>, Uint32), int Function(Pointer<Uint8>, int)>('mkdir');
  static final _chmod = _libc.lookupFunction<Int Function(Pointer<Uint8>, Uint32), int Function(Pointer<Uint8>, int)>('chmod');

  static final _kill = _libc.lookupFunction<Int Function(Int, Int), int Function(int, int)>('kill');

  /// Whether this user has a process with this number. On Windows that isn't known, and it says yes.
  static bool isRunning(int pid) => Platform.isWindows || pid > 0 && _kill(pid, 0) == 0;

  static const int _readWrite = 2;
  static final int _create = Platform.isMacOS ? 0x200 : 0x40;
  static final int _isNew = Platform.isMacOS ? 0x800 : 0x80;

  /// (a program that is started doesn't get the file, nor the lock on it)
  static final int _closeOnExec = Platform.isMacOS ? 0x1000000 : 0x80000;

  static int _withPath(String path, int Function(Pointer<Uint8> path) act) {
    final bytes = utf8.encode(path);
    final text = _malloc(bytes.length + 1);
    try {
      text.asTypedList(bytes.length + 1)
        ..setRange(0, bytes.length, bytes)
        ..[bytes.length] = 0;
      return act(text);
    } finally {
      _free(text);
    }
  }

  /// Makes the folder [path] if it isn't there. False when it can't be this user's alone: it is a link, or somebody else's.
  static bool folder(String path) {
    try {
      if (!Directory(path).existsSync()) {
        Directory(path).parent.createSync(recursive: true);
        Platform.isWindows ? Directory(path).createSync() : _withPath(path, (p) => _mkdir(p, 0x1c0));
      }
      if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.directory) return false;
      return Platform.isWindows || _withPath(path, (p) => _chmod(p, 0x1c0)) == 0; // (only its owner may do that)
    } on FileSystemException {
      return false;
    }
  }

  /// Writes a file that nobody sees half of, and that only this user can read from its first byte. False when it can't be.
  static bool write(String path, List<int> bytes) {
    final made = '${File(path).parent.path}/${randomHex(6)}.tmp';
    try {
      if (!Platform.isWindows) {
        final fd = _withPath(made, (p) => _open(p, _readWrite | _create | _isNew | _closeOnExec, 0x180));
        if (fd < 0) return false;
        _close(fd);
      }
      File(made)
        ..writeAsBytesSync(bytes)
        ..renameSync(path);
      return true;
    } on FileSystemException {
      delete(made);
      return false;
    }
  }

  static void delete(String path) {
    try {
      File(path).deleteSync();
    } on FileSystemException {
      // another process was faster
    }
  }

  /// Opens the file [path] and locks it. [HeldFile.isMissing] when it can't be opened, [HeldFile.isBusy] when somebody has it.
  static HeldFile lock(String path, {bool create = true, bool isNew = false, bool shared = false}) {
    if (Platform.isWindows) return _windowsLock(path, create: create, shared: shared);
    final fd = _withPath(path, (p) => _open(p, _readWrite | (create ? _create : 0) | (isNew ? _isNew : 0) | _closeOnExec, 0x180));
    if (fd < 0) return const HeldFile._(HeldFile._missing, null);
    if (_flock(fd, (shared ? 1 : 2) | 4) == 0) return HeldFile._(fd, null);
    _close(fd);
    return const HeldFile._(HeldFile._busy, null);
  }

  static HeldFile _windowsLock(String path, {required bool create, required bool shared}) {
    if (!create && !File(path).existsSync()) return const HeldFile._(HeldFile._missing, null);
    final RandomAccessFile file;
    try {
      file = File(path).openSync(mode: FileMode.append);
    } on FileSystemException {
      return const HeldFile._(HeldFile._missing, null);
    }
    try {
      file.lockSync(shared ? FileLock.shared : FileLock.exclusive);
      return HeldFile._(0, file);
    } on FileSystemException {
      file.closeSync();
      return const HeldFile._(HeldFile._busy, null);
    }
  }

  /// [lock], tried again for at most [limit] while somebody has it.
  static HeldFile lockWithin(String path, Duration limit, {bool create = true}) {
    final watch = Stopwatch()..start();
    while (true) {
      final held = lock(path, create: create);
      if (!held.isBusy || watch.elapsed >= limit) return held;
      sleep(const Duration(milliseconds: 5));
    }
  }
}

/// A locked file, or why there is none. The system ends the lock with the process, however that ends.
class HeldFile {
  static const int _missing = -1, _busy = -2;
  final int _fd;
  final RandomAccessFile? _file;
  const HeldFile._(this._fd, this._file);

  bool get isMissing => _fd == _missing;
  bool get isBusy => _fd == _busy;
  bool get isHeld => _fd >= 0;

  void release() {
    final file = _file;
    if (file != null) return file.closeSync();
    if (isHeld) PrivateFiles._close(_fd);
  }
}
