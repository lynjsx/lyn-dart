/// Hot Module Replacement (HMR) fingerprint tracker & SSE/JSON `/_lyn/hmr` endpoint.
/// Protected by Studio.refuseRequest (H-01) and refused in production (H-02).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../config/env.dart';
import '../core/crypto.dart';
import '../http/request.dart';
import '../http/response.dart';

class HmrFingerprint {
  final String codeHash;
  final String cssHash;
  final List<String> changed;

  const HmrFingerprint(this.codeHash, this.cssHash, [this.changed = const []]);

  Map<String, dynamic> toMap() => {
        'code': codeHash,
        'css': cssHash,
        'changed': changed,
      };
}

/// Tells open pages what version of the app they are looking at.
///
/// The code's version belongs to the running app: a file that was just saved isn't running yet, and a page that asked too early
/// would get the old one again. `lynd serve` sets it once the new app answers ([setCode]); in an app that listens by itself it
/// is what it was at the start. Stylesheets are served from their files, so theirs is looked up while pages listen.
class HmrManager {
  final String uiDir;
  final String publicDir;
  final StreamController<HmrFingerprint> _events = StreamController<HmrFingerprint>.broadcast();
  late HmrFingerprint _last;
  Timer? _watch;

  HmrManager({required this.uiDir, required this.publicDir, String? codeVersion}) {
    if (Env.isProduction()) {
      throw StateError('HMR cannot be enabled in production (H-02)');
    }
    _last = HmrFingerprint(codeVersion ?? _hash(uiDir, const ['.lynd', '.dart']), _cssHash());
    _events
      ..onListen = (() => _watch = Timer.periodic(const Duration(milliseconds: 300), (_) => refresh()))
      ..onCancel = () => _watch?.cancel();
  }

  static String _hash(String dirPath, List<String> endings) {
    final dir = Directory(dirPath);
    final lines = <String>[];
    if (dir.existsSync()) {
      for (final f in dir.listSync(recursive: true, followLinks: false).whereType<File>()) {
        if (!endings.any(f.path.endsWith)) continue;
        final stat = f.statSync();
        lines.add('${f.path}:${stat.size}:${stat.modified.microsecondsSinceEpoch}');
      }
    }
    lines.sort();
    return sha1Hex(lines.join('\n')).substring(0, 12);
  }

  String _cssHash() => _hash(publicDir, const ['.css']) + _hash(uiDir, const ['.css']);

  /// The app now runs another version of its code.
  void setCode(String version, [List<String> changed = const []]) => _set(HmrFingerprint(version, _cssHash(), changed));

  /// Looks at the stylesheets again.
  HmrFingerprint refresh() {
    _set(HmrFingerprint(_last.codeHash, _cssHash()));
    return _last;
  }

  void _set(HmrFingerprint next) {
    if (next.codeHash == _last.codeHash && next.cssHash == _last.cssHash) return;
    _last = next;
    if (!_events.isClosed) _events.add(next);
  }

  /// Handles `GET /_lyn/hmr` (SSE push when Accept includes `text/event-stream`, else JSON poll).
  LynResponse handleRequest(LynRequest request) {
    final fp = refresh();
    final accept = (request.header('accept') ?? '').toLowerCase();
    if (accept.contains('text/event-stream')) {
      final ctrl = StreamController<String>();
      ctrl.add('retry: 500\ndata: ${jsonEncode(fp.toMap())}\n\n');
      final sub = _events.stream.listen((next) {
        if (!ctrl.isClosed) ctrl.add('data: ${jsonEncode(next.toMap())}\n\n');
      });
      ctrl.onCancel = sub.cancel;
      return LynResponse.sse(ctrl.stream);
    }
    return LynResponse.json(fp.toMap(), headers: {'Cache-Control': 'no-store'});
  }

  void dispose() {
    _watch?.cancel();
    _events.close();
  }
}
