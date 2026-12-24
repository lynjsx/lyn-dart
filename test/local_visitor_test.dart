/// Who counts as the developer at this computer. A tunnel (ngrok, cloudflared) or a proxy connects from 127.0.0.1 for
/// visitors anywhere: they must not get Studio, the Admin Console without a sign-in, or its quick sign-in.
library;

import 'package:lyn_dart/lyn_dart.dart';
import 'harness.dart';

/// What visitors of a tunnel send: its own name, or the Host rewritten to localhost, with each kind of header.
const Map<String, Map<String, String>> tunnels = {
  'its own name': {'host': 'abc.example-tunnel.dev', 'x-forwarded-for': '203.0.113.9', 'origin': 'https://abc.example-tunnel.dev'},
  'Host rewritten': {'host': 'localhost:8080', 'x-forwarded-for': '203.0.113.9'},
  'a visitor who says 127.0.0.1': {'host': 'localhost', 'x-forwarded-for': '127.0.0.1, 203.0.113.9'},
  'IPv6': {'host': 'localhost', 'x-forwarded-for': '2001:db8::7'},
  'X-Real-IP': {'host': 'localhost', 'x-real-ip': '203.0.113.9'},
  'CF-Connecting-IP': {'host': '127.0.0.1:8080', 'cf-connecting-ip': '203.0.113.9'},
  'True-Client-IP': {'host': 'localhost', 'true-client-ip': '203.0.113.9'},
  'X-Client-IP': {'host': 'localhost', 'x-client-ip': '203.0.113.9'},
  'X-Cluster-Client-IP': {'host': 'localhost', 'x-cluster-client-ip': '203.0.113.9'},
  'Fly-Client-IP': {'host': 'localhost', 'fly-client-ip': '203.0.113.9'},
  'a longer name': {'host': 'localhost', 'x-original-forwarded-for': '203.0.113.9'},
  'a longer name, of another header': {'host': 'localhost', 'x-azure-fly-client-ip': '203.0.113.9'},
  'with underscores': {'host': 'localhost', 'X_Forwarded_For': '203.0.113.9'},
  'with dots': {'host': 'localhost', 'X.Forwarded.For': '203.0.113.9'},
  'the visitor\'s own beside the tunnel\'s': {'host': 'localhost', 'x_forwarded_for': '127.0.0.1', 'x-forwarded-for': '203.0.113.9'},
  'a tunnel in front of a local proxy': {'host': 'localhost', 'x-forwarded-for': '203.0.113.9:4000, 127.0.0.1'},
  'Forwarded after a quote the visitor left open': {'host': 'localhost', 'forwarded': 'for="127.0.0.1:, for="203.0.113.9:4711";host="localhost:8080"'},
  'the same with a bracket': {'host': 'localhost', 'forwarded': 'for="[::1], for="[2001:db8::7]:4711"'},
  'the same without quotes of its own': {'host': 'localhost', 'forwarded': 'for="127.0.0.1:, for=203.0.113.9'},
  'a quote left open at the end': {'host': 'localhost', 'forwarded': 'for="127.0.0.1'},
  'a quote left open, with a sign too many': {'host': 'localhost', 'x-forwarded-for': '"127.0.0.1x'},
  'Forwarded with a second address after a blank': {'host': 'localhost', 'forwarded': 'for=127.0.0.1 for=203.0.113.9'},
  'Forwarded with text after the quotes': {'host': 'localhost', 'forwarded': 'for="127.0.0.1"x'},
  'Fastly-Client-IP': {'host': 'localhost', 'fastly-client-ip': '203.0.113.9'},
  'another spelling': {'host': 'localhost', 'x_envoy.connecting_ip': '203.0.113.9'},
  'a name without a dash in front': {'host': 'localhost', 'Real_IP': '203.0.113.9'},
  'a name with a blank in it': {'host': 'localhost', 'x-a: 1 x-other': '127.0.0.1'},
  'Forwarded with a word after the address': {'host': 'localhost', 'forwarded': 'for=127.0.0.1 evil'},
  'an open quote around the proxy\'s own': {'host': 'localhost', 'forwarded': 'for=127.0.0.1;ext="a, for=203.0.113.9'},
  'for= after a space': {'host': 'localhost', 'forwarded': 'proto=https for=203.0.113.9'},
  'for= that is not in front': {'host': 'localhost', 'forwarded': 'proto=https;by=127.0.0.1; for=203.0.113.9'},
  'for= without an address': {'host': 'localhost', 'forwarded': 'for='},
  'for= with an empty text': {'host': 'localhost', 'forwarded': 'for=""'},
  'no pairs': {'host': 'localhost', 'forwarded': '127.0.0.1'},
  'an escape in the quotes': {'host': 'localhost', 'forwarded': r'for="\203.0.113.9"'},
  'an open quote in X-Forwarded-For': {'host': 'localhost', 'x-forwarded-for': '"127.0.0.1'},
  'a quote at its end': {'host': 'localhost', 'x-forwarded-for': '127.0.0.1"'},
  'an open quote around a name': {'host': 'localhost', 'x-forwarded-host': '"localhost'},
  'more than an address': {'host': 'localhost', 'x-forwarded-for': '127.0.0.1:80 203.0.113.9'},
  'Forwarded': {'host': 'localhost', 'forwarded': 'for=127.0.0.1, for="[2001:db8::7]:4711";proto=https'},
  'FORWARDED': {'host': 'localhost', 'FORWARDED': 'FOR = 203.0.113.9'},
  'an address it hides': {'host': 'localhost', 'x-forwarded-for': 'unknown'},
  'an obfuscated address': {'host': 'localhost', 'forwarded': 'for=_hidden'},
  'an address with a zone': {'host': 'localhost', 'x-forwarded-for': '::1%eth0'},
  'only the name': {'host': 'localhost', 'x-forwarded-host': 'abc.example-tunnel.dev'},
  'only the name, second in a list': {'host': 'localhost', 'x-forwarded-host': 'localhost, abc.example-tunnel.dev'},
  'only the name, in Forwarded': {'host': 'localhost', 'forwarded': 'proto=https;Host="abc.example-tunnel.dev:443"'},
};

