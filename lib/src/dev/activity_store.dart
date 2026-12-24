/// What Lyn Studio keeps itself so that its Activity pages have something to show: the last mails, and the last run of each
/// scheduled task. In files of the cache folder (`.lyn-cache/studio`), because mail is mostly sent by `lynd queue:work` and
/// tasks run in `lynd schedule:work`, which are other processes than the dev server.
///
/// Mails hold sign-in and reset links and people's addresses, so nothing is kept unless all of this is so:
///
/// - it isn't production;
/// - `on.json` says so, for this machine and a time that isn't over. The dev server writes it when it starts, and each
///   request that Studio answers makes it last 24 hours from then. A process without `APP_ENV` can't tell where it is, and a
///   folder copied to a server would go on collecting mail there;
/// - the process is a server or one of the `lynd` commands ([keepIn]), not a test run.
///
/// Keeping never changes what the app does: every failure here is silent, and no lock is waited for longer than 100 ms.
library;

import 'dart:convert';
import 'dart:io';
import '../config/env.dart';
import '../core/crypto.dart';
import '../core/json_util.dart';
import '../core/private_files.dart';
import '../mail/mail.dart';
import 'mask.dart';

/// A task's run that goes on: see [ActivityStore.runStarted].
typedef RunMark = ({HeldFile lock, String file, String task, String at});

/// The last run of a task that ended.
typedef TaskRun = ({String at, String status, double? durationMs, String? error});

class ActivityStore {
  static const int _seconds = 86400;
  static const int _mails = 50;
  static const int _mailBytes = 8 * 1024 * 1024;
  static const int _bodyBytes = 256 * 1024;
  static const int _characters = 1000;
  static const int _items = 100;

  static ActivityStore? _keepIn;

  final String cacheDir;
  final String dir;

  ActivityStore(this.cacheDir) : dir = '$cacheDir/studio';

  /// From now on this process keeps mails and runs in [cacheDir], as long as [keeping] finds that it may.
  static void keepIn(String? cacheDir) => _keepIn = cacheDir == null ? null : ActivityStore(cacheDir);

  /// Where this process keeps them, whether or not it may now.
  static ActivityStore? get chosen => _keepIn;

  /// The store of this process, or null when it keeps nothing (which includes: any more).
  static ActivityStore? get keeping {
    final store = _keepIn;
    if (store == null || Env.isProduction()) return null;
    final on = _json('${store.dir}/on.json');
    final until = on?['until'];
    if (on == null || until is! int) return null;
    if (until <= _now) {
      store.clearMails(); // nobody looks at them any more
      return null;
    }
    return on['machine'] == Platform.localHostname && PrivateFiles.folder(store.dir) ? store : null;
  }

  static int get _now => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  /// Says that Studio is in use here, for the next 24 hours.
  void renew() {
    if (Env.isProduction()) return;
    final until = _now + _seconds;
    final on = _json('$dir/on.json');
    final before = on?['until'];
    // (a page of Studio makes several requests)
    if (on?['machine'] == Platform.localHostname && before is int && (before - until).abs() < 60) return;
    if (PrivateFiles.folder(dir)) _write('$dir/on.json', {'machine': Platform.localHostname, 'until': until});
  }

  // ---- Mails ----

  /// Keeps a message the mailer handed to its transport. [status] is `sent`, `logged` or `failed`.
  void addMail(MailMessage message, {required String transport, required String status, required DateTime at, Object? error}) {
    try {
      if (!PrivateFiles.folder(dir) || !PrivateFiles.folder('$dir/mail')) return;
      String short(String text) => Mask.cut(Mask.start(text, 4 * _characters).text, _characters); // (4 bytes at most for each)
      String? address(MailAddress? a) => a == null ? null : short((a.name ?? '').trim().isEmpty ? a.email : '${a.name!.trim()} <${a.email}>');
      List<String?> addresses(List<MailAddress> all) => [for (final a in all.take(_items)) address(a)];
      final text = Mask.start(message.textBody ?? '', _bodyBytes);
      final html = Mask.start(message.htmlBody ?? '', _bodyBytes);
      _write('$dir/mail/${_stamp(at)}${randomHex(4)}.json', {
        'sentAt': at.millisecondsSinceEpoch ~/ 1000,
        'from': address(message.fromAddr),
        'replyTo': address(message.replyToAddr),
        'to': addresses(message.toAddrs),
        'cc': addresses(message.ccAddrs),
        'bcc': addresses(message.bccAddrs),
        'recipients': message.toAddrs.length + message.ccAddrs.length + message.bccAddrs.length,
        'subject': short(message.subjectLine),
        'transport': short(transport),
        'status': status,
        'error': status == 'failed' ? _reason(error, "The mail wasn't sent") : null,
        'text': text.text.isEmpty ? null : text.text,
        'html': html.text.isEmpty ? null : html.text,
        'cut': text.isCut || html.isCut,
        'headers': [for (final (name, value) in message.topHeaders.take(_items)) {'name': short(name), 'value': short(value)}],
        'attachments': [
          for (final a in message.attachments.take(_items)) {'name': short(a.name), 'type': short(a.contentType), 'bytes': a.bytes.length},
        ],
      });
      pruneMails();
    } catch (_) {
      // the mail is on its way all the same
    }
  }

