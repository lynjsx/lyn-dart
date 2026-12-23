/// Whether a request comes from this computer, for what only the developer may use: Lyn Studio, hot reload, the Admin
/// Console without a sign-in, and its quick sign-in.
///
/// A connection from 127.0.0.1 isn't enough: a tunnel (ngrok, cloudflared) or a reverse proxy runs on this computer too,
/// and connects from 127.0.0.1 for a visitor anywhere. Most say who they connect for in a header, so every address in such
/// a header has to be this computer's as well. The headers can only make a visitor less local: one who connects from
/// elsewhere and sends `X-Forwarded-For: 127.0.0.1` stays remote.
///
/// What passes on no address can't be told from a local browser: raw TCP (`ssh -R`, `ngrok tcp`), and a proxy that isn't
/// set to send `X-Forwarded-For`, such as nginx with only `proxy_pass`.
library;

import 'dart:typed_data';

abstract final class LocalVisitor {
  /// How the names of the headers end in which proxies pass on the visitor's address (`X-Forwarded-For`,
  /// `X-Original-Forwarded-For`, `CF-Connecting-IP`, `Fly-Client-IP`), in the order in which they are looked at.
  static const List<String> _addressHeaders = ['forwarded-for', 'real-ip', 'connecting-ip', 'client-ip'];

  /// [peer] is the address that connected (`LynRequest.remoteAddress`), never one from a header; '' when it isn't known.
  static bool isLocal(String peer, Map<String, String> headers) => isLoopback(peer) && remoteHeader(headers) == null;

  /// The first header that says the request was made for someone elsewhere, as "Name: value", or null.
  static String? remoteHeader(Map<String, String> headers) {
    // X_Forwarded_For and X.Forwarded.For are X-Forwarded-For to CGI-style servers, so to this too
    final named = [for (final h in headers.entries) (_headerName(h.key), _trimBlanks(h.value))];
    for (final h in headers.entries) {
      // No header has a blank in its name: a server made it of a folded line and the header after it
      if (_trimBlanks(h.value).isNotEmpty && h.key.contains(RegExp(r'\s'))) return _shown(_headerName(h.key), _trimBlanks(h.value));
    }
    String? host;
    for (final (name, value) in named) {
      if (name == 'host') host ??= hostName(value);
    }
    for (final known in const [..._addressHeaders, 'forwarded', 'x-forwarded-host']) {
      final address = _addressHeaders.contains(known);
      for (final (name, value) in named) {
        if (value.isEmpty || !(address ? name.endsWith(known) : name == known)) continue;
        final remote = switch (known) {
          'forwarded' => _isForwardedElsewhere(value, host),
          // A tunnel that asks for localhost here tells the name the visitor used
          'x-forwarded-host' => value.split(',').any((h) => _isOtherHost(h, host)),
          _ => value.split(',').any(_isRemoteHop),
        };
        if (remote) return _shown(name, value);
      }
    }
    return null;
  }

  /// For a refusal: which header told, when one did. Otherwise nothing.
  static String reason(Map<String, String> headers) {
    final header = remoteHeader(headers);
    return header == null
        ? ''
        : '. This request is from another computer, or came through a proxy or tunnel ($header): open it at localhost,'
            ' on the port `lynd serve` shows';
  }

  /// Whether [address] is this computer's: 127.0.0.0/8 or ::1, also written ::ffff:127.0.0.1, or `localhost`.
  static bool isLoopback(String address) {
    final text = _trimBlanks(address).toLowerCase();
    if (text == 'localhost') return true;
    final ip = _parseIp(text);
    if (ip == null) return false;
    if (ip.length == 4) return ip[0] == 127;
    if (ip.take(10).any((b) => b != 0)) return false;
    if (ip[10] == 0xff && ip[11] == 0xff) return ip[12] == 127;
    return ip.skip(10).take(5).every((b) => b == 0) && ip[15] == 1;
  }

  /// Whether a `Host` header names this computer: localhost, *.localhost, 127.0.0.1 or [::1], with any port.
  static bool isLocalHost(String host) {
    final name = hostName(host);
    return name != null && (name == 'localhost' || name.endsWith('.localhost') || isLoopback(name));
  }

