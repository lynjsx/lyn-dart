/// Studio's Online Component Explorer: component libraries in GitHub repositories (default: `lynjsx/dart-components`).
///
/// Each component has a folder:
///
///     components/<Name>/
///       component/<Name>.lynd   # what is installed
///       demo/Demo.lynd          # an example that runs, with a component named Demo
///       docs/README.md
///       faq/FAQ.md
///
/// They are listed by a `registry.json` at the top of the repository, or without one from its tree of files.
///
/// A branch moves, so what was listed or read may not be what gets installed. Every call finds the branch's commit first,
/// and fetches files by that commit. Installs are written down in `lyn-ui.lock.json` at the top of the project, with the
/// commit and the hashes of what was fetched and what was written.
library;

import 'dart:convert';
import 'dart:io';
import '../compiler/source_file.dart';
import '../config/env.dart';
import '../core/crypto.dart';
import '../core/json_util.dart';
import '../http/outbound.dart';
import '../project.dart';
import 'uikit.dart';

class RemoteRegistryException implements Exception {
  final String message;
  const RemoteRegistryException(this.message);
  @override
  String toString() => message;
}

/// A component of a repository and what belongs to it, while the tree of files is read.
class _Found {
  final String name;
  final String category;
  String? file, demo, docs, faq, image;
  _Found(this.name, this.category);
}

abstract final class RemoteRegistry {
  static const String defaultRepo = 'lynjsx/dart-components';
  static const String defaultBranch = 'main';
  static const String lockFile = 'lyn-ui.lock.json';

  /// The most bytes of one file or listing: a component has a few thousand.
  static const int maxBytes = 5242880;
  static const Duration _cached = Duration(minutes: 5);

  /// How long a branch's commit is used again: one action of Studio (a demo is two files) sees one commit.
  static const Duration _commitFor = Duration(minutes: 1);
  static final Map<String, (String, DateTime)> _commits = {};

  static void reset() => _commits.clear();

  /// The components of [repo] with their demos and documents. `commit` is the one they were read at: given to [preview] or
  /// [install] as the branch, it gets exactly those files.
  static Future<Map<String, dynamic>> list({String repo = defaultRepo, String branch = defaultBranch, String? cacheDir, bool refresh = false}) async {
    _checkRepo(repo);
    _checkBranch(branch);
    final cache = cacheDir == null ? null : File('$cacheDir/remote-ui-${sha256Hex('$repo@$branch')}.json');
    if (!refresh && cache != null && cache.existsSync()) {
      final age = DateTime.now().difference(cache.lastModifiedSync());
      if (!age.isNegative && age < _cached) {
        try {
          final kept = LynJson.decodeObject(cache.readAsStringSync());
          if (kept['items'] is List) return {...kept, 'cached': true};
        } on Exception {
          // (cut off, or of another version)
        }
      }
    }
    final commit = await resolveCommit(repo, branch);
    // (null: no such branch, or a repository without commits yet)
    final (source, items) = commit == null ? ('github', const <Map<String, dynamic>>[]) : await _items(repo, commit);
    Set<String> all(Iterable<String> Function(Map<String, dynamic>) of) => {for (final i in items) ...of(i)}..remove('');
    final result = <String, dynamic>{
      'repo': repo,
      'branch': branch,
      'commit': commit,
      'source': source,
      'empty': items.isEmpty,
      'cached': false,
      'categories': all((i) => ['${i['category']}']).toList()..sort(),
      'tags': all((i) => (i['tags'] as List).map((t) => '$t'.trim().toLowerCase())).toList()..sort(),
      'items': items,
    };
    try {
      cache
        ?..createSync(recursive: true)
        ..writeAsStringSync(jsonEncode(result));
    } on FileSystemException {
      // (a folder that is read-only: asked again next time)
    }
    return result;
  }