  static String _reason(Object? error, String fallback) {
    final text = error == null ? '' : Mask.error(error).trim();
    return text.isEmpty ? fallback : text;
  }

  static bool _isMail(Map<String, dynamic> m) {
    bool texts(Object? list) => list is List && list.every((a) => a is String);
    bool textOrNull(String key) => m[key] is String?;
    return m['sentAt'] is int && m['recipients'] is int && m['cut'] is bool && //
        const ['subject', 'transport', 'status'].every((k) => m[k] is String) &&
        const ['from', 'replyTo', 'error', 'text', 'html'].every(textOrNull) &&
        const ['to', 'cc', 'bcc'].every((k) => texts(m[k])) &&
        const ['headers', 'attachments'].every((k) => m[k] is List && (m[k] as List).every((v) => v is Map));
  }

  /// The kept mails by their ids, newest first, after those that are too old are gone.
  Map<String, Map<String, dynamic>> mails() => {
        for (final file in pruneMails())
          if (_json(file) case final mail? when _isMail(mail)) _name(file).replaceFirst('.json', ''): mail, // (else not of this version)
      };

  void clearMails() {
    for (final file in [..._files('mail', '.json'), ..._files('mail', '.tmp')].where(_isOurs)) {
      PrivateFiles.delete(file);
    }
  }

  /// Deletes the mails that are too old or too many, and gives the files that stay, newest first.
  List<String> pruneMails() {
    final now = DateTime.now();
    for (final file in _files('mail', '.tmp').where(_isOurs)) {
      final stat = FileStat.statSync(file);
      // (of a process that died while it wrote)
      if (stat.type == FileSystemEntityType.file && now.difference(stat.modified) > const Duration(minutes: 1)) PrivateFiles.delete(file);
    }
    final keep = <String>[];
    final oldest = _stamp(now.subtract(const Duration(seconds: _seconds)));
    var bytes = 0;
    for (final file in _files('mail', '.json').where(_isOurs).toList().reversed) {
      bytes += FileStat.statSync(file).size;
      keep.length >= _mails || bytes > _mailBytes || _name(file).compareTo(oldest) < 0 ? PrivateFiles.delete(file) : keep.add(file);
    }
    return keep;
  }

  // ---- Runs of scheduled tasks ----

  /// Notes that the task with this key starts. What it gives is for [runEnded], and holds a lock that the system gives back
  /// when this process dies: a run that never ends isn't taken for one that goes on.
  RunMark? runStarted(String task) {
    try {
      if (!PrivateFiles.folder(dir) || !PrivateFiles.folder('$dir/runs')) return null;
      final at = '${_stamp(DateTime.now())}${randomHex(4)}';
      final file = '$dir/runs/$at-$task.run';
      var lock = PrivateFiles.lock(file, isNew: true);
      // (Studio may look at the file in the moment it is made)
      if (lock.isBusy) lock = PrivateFiles.lockWithin(file, _patience, create: false);
      if (!lock.isHeld) return null;
      File(file).writeAsStringSync('1'); // (empty: not locked yet)
      return (lock: lock, file: file, task: task, at: at);
    } on FileSystemException {
      return null;
    }
  }

  /// Enough on a busy computer; the task isn't held up for longer.
  static const Duration _patience = Duration(milliseconds: 500);

  /// Notes how a run ended: with an [error], or well. [tasks] are the keys of all tasks there are; others are forgotten.
  void runEnded(RunMark? run, {required double durationMs, Object? error, required List<String> tasks}) {
    if (run == null) return;
    try {
      _remember({
        run.task: (at: run.at, status: error == null ? 'ran' : 'failed', durationMs: _ms(durationMs), error: error == null ? null : reason(error)),
      }, tasks);
    } on FileSystemException {
      // the task ran all the same
    } finally {
      run.lock.release();
      PrivateFiles.delete(run.file);
    }
  }

  static double _ms(double ms) => double.parse(ms.toStringAsFixed(2));

  /// Why a task failed, for Studio: its message without secrets, or that it has none.
  static String reason(Object? error) => _reason(error, 'The task failed');

  static const String processEnded = "The task's process ended before it finished";