const Map<String, Map<String, String>> atThisComputer = {
  'localhost': {'host': 'localhost:8080', 'origin': 'http://localhost:8080', 'sec-fetch-site': 'same-origin'},
  '127.0.0.1': {'host': '127.0.0.1:8080'},
  '[::1]': {'host': '[::1]:8080'},
  'app.localhost': {'host': 'app.localhost'},
  'no Host': {},
  'behind a local proxy': {'host': 'localhost:8080', 'x-forwarded-for': '127.0.0.1', 'x-forwarded-host': 'localhost:8080', 'x-forwarded-proto': 'http'},
  'behind two': {'host': 'localhost', 'x-forwarded-for': '::1, 127.0.0.1:4711', 'via': '1.1 proxy'},
  'a local proxy that says Forwarded': {'host': 'localhost', 'forwarded': 'for="[::1]:4711";proto=http;host=localhost:8080', 'x-real-ip': '::1'},
  'another name of this computer': {'host': '127.0.0.1:8080', 'x-forwarded-host': 'localhost:8080', 'x-forwarded-for': '127.0.0.1'},
  'an empty header': {'host': 'localhost', 'x-forwarded-for': ''},
  'Forwarded in every way it may be written': {
    'host': 'localhost',
    'forwarded': r'ext="a\"b, for=203.0.113.9";FOR = "127.0.0.\1" , ,for=[::1]:80;by=203.0.113.9;',
  },
  'quotes in pairs': {'host': 'localhost', 'x-forwarded-for': '"127.0.0.1", "[::1]:80"', 'x-forwarded-host': '"localhost:8080"'},
};

/// Values that name nothing here, though the start of some does.
const List<String> oddHosts = [
  '[::1].evil.test', '[::1]evil.test', '[::1]:80x', '[127.0.0.1]', '[::1%25eth0]', 'localhost:80evil.test', 'localhost:80:80',
  '127.0.0.1:80@evil.test', 'user:pw@localhost', 'localhost:abc', 'localhost/x', 'localhost.', '.localhost', '*.localhost', 'a b.localhost',
  'localhost\n', 'localhost\u0000', '127.evil.test', '127.0.0.1.evil.test', '127.1', '0177.0.0.1', '0x7f.0.0.1', '2130706433',
];

