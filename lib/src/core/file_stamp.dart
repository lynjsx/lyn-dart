/// Tells whether a file changed.
library;

import 'dart:io';
import 'crypto.dart';

class FileStamp {
  static final Map<String, (int size, DateTime modified, String hash)> _known = {};

  /// The hash of what is in [file]. Read again only when the file may have changed. Some systems, and Dart before 3.6, know the
  /// time of a change to the second, so one that is this new may be followed by another with the same time.
  static String of(File file) {
    final stat = file.statSync();
    final known = _known[file.path];
    final settled = DateTime.now().difference(stat.modified) > const Duration(seconds: 2);
    if (known != null && settled && known.$1 == stat.size && known.$2 == stat.modified) return known.$3;
    final String hash;
    try {
      hash = bytesToHex(sha1Bytes(file.readAsBytesSync())).substring(0, 12);
    } on FileSystemException {
      return ''; // (just deleted)
    }
    _known[file.path] = (stat.size, settled ? stat.modified : DateTime(0), hash);
    return hash;
  }
}
