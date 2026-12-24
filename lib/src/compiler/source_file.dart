/// The names of Lyn's source files. `Card.lynd` and `Card.ldart` are the same kind of file: a project may use either
/// extension, or both side by side. `"extension"` in lyn.json says which one the generators write.
library;

import 'dart:io';

abstract final class SourceFile {
  /// The extensions a source file may have, the default first.
  static const List<String> extensions = ['lynd', 'ldart'];

  static final _name = RegExp('([^/\\\\]+)\\.(?:${extensions.join('|')})\$');

  static bool isSource(String path) => _name.hasMatch(path);

  /// The file's name without its folder and extension: `ui/pages/index.ldart` is `index`.
  static String nameOf(String path) => _name.firstMatch(path)?[1] ?? path.split(RegExp(r'[/\\]')).last;

  /// Where a generator writes [name] in the folder [dir]: the file that is there with either extension, so that a component
  /// never gets a second file beside its first, else a new one with [extension].
  static String target(String dir, String name, [String? extension]) {
    final path = '$dir${Platform.pathSeparator}$name.';
    for (final there in extensions) {
      if (FileSystemEntity.typeSync('$path$there', followLinks: false) != FileSystemEntityType.notFound) return '$path$there';
    }
    return '$path${extension ?? extensions.first}';
  }

  /// [extension], or an error that names the ones there are.
  static String checked(String extension) => extensions.contains(extension)
      ? extension
      : throw ArgumentError("Unknown extension '$extension': Lyn's source files end in ${extensions.map((e) => '.$e').join(' or ')}");
}
