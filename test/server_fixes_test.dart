/// What the guides of 0.8.1 listed as not safe or not working yet, on the server's side. Each test fails without its fix.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:lyn_dart/lyn_dart.dart';
import 'harness.dart';

const _json = {'content-type': 'application/json'};
const _admin = {'x-lyn-admin': '1', 'content-type': 'application/json', 'host': 'localhost:8080'};

void registerServerFixesTests() {
  group('Local requests', () {
    test('a proxied request or one for another host is not local for the admin console, its dev login and Studio', () async {
      Env.reset();
      final app = LynApp()
        ..hot()
        ..studio()
        ..admin(allowLoopbackDev: true);
      Future<int> get(String path, Map<String, String> headers, {String from = '127.0.0.1'}) async =>
          (await app.handle(LynRequest(method: 'GET', rawUri: path, headers: headers, remoteAddr: from))).status;
      Future<int> devLogin(Map<String, String> headers) async => (await app.handle(LynRequest(
            method: 'POST', rawUri: '/_lyn/admin/api/dev-login', headers: {..._admin, ...headers}, body: '{}'))).status;

      const paths = ['/_lyn/admin/api/schema', '/_lyn/studio/api/overview', '/_lyn/hmr'];
      for (final path in paths) {
        expect(await get(path, _admin), 200, path);
        expect(await get(path, {..._admin, 'host': '[::1]:8080'}, from: '::1'), 200, path);
        for (final proxied in [
          {'x-forwarded-for': '203.0.113.9'}, {'forwarded': 'for=203.0.113.9'}, {'x-real-ip': '203.0.113.9'},
          {'via': '1.1 caddy'}, {'host': 'shop.example.com'}, {'host': '192.168.1.20:8080'},
        ]) {
          expect(await get(path, {..._admin, ...proxied}), 403, '$path $proxied');
        }
        expect(await get(path, _admin, from: '203.0.113.9'), 403, path);
      }
      expect(await devLogin({}), 200);
      expect(await devLogin({'x-forwarded-for': '203.0.113.9'}), 403);
      expect(await devLogin({'host': 'shop.example.com'}), 403);

      // Also when a password is set: the dev login must not be a way around it
      Env.set('LYN_ADMIN_PASSWORD', 'secret');
      try {
        expect(await devLogin({'host': 'shop.example.com'}), 403);
        expect(await get('/_lyn/admin/api/schema', {..._admin, 'x-forwarded-for': '203.0.113.9'}), 401);
      } finally {
        Env.reset();
      }
    });
  });
}