  static Future<(String, List<Map<String, dynamic>>)> _items(String repo, String commit) async {
    final registry = await _fetch(_rawUrl(repo, commit, 'registry.json'));
    if (registry.status == 200) {
      final Object? data = _json(registry.body);
      final entries = data is Map && data['components'] is List ? data['components'] as List : (data is List ? data : const []);
      if (data is Map || data is List) return ('registry.json', entries.map((e) => _registered(e, repo, commit)).nonNulls.toList());
    }
    final tree = await _fetch('https://api.github.com/repos/$repo/git/trees/$commit?recursive=1');
    if (tree.status == 404 || tree.status == 409) return ('github', const <Map<String, dynamic>>[]);
    if (tree.status != 200) throw RemoteRegistryException('Could not read the repository $repo on GitHub (HTTP ${tree.status})${_limited(tree)}');
    final Object? data = _json(tree.body);
    final paths = [
      for (final node in data is Map && data['tree'] is List ? data['tree'] as List : const [])
        if (node is Map && node['type'] == 'blob' && node['path'] is String) node['path'] as String,
    ];
    return ('github-tree', _fromTree(paths, repo, commit));
  }

  /// An entry of registry.json, or null when it names no component file. What isn't text is as if it weren't there.
  static Map<String, dynamic>? _registered(Object? entry, String repo, String commit) {
    if (entry is! Map || entry['file'] is! String) return null;
    String? path(String key, bool Function(String) allowed) {
      final value = entry[key];
      final file = value is String ? value.replaceFirst(RegExp('^/+'), '') : '';
      return allowed(file) ? file : null;
    }

    final file = path('file', _isComponent);
    if (file == null) return null;
    final by = entry['contributor'] is Map ? entry['contributor'] as Map : const {};
    final image = path('image', _isImage);
    return {
      'name': _text(entry['name'], _nameOf(file)),
      'version': _text(entry['version'], '1.0.0'),
      'description': _text(entry['description']),
      'category': _text(entry['category'], 'General'),
      'author': _text(by['name'] ?? entry['author'], repo.split('/').first),
      'website': _website(_text(by['website'] ?? entry['website'])),
      'contributedAt': _text(by['date'] ?? entry['contributedAt'] ?? entry['date']),
      'tags': [for (final t in entry['tags'] is List ? entry['tags'] as List : const []) if (_text(t) != '') _text(t)],
      'file': file,
      'demo': path('demo', _isReadable),
      'docs': path('docs', _isReadable),
      'faq': path('faq', _isReadable),
      'image': image,
      'imageUrl': image == null ? null : _rawUrl(repo, commit, image),
      'kind': file.endsWith('.json') ? 'bundle' : 'lyn',
    };
  }

  /// `components/<Category>/<Name>/{component,demo,docs,faq,preview}/...`, the same without a category or without
  /// `components/`, and component files that stand anywhere else.
  static List<Map<String, dynamic>> _fromTree(List<String> paths, String repo, String commit) {
    final found = <String, _Found>{};
    final single = <String>[];
    for (final path in paths) {
      final m = RegExp(r'^components/(?:([A-Za-z0-9_-]+)/)?([A-Za-z0-9_-]+)/(component|demo|docs|faq|preview)/.+$').firstMatch(path) ??
          RegExp(r'^()([A-Za-z0-9_-]+)/(component|demo|docs|faq|preview)/.+$').firstMatch(path);
      if (m == null) {
        if (_isComponent(path)) single.add(path);
        continue;
      }
      final group = m[1] ?? '';
      final category = group.isEmpty ? 'Components' : group.split(RegExp('[-_]')).where((w) => w.isNotEmpty).map(_capital).join(' ');
      final item = found['$category/${m[2]}'] ??= _Found(m[2]!, category);
      switch (m[3]) {
        case 'component' when _isComponent(path):
          item.file ??= path;
        case 'demo' when _isReadable(path):
          item.demo ??= path;
        case 'docs' when _isReadable(path):
          item.docs ??= path;
        case 'faq' when _isReadable(path):
          item.faq ??= path;
        case 'preview' when _isImage(path):
          item.image ??= path;
      }
    }
    final owner = repo.split('/').first;
    Map<String, dynamic> item(_Found f, String description) {
      final kind = f.file!.endsWith('.json') ? 'bundle' : 'lyn';
      return {
        'name': f.name,
        'version': '1.0.0',
        'description': description,
        'category': f.category,
        'author': owner,
        'website': 'https://github.com/$owner',
        'contributedAt': '',
        'tags': {f.category.toLowerCase(), kind, if (f.demo != null) 'demo', if (f.docs != null) 'docs', if (f.faq != null) 'faq'}.toList(),
        'file': f.file,
        'demo': f.demo,
        'docs': f.docs,
        'faq': f.faq,
        'image': f.image,
        'imageUrl': f.image == null ? null : _rawUrl(repo, commit, f.image!),
        'kind': kind,
      };
    }

    return [
      for (final f in found.values) if (f.file != null) item(f, 'Component package from $repo'),
      for (final path in single)
        item(_Found(_nameOf(path), path.contains('/') ? _capital(path.split('/').reversed.elementAt(1)) : 'General')..file = path,
            'Component from $repo ($path)'),
    ];
  }