  /// The name in a `Host` header, in small letters, without its port or IPv6 brackets: "[::1]:8080" is "::1". Null when it
  /// is no name with maybe a port: what is left of `localhost:80@evil.test` or `[::1].evil.test` names nothing.
  static String? hostName(String host) {
    final text = _trimBlanks(host).toLowerCase(); // (not a NUL, which makes it a name nobody has)
    final ip6 = RegExp(r'^(?:\[([^\[\]]*)\](?::[0-9]*)?|([^:]*:[^:]*:.*))$').firstMatch(text);
    if (ip6 != null) {
      final address = ip6[1] ?? ip6[2]!; // (the second: a bare IPv6 address)
      return address.contains(':') && _parseIp(address) != null ? address : null;
    }
    return RegExp(r'^([\w\-\u0080-\uffff][\w.\-\u0080-\uffff]*)(?::[0-9]*)?$').firstMatch(text)?[1];
  }

  /// The address alone, 192.0.2.1:4711 or [2001:db8::1]:4711. Anything more isn't an address ("unknown", "_hidden"), and
  /// counts as remote: a quote the visitor left open can swallow what the proxy added after it.
  static bool _isRemoteHop(String raw) {
    final hop = _bare(raw);
    final parts = RegExp(r'^(?:\[([^\[\]]+)\]|([^:\[\]]+))(?::[0-9]+)?$').firstMatch(hop);
    return hop.isNotEmpty && !isLoopback(parts?[1] ?? parts?[2] ?? hop);
  }

  static bool _isOtherHost(String raw, String? host) {
    final name = _bare(raw);
    return name.isNotEmpty && !isLocalHost(name) && (host == null || hostName(name) != host);
  }

  /// One `name=value` of a Forwarded header (RFC 7239) with the separators in front of it, or its end.
  static final RegExp _pair = RegExp(
    r"""[ \t;,]*(?:([\w!#$%&'*+.^`|~-]+)[ \t]*=[ \t]*("(?:[^"\\]|\\.)*"|[^\s;,"\\]+)[ \t]*(?=[;,]|$)|$)""",
    dotAll: true,
  );

  /// Whether a Forwarded header names an address or a host elsewhere, or can't be read from end to end: `for=127.0.0.1 x`,
  /// or a quote left open, may be what a visitor sent to hide what the proxy added after it.
  static bool _isForwardedElsewhere(String value, String? host) {
    for (var at = 0; at < value.length;) {
      final pair = _pair.matchAsPrefix(value, at);
      if (pair == null) return true;
      at = pair.end;
      final given = (pair[2] ?? '').replaceAllMapped(RegExp(r'\\(.)', dotAll: true), (m) => m[1]!);
      final elsewhere = switch (pair[1]?.toLowerCase()) {
        'for' => _bare(given).isEmpty || _isRemoteHop(given),
        'host' => _isOtherHost(given, host),
        _ => false,
      };
      if (elsewhere) return true;
    }
    return false;
  }

  /// Written in full: 127.1, 0177.0.0.1 and 0x7f.0.0.1 are no addresses here, whatever a system makes of them, and nor is
  /// one with a zone (::1%eth0).
  static Uint8List? _parseIp(String text) {
    const part = r'(?:0|[1-9][0-9]{0,2})';
    if (!RegExp('^(?:[0-9a-f:]*:)?(?:$part(?:\\.$part){3})?\$').hasMatch(text) && !RegExp(r'^[0-9a-f:]*:[0-9a-f:]*$').hasMatch(text)) {
      return null;
    }
    try {
      return Uint8List.fromList(text.contains(':') ? Uri.parseIPv6Address(text) : Uri.parseIPv4Address(text));
    } on FormatException {
      return null;
    }
  }

  static String _trimBlanks(String text) => text.replaceAll(RegExp(r'^[ \t]+|[ \t]+$'), '');

  /// Without the pair of quotes around it: one that is only opened stays, and makes it unreadable.
  static String _bare(String text) {
    final t = _trimBlanks(text);
    return t.length > 1 && t.startsWith('"') && t.endsWith('"') ? _trimBlanks(t.substring(1, t.length - 1)) : t;
  }

  /// A header's name with every character other than letters and digits read as `-`, in small letters.
  static String _headerName(String name) => name.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '-');

  static String _shown(String name, String value) => '${_title(name)}: ${value.length > 100 ? '${value.substring(0, 100)}...' : value}';

  static String _title(String name) => name.split('-').map((w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1)).join('-');
}
