/// What the shared pages of Studio and the Admin Console ask about this port: its name, the sections it has, and hints and
/// samples in its own syntax. The pages are the same files in every Lyn port (docs/studio-api.md of lyn-php).
///
/// The texts are HTML written here (never data of anyone): the pages put them in as they are.
library;

import 'dart:convert';
import 'dart:io';
import '../compiler/source_file.dart';
import '../config/lyn_config.dart';
import '../core/resources.dart';
import '../ui/remote_registry.dart';
import '../version.dart';

abstract final class PortInfo {
  /// Every section of Studio (tab.section). The page hides the ones that aren't here.
  static const List<String> studioFeatures = [
    'overview.summary', 'overview.env', 'overview.cache', //
    'routes.pages', 'routes.endpoints', 'routes.rpc', 'routes.services', 'routes.playground',
    'graph',
    'auth.impersonation', 'auth.matrix', 'auth.global', 'auth.builtin',
    'db.tables', 'db.sql', 'db.migrations', 'db.queue', 'db.connections',
    'activity.live', 'activity.schedules', 'activity.mail',
    'ui.catalog', 'ui.remote', 'ui.crud', 'ui.export', 'ui.install',
    'profiler',
    'diagnostics', 'diagnostics.files',
  ];

  static const List<String> adminFeatures = ['groups', 'login', 'devLogin', 'rbac', 'rbac.inspect', 'docs', 'csv.import', 'csv.export'];

  static Map<String, dynamic> framework([LynConfig? config]) => {
        'name': 'Lyn Dart',
        'id': 'lyn-dart',
        'lang': 'dart',
        'version': lynVersion,
        'fileExt': '.${config?.extension ?? SourceFile.extensions.first}',
        'runtime': 'Dart',
        'runtimeVersion': Platform.version.split(' ').first,
        'componentsRepo': RemoteRegistry.defaultRepo,
        'keywords': const ['dart', 'pub', ...SourceFile.extensions],
      };

  static const Map<String, String> studioText = {
    'envEmpty': 'No variables in <code>.env</code>, next to <code>lyn.json</code>',
    'cacheEmpty': "Nothing is cached. Keep a slow result with <code>LynCache.remember('key', () =&gt; compute(), ttlSeconds: 60)</code>.",
    'servicesEmpty': "No remote microservices registered. Call <code>Mesh.register('billing', ['http://10.0.0.5:8080'])</code> in app/boot.dart, "
        'and mark their functions with <code>@Service(\'billing\')</code>.',
    'rpcPlaceholder': 'Server function name (e.g. saveProduct)',
    'middlewareEmpty': 'No global middlewares registered via <code>app.use(...)</code>.',
    'accountsEmpty': 'No accounts discovered. Connect a DB with a <code>users</code> table or pass '
        '<code>impersonationUsersProvider:</code> to <code>app.studio()</code>.',
    'dbNotConnected': 'No database connected. Set <code>"database": "database/app.sqlite"</code> in lyn.json, or call '
        "<code>Db.connect('sqlite:database/app.sqlite')</code> in app/boot.dart.",
    'queueEmpty': "No active or delayed jobs in queue. Dispatch jobs with <code>dispatch('job_name', {...})</code>.",
    'queueProgressEmpty': 'No tracked progress yet. Call <code>job.progress(percent, message)</code> inside a job handler.',
    'liveEmpty': "No channels. Pages may follow one after <code>Live.channel('orders', (channel, params, request) =&gt; Auth.check())</code> in app/boot.dart.",
    'liveEventsEmpty': "No events yet. The app sends one with <code>Live.publish('orders', {'id': 1})</code>.",
    'schedulesEmpty': "No scheduled tasks. Add one with <code>LynSchedule.call('clean-up', '0 3 * * *', () =&gt; cleanUp())</code> in app/boot.dart.",
    'schedulesNote': 'Due tasks run while <code>lynd schedule:work</code> runs, when cron calls <code>lynd schedule:run</code> every minute, or in the '
        'server after <code>LynSchedule.start()</code> in app/boot.dart. Times are in the time zone of this computer.',
    'mailEmpty': 'No mail yet. Mail sent with <code>Mailer.send(message)</code> shows here; queued mail does once <code>lynd queue:work</code> has sent it.',
    'crudAuthLabel': 'Protect with <code>@Auth()</code>',
    'bundlePlaceholder': '{"schema":"lyn-ui/v1","name":"MyCard","source":"LynNode MyCard() { ... }"}',
  };

  static const Map<String, String> adminText = {
    'emptyTitle': 'Quickstart — Annotate Endpoints &amp; RPCs with @Admin',
    'emptyIntro': 'No admin endpoints or RPCs were discovered yet. Add <code>@Admin(...)</code> to any <code>@Route</code> '
        'endpoint or server function of a <code>.lynd</code> file (or create routes under <code>/api/admin/*</code>):',
    'emptyCode': '''
@Admin(group: 'Users', view: 'table', label: 'All Users')
@Route('/api/admin/users')
Dict listAdminUsers({String search = ''}) {
  return {'items': Db.table('users').select(['id', 'name', 'email']).where('name', 'LIKE', '%\$search%').limit(200).get()};
}

@Admin(group: 'Users', view: 'import', label: 'Import Users CSV', columns: ['name', 'email', 'role'])
Dict importAdminUsers(List<Dict> rows, {bool dryRun = false}) {
  if (!dryRun) {
    for (final row in rows) Db.table('users').insert({'name': row['name'], 'email': row['email'], 'role': row['role']});
  }
  return {'ok': true, 'imported': rows.length};
}''',
    'discoveryAttribute': '@Admin',
    'discoveryRegistered': 'AdminRegistry.register()',
    // {name} raw; {nameJson}, {iconJson}, {descriptionJson} as JSON strings; {order}, {nextOrder} numbers;
    // {slug} the group's slug and {slugIdent} the slug with non-alphanumerics as _
    'groupSnippet': '''
// app/boot.dart — Tab configuration for "{name}"
AdminRegistry.group({nameJson}, icon: {iconJson}, order: {order}, description: {descriptionJson});

// Add another endpoint or admin-only RPC to this tab:
@Admin(group: {nameJson}, view: 'table', label: 'New Panel', order: {nextOrder})
@Route('/api/admin/{slug}/example')
Dict example_{slugIdent}() => {'items': []};''',
    'permissionAttr': '@Permission',
    'rbacDbWarn': '<strong>Database not connected:</strong> Discovered Permission Objects from <code>.lynd</code> files are shown read-only. '
        'Set <code>database</code> in lyn.json or call <code>Db.connect()</code> to create Roles and User Groups.',
    'rbacNoPermissions': 'No permission objects match. Add <code>&lt;div permission="key"&gt;</code> or <code>isAllowed(\'key\')</code> in a '
        '<code>.lynd</code> component, or define a custom permission object in the Permission Objects tab.',
  };

  /// The Docs tab of the Admin Console: sections of HTML with the tokens that docs/studio-api.md lists.
  static Map<String, dynamic> adminDocs() {
    final text = Resources.read('admin/admin-docs.json');
    return text == null ? const {'sections': <Object>[]} : jsonDecode(text) as Map<String, dynamic>;
  }
}