  /// The text of a component, demo or document. [branch] may be a branch or a commit; `commit` says which one it was read at.
  static Future<Map<String, dynamic>> preview(String file, {String repo = defaultRepo, String branch = defaultBranch}) async {
    _checkRepo(repo);
    _checkBranch(branch);
    final path = file.replaceFirst(RegExp('^/+'), '');
    if (!_isReadable(path)) throw RemoteRegistryException("Invalid remote component file path: '$path'");
    final commit = await resolveCommit(repo, branch);
    if (commit == null) throw RemoteRegistryException("$repo has no branch or commit '$branch'");
    final url = _rawUrl(repo, commit, path);
    var answer = await _fetch(url);
    if (answer.status >= 500) {
      // GitHub's file server has a bad moment: its API has the same file
      final other = await _fetch('https://api.github.com/repos/$repo/contents/${_encoded(path)}?ref=$commit');
      final data = other.status == 200 ? _json(other.body) : null;
      final content = data is Map ? data['content'] : null;
      if (content is String) {
        try {
          answer = OutboundResponse(status: 200, headers: const {}, bodyBytes: base64.decode(content.replaceAll(RegExp(r'\s'), '')));
        } on FormatException {
          // the first answer stands
        }
      }
    }
    if (answer.status != 200) throw RemoteRegistryException('Could not fetch $path from $repo (HTTP ${answer.status})');
    final bundle = path.endsWith('.json') ? _json(answer.body) : null;
    return {
      'file': path,
      'kind': path.endsWith('.json') ? 'bundle' : (path.endsWith('.md') ? 'markdown' : 'lyn'),
      'source': bundle is Map && bundle['source'] is String ? bundle['source'] : answer.body,
      'bundle': bundle is Map ? bundle : null,
      'repo': repo,
      'branch': branch,
      'commit': commit,
      'url': url,
      'sha256': _sha256(answer.bodyBytes),
    };
  }

  /// The commit that [branch] is at (a commit is returned as it is), or null when there is no such branch, or no commit yet.
  static Future<String?> resolveCommit(String repo, String branch) async {
    _checkRepo(repo);
    _checkBranch(branch);
    if (isCommit(branch)) return branch.toLowerCase();
    final known = _commits['$repo@$branch'];
    if (known != null && DateTime.now().difference(known.$2) < _commitFor) return known.$1;
    final answer = await _fetch('https://api.github.com/repos/$repo/commits/$branch');
    // 404: no such repository or branch; 409: an empty repository; 422: no commit by that name
    if (const {404, 409, 422}.contains(answer.status)) return null;
    if (const {301, 302, 307, 308}.contains(answer.status)) {
      throw RemoteRegistryException('$repo has moved on GitHub: use its present owner/name');
    }
    final data = answer.status == 200 ? _json(answer.body) : null;
    final sha = data is Map ? data['sha'] : null;
    // (not the branch's name instead: then nothing would say which code was installed)
    if (sha is! String || !isCommit(sha)) {
      throw RemoteRegistryException('Could not find the commit of $repo@$branch (HTTP ${answer.status})${_limited(answer)}');
    }
    _commits['$repo@$branch'] = (sha.toLowerCase(), DateTime.now());
    return sha.toLowerCase();
  }

