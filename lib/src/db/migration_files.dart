/// The files that `lynd make:migration`, `make:crud` and Studio write into the folder of the migrations.
library;

import 'dart:io';

abstract final class MigrationFiles {
  /// `2026_12_24_231527`, in UTC: later than every name that is there, so that they run in the order in which they were made.
  static String stamp(Iterable<String> names, [DateTime? at]) {
    var time = (at ?? DateTime.now()).toUtc();
    for (final name in names) {
      final m = RegExp(r'^(\d{4})_(\d\d)_(\d\d)_(\d\d)(\d\d)(\d\d)(?:_|\.)').firstMatch(name);
      if (m == null) continue;
      final [year, month, day, hour, minute, second] = [for (var i = 1; i <= 6; i++) int.parse(m[i]!)];
      final there = DateTime.utc(year, month, day, hour, minute, second);
      if (!there.isBefore(DateTime.utc(time.year, time.month, time.day, time.hour, time.minute, time.second))) time = there.add(const Duration(seconds: 1));
    }
    String two(int n) => '$n'.padLeft(2, '0');
    return '${'${time.year}'.padLeft(4, '0')}_${two(time.month)}_${two(time.day)}_${two(time.hour)}${two(time.minute)}${two(time.second)}';
  }

  /// The name of a new migration in the folder [dir], without `.dart`.
  static String next(String dir, String name) => '${stamp(_names(dir))}_$name';

  /// The migration that makes [table], by its name or its code. Null when none does.
  static String? making(String dir, String table) {
    final makes = RegExp('Schema\\s*\\.\\s*create\\s*\\(\\s*r?["\']${RegExp.escape(table)}["\']');
    for (final name in _names(dir)) {
      if (name.endsWith('_create_$table.dart') || name.endsWith('_create_${table}_table.dart') || name.endsWith('.dart') && makes.hasMatch(File('$dir/$name').readAsStringSync())) return '$dir/$name';
    }
    return null;
  }

  static List<String> _names(String dir) =>
      Directory(dir).existsSync() ? ([for (final f in Directory(dir).listSync().whereType<File>()) f.uri.pathSegments.last]..sort()) : const [];
}
