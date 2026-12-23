/// How .env is read: what a line says without its comment. These lines ran a production app as in development before 0.5.2.
library;

import 'dart:io';
import 'package:lyn_dart/lyn_dart.dart';
import 'harness.dart';

String? _read(String text, String key) {
  final dir = Directory.systemTemp.createTempSync('lyn_env_');
  try {
    File('${dir.path}/.env').writeAsStringSync(text);
    Env.reset();
    Env.load(dir.path);
    return Env.loaded(key);
  } finally {
    dir.deleteSync(recursive: true);
  }
}

void registerEnvFileTests() {
  group('.env', () {
    test('a comment behind a value isn\'t part of it, so APP_ENV="production" # live is production', () {
      try {
        for (final line in [
          'APP_ENV="production" # live', "APP_ENV='production' # live", 'APP_ENV = "production"\t# live', 'APP_ENV="production" #', //
          'APP_ENV="production" # the "live" one', "APP_ENV='production' # it's 'live'", 'APP_ENV=production # live', 'APP_ENV=production\t# live',
          'export APP_ENV="production" # live\r', 'LYN_ENV="production" # live', 'export APP_ENV=production',
        ]) {
          expect(_read('\uFEFF$line\nNEXT=1\n', line.contains('LYN') ? 'LYN_ENV' : 'APP_ENV'), 'production', line);
          expect(Env.isProduction(), true, line);
        }
        // Without a byte order mark, and with Windows line endings
        for (final text in ['APP_ENV=production # x', 'A=1\r\nAPP_ENV=production\r\nB=1\r\n', 'A=1\r\nAPP_ENV="production" # x\r\nB=1\r\n']) {
          expect(_read(text, 'APP_ENV'), 'production', text);
          expect(Env.isProduction(), true, text);
        }
      } finally {
        Env.reset();
      }
    });

    test('what was read right before is read as before', () {
      try {
        for (final (written, read) in [
          ('"a # b"', 'a # b'), ("'a # b'", 'a # b'), ('a#b', 'a#b'), ('#fff', '#fff'), ('""', ''), ("''", ''), ('"', '"'), ('"a', '"a'), //
          ('"a"b"', 'a"b'), (r'"C:\dir"', r'C:\dir'), ('', ''), ('a b', 'a b'), ('"a" b', '"a" b'), ('a=b', 'a=b'),
        ]) {
          expect(_read('K=$written', 'K'), read, written);
        }
      } finally {
        Env.reset();
      }
    });
  });
}
