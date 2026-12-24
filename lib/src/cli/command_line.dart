/// What the commands of `lynd` share: the options each one has, the folder it works in, and commands to copy.
library;

import 'dart:io';

/// Commands that the terminal shows: they work when they are copied.
abstract final class Shell {
  /// A word as the shell reads it: names with spaces and the like in quotes.
  static String quote(String word) => RegExp(r'^[A-Za-z0-9_@%+=:,./-]+$').hasMatch(word) ? word : "'${word.replaceAll("'", r"'\''")}'";

  /// How this program is called from any folder: `lynd` when that name on the PATH is this program, otherwise its whole path.
  /// `bin/lynd`, which starts it, says in LYND_COMMAND where it is itself.
  static String lynd([Map<String, String>? environment]) {
    final env = environment ?? Platform.environment;
    final given = env['LYND_COMMAND'] ?? '';
    if (!given.startsWith('/') || !File(given).existsSync()) return 'lynd';
    // (a folder like ./bin on the PATH is another one after `cd`)
    for (final folder in (env['PATH'] ?? '').split(':').where((f) => f.startsWith('/'))) {
      final found = File('$folder/lynd');
      if (!found.existsSync() || found.statSync().mode & 0x49 == 0) continue;
      if (found.resolveSymbolicLinksSync() == File(given).resolveSymbolicLinksSync()) return 'lynd';
      break; // (the shell would run this one)
    }
    return quote(given);
  }
}

/// The options that each command has. Another one is refused before anything is done.
abstract final class CommandOptions {
  /// Those with a value end in `=`.
  static const known = <String, List<String>>{
    'new': ['--minimal', '--api', '--saas', '--default', '--ext='],
    'serve': ['--port=', '--host=', '--admin', '--service=', '--split', '--replicas='],
    'check': [], 'list': [], 'clear': [], //
    'build': ['--exe', '--out=', '--target-os=', '--target-arch='],
    'make:component': [], 'make:page': [], 'make:model': [], 'make:migration': [], //
    'make:crud': ['--fields=', '--public', '--auth', '--virtual', '--force'],
    'ui:list': [], 'ui:add': ['--all', '--force'], 'ui:crud': ['--force'], 'ui:export': [], 'ui:install': ['--force'], //
    'migrate': [], 'migrate:status': [], 'migrate:rollback': [], //
    'queue:work': ['--watch', '--once', '--queue='], 'queue:status': [], 'queue:failed': [], 'queue:retry': [], //
    'schedule:list': [], 'schedule:run': [], 'schedule:work': [], //
    'split:plan': ['--replicas='], 'service:keygen': [], 'version': [], 'help': [],
  };

  /// Other names of commands.
  static const aliases = {'make': 'make:component', 'compile': 'build', 'dev': 'serve', '--version': 'version', '-v': 'version'};

  /// What `lynd` passes to a process that it starts itself: the node of a split service, and the task of Studio's "Run now".
  static const _internal = {
    'serve': {'--node'},
    'schedule:run': {'--studio', '--task'}
  };

  /// What is wrong with the options, or null.
  static String? problem(String command, List<String> args) {
    final name = aliases[command] ?? command;
    final own = known[name];
    if (own == null) return null;
    final all = [...own, if (!const {'new', 'version', 'help'}.contains(name)) '--dir='];
    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      if (!arg.startsWith('-') || arg == '-') continue;
      final option = arg.split('=').first;
      final isInternal = _internal[name]?.contains(option) ?? false;
      if (all.contains('$option=') || isInternal) {
        if (arg.contains('=')) continue;
        if (++i >= args.length || args[i].startsWith('--')) return '$option needs a value: $option=…';
      } else if (!all.contains(arg)) {
        final has = own.map((o) => o.endsWith('=') ? '$o…' : o).join(', ');
        return 'Unknown option $option for lynd $command. ${has.isEmpty ? 'It has none' : 'There ${own.length == 1 ? 'is' : 'are'} $has'} (see lynd help)';
      }
    }
    return null;
  }

  static String unknown(String command) => 'Unknown command "$command". There are ${known.keys.join(', ')} (see lynd help)';
}

/// The folder that a command works in.
abstract final class AppFolder {
  /// The app in [dir], or the one that this folder is in: where lyn.json is. Null when there is none.
  static String? find(String dir) {
    if (File('$dir/lyn.json').existsSync()) return dir;
    for (var at = Directory(_whole(dir)).parent;; at = at.parent) {
      if (File('${at.path}/lyn.json').existsSync()) return at.path;
      if (at.parent.path == at.path) return null;
    }
  }

  static String missing(String dir) => 'There is no lyn.json in ${_whole(dir)} or above: ${Shell.lynd()} new my-app makes an app';

  static String _whole(String dir) {
    final path = Directory.fromUri(Directory(dir).absolute.uri.normalizePath()).path;
    return path.length > 1 && path.endsWith('/') ? path.substring(0, path.length - 1) : path;
  }

  static bool isSame(String a, String b) => _whole(a) == _whole(b);
}