  /// Installs a component into the components folder of [config], once the project compiles with it. [commit] is the one the
  /// visitor looked at, whatever [branch] points to by now.
  static Future<({String path, String commit, String sha256})> install(String file, LynConfig config,
      {String repo = defaultRepo, String branch = defaultBranch, String? commit, bool overwrite = false}) async {
    final path = file.replaceFirst(RegExp('^/+'), '');
    if (!_isComponent(path)) throw RemoteRegistryException("Only .lynd, .ldart or .lyn-ui.json component files can be installed: '$path'");
    _checkBranch(branch);
    if (commit != null && !isCommit(commit)) throw RemoteRegistryException("Not a commit: '$commit'");
    final got = await preview(path, repo: repo, branch: commit ?? branch);
    final lock = File('${config.root}/$lockFile');
    for (final entry in _components(_readLock(lock), lock).values) {
      if (entry is Map && entry['repo'] == repo && entry['file'] == path && entry['commit'] == got['commit'] && entry['sourceSha256'] != got['sha256']) {
        throw RemoteRegistryException('$path from $repo@${got['commit']} has another content than $lockFile says: '
            'it was changed on the way, and nothing was installed');
      }
    }
    final project = LynProject(config);
    final dir = config.componentsDir;
    final made = got['kind'] == 'bundle'
        ? UiKit.install(got['bundle'] == null ? '${got['source']}' : jsonEncode(got['bundle']), dir, overwrite: overwrite, project: project)
        : UiKit.installSource(UiKit.cleanName(_nameOf(path)), '${got['source']}', dir, overwrite: overwrite, project: project);
    final hash = _sha256(File(made).readAsBytesSync());
    _record(lock, made.startsWith('${config.root}/') ? made.substring(config.root.length + 1) : made, {
      'repo': repo,
      'branch': branch,
      'commit': got['commit'],
      'file': path,
      'url': got['url'],
      'sourceSha256': got['sha256'],
      'sha256': hash,
      'installedAt': '${DateTime.now().toUtc().toIso8601String().split('.').first}Z',
    });
    return (path: made, commit: '${got['commit']}', sha256: hash);
  }

  /// Adds an entry to the lock file as it is now: another install may have added its own meanwhile.
  static void _record(File lock, String key, Map<String, dynamic> entry) {
    try {
      final file = lock.openSync(mode: FileMode.append);
      try {
        file.lockSync(FileLock.blockingExclusive);
        final all = _readLock(lock);
        final components = {..._components(all, lock), key: entry};
        final sorted = {for (final k in components.keys.toList()..sort()) k: components[k]};
        final text = '${const JsonEncoder.withIndent('  ').convert({...all, 'lockfileVersion': 1, 'components': sorted})}\n';
        file
          ..truncateSync(0)
          ..setPositionSync(0)
          ..writeStringSync(text);
      } finally {
        file.closeSync(); // (and lets go of the lock)
      }
    } on FileSystemException catch (e) {
      throw RemoteRegistryException('Installed $key, but $lockFile could not be written: ${e.osError?.message ?? e.message}');
    }
  }

  static Map<String, dynamic> _readLock(File lock) {
    final text = lock.existsSync() ? lock.readAsStringSync() : '';
    if (text.trim().isEmpty) return const {};
    final data = _json(text);
    // Never written over: it is the record of what was installed
    return data is Map<String, dynamic> ? data : throw RemoteRegistryException('${lock.path} is not a Lyn UI lock file');
  }

