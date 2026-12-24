/// An app of a folder of its own with Studio and the Admin Console, in this process.
library;

import 'dart:convert';
import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'package:lyn_dart/src/dev/activity_store.dart';
import 'package:lyn_dart/src/dev/task_runs.dart';
import 'package:lyn_dart/src/ui/remote_registry.dart';
import 'harness.dart';
import 'shapes.dart';

const studioCall = {'x-lyn-studio': '1', 'content-type': 'application/json', 'sec-fetch-site': 'same-origin', 'origin': 'http://localhost:8080'};

class StudioApp {
  final String dir;
  final LynApp app;
  late final AppTester tester = AppTester(app);
  StudioApp._(this.dir, this.app);

  String path(String name) => '$dir/$name';
  String read(String name) => File(path(name)).readAsStringSync();
  void write(String name, String text) => File(path(name))
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(text);

  /// The answer of a reading action, or of one that only Studio's page may call; checked against the contract.
  Future<Map<String, dynamic>> get(String action, {Map<String, String> query = const {}, int status = 200, Map<String, String> headers = const {}}) async {
    final uri = Uri(path: '/_lyn/studio/api/$action', queryParameters: query.isEmpty ? null : query);
    return _checked(action, await tester.get('$uri', headers: {...studioCall, ...headers}), status);
  }

  Future<Map<String, dynamic>> post(String action, [Object? body, int status = 200]) async =>
      _checked(action, await tester.request('POST', '/_lyn/studio/api/$action', headers: studioCall, body: utf8.encode(body is String ? body : jsonEncode(body ?? {}))), status);

  Map<String, dynamic> _checked(String action, TestResponse res, int status) {
    if (res.status != status) throw TestFailure('$action: expected $status, got ${res.status}: ${res.body}');
    final answer = jsonDecode(res.body) as Map<String, dynamic>;
    if (status == 200) {
      final wrong = Shapes.contract.problems(action, answer);
      if (wrong.isNotEmpty) throw TestFailure('$action isn\'t what the contract says:\n      ${wrong.take(8).join('\n      ')}');
    } else {
      expect([answer.keys.toList(), answer['error'] is String && answer['error'] != ''], [['error'], true], action);
    }
    return answer;
  }

  /// The error that an action is refused with.
  Future<String> refused(String action, Object? body, int status) async => (await post(action, body, status))['error'] as String;
}

/// Runs [body] with an app whose folder has [files]. Its name has a space and letters outside ASCII in it.
Future<void> withStudio(
  Future<void> Function(StudioApp app) body, {
  Map<String, String> files = const {},
  Map<String, dynamic> config = const {},
  bool database = true,
  void Function(LynApp app)? setUp,
  bool studio = true,
}) async {
  final dir = Directory(Directory.systemTemp.createTempSync('lyn stüdio ').resolveSymbolicLinksSync());
  try {
    Env.reset();
    LynQueue.reset();
    LynCache.reset();
    Live.reset();
    File('${dir.path}/lyn.json').writeAsStringSync(jsonEncode({if (database) 'database': 'database/app.sqlite', ...config}));
    files.forEach((path, text) => File('${dir.path}/$path')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(text));
    if (File('${dir.path}/.env').existsSync()) Env.load(dir.path);
    final app = LynApp(LynConfig.load(dir.path, dev: true, studio: true));
    if (studio) app.studio();
    setUp?.call(app);
    await body(StudioApp._(dir.path, app));
  } finally {
    Outbound.fake(null);
    RemoteRegistry.reset();
    Db.disconnectAll();
    Db.useDefault(null);
    LynQueue.reset();
    LynCache.reset();
    AdminRegistry.reset();
    Auth.reset();
    Permissions.reset();
    ActivityStore.keepIn(null);
    LynSchedule.reset();
    TaskRuns.program = null;
    TaskRuns.wait = const Duration(seconds: 30);
    Live.reset();
    Mailer.reset();
    Env.reset();
    if (!Platform.isWindows) Process.runSync('chmod', ['-R', 'u+w', dir.path]);
    dir.deleteSync(recursive: true);
  }
}