void registerLocalVisitorTests() {
  group('Local visitor', () {
    test('addresses of this computer are loopback ones, written in full', () {
      for (final ip in ['127.0.0.1', '127.8.9.10', '::1', '0:0:0:0:0:0:0:1', '::ffff:127.0.0.1', '::FFFF:7f00:1', ' 127.0.0.1 ', 'localhost', 'LOCALHOST']) {
        expectTrue(LocalVisitor.isLoopback(ip), '$ip is this computer');
      }
      for (final ip in [
        '', '128.0.0.1', '10.0.0.1', '0.0.0.0', '::', '::2', '1::1', '::1:1', '::ffff:10.0.0.1', '::127.0.0.1', '2001:db8::1', '127.0.0.1.evil.test', //
        '127.evil.example', '127.1', '127.0.1', '2130706433', '0177.0.0.1', '127.0.0.01', '0x7f.0.0.1', '0x7f000001', '127.0.0.256', '::1%lo0', '::1%25lo0',
        'unknown', '127.0.0.1\u0000', '１27.0.0.1', '::1::', ':::1', ':127.0.0.1',
      ]) {
        expectFalse(LocalVisitor.isLoopback(ip), "'$ip' isn't");
      }
    });

    test('a Host is a name with maybe a port, and nothing else', () {
      for (final host in ['localhost', 'LOCALHOST:8080', 'localhost:', 'a.localhost', '127.0.0.1:80', '[::1]', '[::1]:80', '::1', ' localhost ']) {
        expectTrue(LocalVisitor.isLocalHost(host), '$host names this computer');
      }
      for (final host in [
        '', ':80', '[]', '[::1', 'evil.test', 'localhost.evil.test', 'evillocalhost', 'localhost@evil.test', '192.168.1.5', '0.0.0.0', '[2001:db8::1]', ...oddHosts,
      ]) {
        expectFalse(LocalVisitor.isLocalHost(host), "$host doesn't");
      }
      expect(LocalVisitor.hostName('Bücher.example:80'), 'bücher.example');
      expect(LocalVisitor.hostName('[2001:DB8::1]:80'), '2001:db8::1');
    });

    test('every header that passes on an address makes a visitor of a tunnel remote; loopback addresses do not', () {
      tunnels.forEach((name, headers) {
        expectTrue(LocalVisitor.remoteHeader(headers) != null, 'a visitor of a tunnel: $name');
        expectFalse(LocalVisitor.isLocal('127.0.0.1', headers), name);
        expectFalse(LynRequest(method: 'GET', rawUri: '/', headers: headers, remoteAddress: '127.0.0.1').isLocal(), name);
      });
      atThisComputer.forEach((name, headers) {
        expect(LocalVisitor.remoteHeader(headers), null, 'at this computer: $name');
        expectTrue(LocalVisitor.isLocal('::1', headers), name);
        expectTrue(LynRequest(method: 'GET', rawUri: '/', headers: headers, remoteAddress: '127.0.0.1').isLocal(), name);
      });
      // The name the app is known by, passed on by a local proxy
      expect(LocalVisitor.remoteHeader({'host': 'myapp.test', 'x-forwarded-host': 'myapp.test:443'}), null);
      expect(LocalVisitor.remoteHeader({'host': 'myapp.test', 'forwarded': 'host=myapp.test'}), null);
      expectTrue(LocalVisitor.remoteHeader({'x-forwarded-host': 'no name'}) != null, 'no name, and no Host to compare it with');
    });

    test('headers never make one who connects from elsewhere local, nor one whose address is not known', () {
      for (final peer in ['192.168.1.20', '', 'unknown', '203.0.113.9']) {
        expectFalse(LocalVisitor.isLocal(peer, {'x-forwarded-for': '127.0.0.1', 'host': 'localhost'}), peer);
      }
      expectFalse(LynRequest(method: 'GET', rawUri: '/', headers: const {'host': 'localhost'}).isLocal(), 'nobody said who connected');
      LynRequest.trustProxies(['192.168.0.0/16', '127.0.0.1']);
      try {
        final behind = LynRequest(method: 'GET', rawUri: '/', headers: const {'host': 'localhost', 'x-forwarded-for': '127.0.0.1'}, remoteAddress: '192.168.1.20');
        expect(behind.clientIp, '127.0.0.1', 'the app believes the proxy it trusts');
        expectFalse(behind.isLocal(), 'who the developer is, it does not decide');
      } finally {
        LynRequest.clearTrustedProxies();
      }
    });

    test('a refusal says which header told, and where to open the page', () {
      expect(LocalVisitor.reason(const {}), '');
      expectContains(LocalVisitor.reason(const {'x_real_ip': '203.0.113.9'}), '(X-Real-Ip: 203.0.113.9): open it at localhost');
      expect(LocalVisitor.remoteHeader(const {'x-real-ip': '198.51.100.1', 'x-forwarded-for': '203.0.113.9'}), 'X-Forwarded-For: 203.0.113.9');
      expectTrue(LocalVisitor.reason({'x-forwarded-for': '9' * 5000}).length < 320);
    });

    test('a request at a name of the app is local only when that name is given', () {
      LynRequest at(String host) => LynRequest(method: 'GET', rawUri: '/', headers: {'host': host}, remoteAddress: '::1');
      expectFalse(at('myapp.test').isLocal());
      expectTrue(at('myapp.test:80').isLocal(hosts: ['myapp.test']));
      expectFalse(at('myapp.test').isLocalName);
      for (final host in oddHosts) {
        expectFalse(at(host).isLocal(hosts: ['myapp.test']), host);
      }
    });
  });

  group('Redirects', () {
    test('no path leads a browser to another site: tabs, newlines, NUL and backslashes are encoded', () {
      for (final path in ['/\t/evil.example/', '/\n/evil.example/', '/\r/evil.example/', '/\u0000/evil.example/', '/\\evil.example/', '\\\\evil.example', '/\t\\evil.example', '//evil.example', '///evil.example//']) {
        final to = LynRouter.canonicalRedirectPath(path)!;
        expectTrue(RegExp(r'^/[^/\\\x00-\x20]').hasMatch(to), 'from ${Uri.encodeFull(path)} to $to');
        expectFalse(RegExp(r'[\x00-\x20\\\x7f]').hasMatch(to), to);
        expect(LynRouter.canonicalRedirectPath(to), null, 'and there it ends');
      }
      expect(LynRouter.canonicalRedirectPath('/\t/evil.example'), '/%09/evil.example');
      expect(LynRouter.canonicalRedirectPath('/caf%C3%A9/'), '/caf%C3%A9');
    });

    test('Page.redirect() refuses the same', () {
      for (final to in ['/\t/evil.example', '/\n/evil.example', '/\r\n/evil.example', '/\u0000/evil.example', '/\\evil.example', '//evil.example']) {
        expectThrows<ArgumentError>(() => Page.validateRedirectUrl(to), to);
        expectThrows<ArgumentError>(() => LynResponse.redirect(to), to);
      }
      expectThrows<ArgumentError>(() => Page.validateRedirectUrl('java\tscript:alert(1)', external: true));
      expect(Page.validateRedirectUrl('/orders?page=2'), '/orders?page=2');
    });

    test('what a browser drops in front of an address makes it another site\'s; a control character is refused in every case', () {
      for (final to in [' //evil.example', ' /inside', '  ?page=2', '\u00a0/inside', '\ufeff//evil.example', 'http:/evil.example', 'HTTP:evil.example', ' https://evil.example']) {
        expectThrows<ArgumentError>(() => Page.validateRedirectUrl(to), to);
        expectThrows<ArgumentError>(() => LynResponse.redirect(to), to);
      }
      expect(Page.validateRedirectUrl(' https://partner.example/a', external: true), 'https://partner.example/a');
      expect(Page.validateRedirectUrl(' /inside', external: true), '/inside');
      for (final to in ['\x01//evil.example', '/a\x1fb', '/a\x7f', '/a\x00', '/\t/evil.example', 'https://partner.example/\n', '\r/a', '/a\x0b', '/a\x0c']) {
        for (final external in [false, true]) {
          expectThrows<ArgumentError>(() => Page.validateRedirectUrl(to, external: external), '${Uri.encodeFull(to)}, external: $external');
          expectThrows<ArgumentError>(() => LynResponse.redirect(to, external: external), Uri.encodeFull(to));
        }
      }
    });
  });
}