  static Map<String, dynamic> _components(Map<String, dynamic> all, File lock) => switch (all['components']) {
        null when all.isEmpty => const {},
        final Map<String, dynamic> components => components,
        _ => throw RemoteRegistryException('${lock.path} is not a Lyn UI lock file'),
      };

  /// SHA-1 (40 digits) or SHA-256 (64).
  static bool isCommit(String ref) => RegExp(r'^(?:[0-9a-fA-F]{40}|[0-9a-fA-F]{64})$').hasMatch(ref);

  static void _checkRepo(String repo) {
    final m = RegExp(r'^[A-Za-z0-9_.-]+/([A-Za-z0-9_.-]+)$').firstMatch(repo);
    if (m == null || repo.split('/').any((p) => p == '.' || p == '..')) {
      throw RemoteRegistryException("Invalid GitHub repository '$repo' (expected owner/repo)");
    }
  }

  static void _checkBranch(String branch) {
    if (branch.contains('..') || !RegExp(r'^[A-Za-z0-9_./-]+$').hasMatch(branch)) throw RemoteRegistryException("Invalid branch name: '$branch'");
  }

  static bool _isPath(String file) => file.isNotEmpty && !file.startsWith('/') && !file.contains('..') && !file.contains(r'\') && !file.contains('\u0000');
  static bool _isComponent(String file) => _isPath(file) && (SourceFile.isSource(file) || file.endsWith('.lyn-ui.json'));
  static bool _isReadable(String file) => _isComponent(file) || (_isPath(file) && file.endsWith('.md'));
  static bool _isImage(String file) => _isPath(file) && RegExp(r'\.(svg|png|jpe?g|webp)$', caseSensitive: false).hasMatch(file);

  static String _nameOf(String file) => SourceFile.nameOf(file).replaceFirst(RegExp(r'\.lyn-ui\.json$'), '');
  static String _capital(String word) => word.isEmpty ? word : '${word[0].toUpperCase()}${word.substring(1)}';
  static String _text(Object? value, [String fallback = '']) => value is String || value is num ? '$value' : fallback;

  /// Anyone may add to a library: only an http or https address becomes a link.
  static String? _website(String url) {
    final uri = Uri.tryParse(url.trim());
    return uri != null && (uri.isScheme('http') || uri.isScheme('https')) && uri.host.isNotEmpty ? url.trim() : null;
  }

  static String _sha256(List<int> bytes) => bytesToHex(sha256Bytes(bytes));

  static Object? _json(String text) {
    try {
      return LynJson.decode(text);
    } on FormatException {
      return null;
    }
  }

  /// (A `?` or `#` in a name would end the path, and another file would be read than the one shown and written down.)
  static String _encoded(String path) => path.split('/').map(Uri.encodeComponent).join('/');
  static String _rawUrl(String repo, String commit, String file) => 'https://raw.githubusercontent.com/$repo/$commit/${_encoded(file)}';

  static String _limited(OutboundResponse answer) =>
      answer.status == 403 || answer.status == 429 ? ': GitHub allows 60 requests an hour without an account. Try again later' : '';

  static Future<OutboundResponse> _fetch(String url) async {
    for (var attempt = 1;; attempt++) {
      Object? failure;
      try {
        // (without following redirects: a file and its commit are read from GitHub itself or not at all)
        final answer = await Outbound.send('GET', url,
            headers: const {'User-Agent': 'lyn-studio', 'Accept': 'application/vnd.github+json'}, timeout: const Duration(seconds: 8), maxBytes: maxBytes);
        if (attempt == 3 || !const {502, 503, 504}.contains(answer.status)) return answer;
      } on Exception catch (e) {
        failure = e;
      }
      if (failure != null && (attempt == 3 || '$failure'.contains('more than'))) {
        final why = '$failure'.replaceFirst(RegExp(r'^\w*Exception: '), '');
        throw RemoteRegistryException('Could not reach GitHub: $why');
      }
      await Future<void>.delayed(Duration(milliseconds: 150 * attempt));
    }
  }
}
