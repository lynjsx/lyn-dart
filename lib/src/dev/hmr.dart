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

class HmrManager {
  final String uiDir;
  final String publicDir;
  final StreamController<HmrFingerprint> _events =
      StreamController<HmrFingerprint>.broadcast();

  HmrFingerprint _last = const HmrFingerprint('', '');

  HmrManager({required this.uiDir, required this.publicDir}) {
    if (Env.isProduction()) {
      throw StateError('HMR cannot be enabled in production (H-02)');
    }
    _last = computeFingerprint();
  }

  HmrFingerprint computeFingerprint([List<String> changed = const []]) {
    final codeBuf = StringBuffer();
    final cssBuf = StringBuffer();

    void scan(String dirPath, bool isCssOnly) {
      final dir = Directory(dirPath);
      if (!dir.existsSync()) return;
      final files = dir
          .listSync(recursive: true, followLinks: false)
          .whereType<File>()
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      for (final f in files) {
        final stat = f.statSync();
        final sig = '${f.path}:${stat.size}:${stat.modified.microsecondsSinceEpoch}\n';
        if (f.path.endsWith('.css')) {
          cssBuf.write(sig);
        } else if (!isCssOnly && (f.path.endsWith('.lynd') || f.path.endsWith('.dart'))) {
          codeBuf.write(sig);
        }
      }
    }

    scan(uiDir, false);
    scan(publicDir, true);
    return HmrFingerprint(
      sha1Hex(codeBuf.toString()).substring(0, 12),
      sha1Hex(cssBuf.toString()).substring(0, 12),
      changed,
    );
  }

  HmrFingerprint refresh([List<String> changed = const []]) {
    final next = computeFingerprint(changed);
    if (next.codeHash != _last.codeHash || next.cssHash != _last.cssHash) {
      _last = next;
      if (!_events.isClosed) _events.add(next);
    }
    return _last;
  }

  void notifyChange(List<String> changed) => refresh(changed);

  /// Handles `GET /_lyn/hmr` (SSE push when Accept includes `text/event-stream`, else JSON poll).
  LynResponse handleRequest(LynRequest request) {
    final fp = refresh();
    final accept = (request.header('accept') ?? '').toLowerCase();
    if (accept.contains('text/event-stream')) {
      final ctrl = StreamController<String>();
      ctrl.add('data: ${jsonEncode(fp.toMap())}\n\n');
      final sub = _events.stream.listen((next) {
        if (!ctrl.isClosed) ctrl.add('data: ${jsonEncode(next.toMap())}\n\n');
      });
      ctrl.onCancel = () => sub.cancel();
      return LynResponse.sse(ctrl.stream);
    }
    return LynResponse.json(fp.toMap(), headers: {'Cache-Control': 'no-store'});
  }

  void dispose() => _events.close();
}