  /// What is known of each task's runs, by its key.
  Map<String, ({bool running, Map<String, dynamic>? last})> runs() {
    final marks = _marks();
    final last = _newest(_lastRuns(), marks.dead);
    return {
      for (final key in {...last.keys, ...marks.going})
        key: (
          running: marks.going.contains(key),
          last: switch (last[key]) {
            null => null,
            final run => {
                'startedAt': int.parse(run.at.substring(0, 16)) ~/ 1000000,
                'status': run.status,
                'durationMs': run.durationMs,
                'error': run.error,
              },
          },
        ),
    };
  }

  /// A key for each of these tasks that stays the same when another one is added or moved: its name, and which one of that
  /// name it is.
  static List<String> taskKeys(List<String> names) {
    final seen = <String, int>{};
    return [for (final name in names) sha256Hex('$name\n${seen[name] = (seen[name] ?? 0) + 1}').substring(0, 40)];
  }

  void _remember(Map<String, TaskRun> runs, List<String> tasks) {
    final lock = PrivateFiles.lockWithin('$dir/schedule.lock', _patience);
    if (!lock.isHeld) return;
    try {
      final marks = _marks();
      final all = _newest(_newest(_lastRuns(), marks.dead), runs);
      _write('$dir/schedule.json', {
        for (final MapEntry(key: task, value: run) in all.entries)
          if (tasks.contains(task)) task: {'at': run.at, 'status': run.status, 'durationMs': run.durationMs, 'error': run.error},
      });
      marks.files.forEach(PrivateFiles.delete);
    } finally {
      lock.release();
    }
  }

  /// By key; what can't be read isn't there.
  Map<String, TaskRun> _lastRuns() => {
        for (final MapEntry(key: task, value: run) in (_json('$dir/schedule.json') ?? const <String, dynamic>{}).entries)
          if (run
              case {'at': final String at, 'status': final String status, 'durationMs': final num? ms, 'error': final String? error}
              when RegExp(r'^\d{16}-').hasMatch(at) && (status == 'ran' || status == 'failed'))
            task: (at: at, status: status, durationMs: ms?.toDouble(), error: error),
      };

  static final RegExp _mark = RegExp(r'^(\d{16}-[0-9a-f]{8})-([0-9a-f]{40})\.run$');

  /// The runs that have a file: of tasks that go on, and the last one of those whose process is gone, with the files of these.
  ({Set<String> going, Map<String, TaskRun> dead, List<String> files}) _marks() {
    final going = <String>{};
    final dead = <String, TaskRun>{};
    final files = <String>[];
    for (final file in _files('runs', '.run')) {
      final m = _mark.firstMatch(_name(file));
      if (m == null) continue;
      final lock = PrivateFiles.lock(file, create: false, shared: true);
      if (lock.isBusy) going.add(m[2]!);
      if (!lock.isHeld) continue; // (missing: it ended just now)
      if (FileStat.statSync(file).size > 0) { // (not one that is about to be locked, or has just been deleted)
        dead[m[2]!] = (at: m[1]!, status: 'failed', durationMs: null, error: processEnded);
        files.add(file);
      }
      lock.release();
    }
    return (going: going, dead: dead, files: files);
  }

  /// Of each task the run that started last.
  static Map<String, TaskRun> _newest(Map<String, TaskRun> runs, Map<String, TaskRun> others) => {
        ...runs,
        for (final MapEntry(key: task, value: run) in others.entries)
          if (run.at.compareTo(runs[task]?.at ?? '') > 0) task: run,
      };

  // ---- Files ----

  /// A name that sorts by time: 16 digits of microseconds.
  static String _stamp(DateTime at) => '${'${at.microsecondsSinceEpoch}'.padLeft(16, '0')}-';

  /// Whether this store wrote a file of `mail/`, by its name: the cache folder can be one that others use too.
  static bool _isOurs(String path) => RegExp(r'^(\d{16}-[0-9a-f]{8}\.json|[0-9a-f]{12}\.tmp)$').hasMatch(_name(path));

  static String _name(String path) => path.substring(path.lastIndexOf(RegExp(r'[/\\]')) + 1);

  /// The files of a folder whose names end like this, oldest first.
  List<String> _files(String folder, String end) {
    try {
      return [for (final f in Directory('$dir/$folder').listSync(followLinks: false)) if (f is File && f.path.endsWith(end)) f.path]..sort();
    } on FileSystemException {
      return const [];
    }
  }

  static Map<String, dynamic>? _json(String file) {
    try {
      final data = jsonDecode(utf8.decode(File(file).readAsBytesSync(), allowMalformed: true));
      return data is Map<String, dynamic> ? data : null;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  static void _write(String file, Map<String, Object?> data) => PrivateFiles.write(file, utf8.encode(LynJson.encode(data)));
}
