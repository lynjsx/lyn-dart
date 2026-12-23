/// Hardened Mailer with RFC 5322/2047 display-name protection (#17), SMTP STARTTLS/SSL
/// downgrade & CR-CRLF dot-stuffing protection (H-28 & #8), Resend/Postmark/Mailgun HTTP API
/// (via OutboundHttp — H-31), 0600/0700 LogTransport (H-30), and Mailer.fake() assertions.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import '../core/crypto.dart';
import '../dev/activity_store.dart';
import '../http/outbound.dart';
import '../queue/queue.dart';
import '../runtime/lyn_node.dart';

class MailAddress {
  final String email;
  final String? name;

  MailAddress(this.email, [this.name]) {
    _validateEmail(email);
    if (name != null) _assertNoControlChars(name!, 'display name');
  }

  /// Formats RFC 5322 quoted or RFC 2047 encoded display names to stop recipient injection (#17).
  String format() {
    if (name == null || name!.trim().isEmpty) return email;
    final clean = name!.trim();
    final isAscii = clean.codeUnits.every((c) => c >= 32 && c < 127);
    if (!isAscii) {
      final b64 = base64.encode(utf8.encode(clean));
      return '=?UTF-8?B?$b64?= <$email>';
    }
    final hasSpecials = RegExp(r'[()<>@,;:\\".\[\]]').hasMatch(clean);
    if (hasSpecials) {
      final escaped = clean.replaceAll('\\', r'\\').replaceAll('"', r'\"');
      return '"$escaped" <$email>';
    }
    return '$clean <$email>';
  }

  /// The addresses of a header: `ann@x.example, "Lee, \"Bo\"" <bo@x.example>`.
  static List<MailAddress> list(String header) => [
        for (final m in RegExp(r'(?:"(?:[^"\\]|\\.)*"|[^",])+').allMatches(header))
          if (m[0]!.trim() case final one when one.isNotEmpty)
            switch (RegExp(r'^(.*?)\s*<([^<>]*)>$').firstMatch(one)) {
              null => MailAddress(one),
              final a => MailAddress(a[2]!.trim(), a[1]!.isEmpty ? null : a[1]!.replaceAllMapped(RegExp(r'^"|"$|\\(.)'), (q) => q[1] ?? '')),
            },
      ];

  static void _validateEmail(String email) {
    _assertNoControlChars(email, 'email');
    if (email.contains('"') || email.contains(' ') || email.contains(',') ||
        email.contains('<') || email.contains('>')) {
      throw ArgumentError('Invalid email address "$email" (#17)');
    }
    if (!RegExp(r'^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$').hasMatch(email)) {
      throw ArgumentError('Malformed email address "$email"');
    }
  }

  static void _assertNoControlChars(String s, String label) {
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c == 0 || c == 10 || c == 13) {
        throw ArgumentError('Mail $label cannot contain CR, LF, or NUL (H-08)');
      }
    }
  }
}

/// A file that goes with a message.
class MailAttachment {
  final String name;
  final Uint8List bytes;
  final String contentType;

  MailAttachment(this.name, List<int> bytes, [String? contentType])
      : bytes = bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
        contentType = contentType ?? _typeOf(name) {
    MailAddress._assertNoControlChars(name, 'attachment name');
    if (name.isEmpty || name.contains('/') || name.contains('\\')) throw ArgumentError('"$name" can\'t be the name of an attachment');
    if (!RegExp(r'^[\w.+-]+/[\w.+-]+(; ?[\w-]+=[\w.-]+)*$').hasMatch(this.contentType)) {
      throw ArgumentError('"$contentType" is no content type');
    }
  }

  static String _typeOf(String name) => switch (name.split('.').last.toLowerCase()) {
        'pdf' => 'application/pdf',
        'txt' => 'text/plain; charset=utf-8',
        'csv' => 'text/csv; charset=utf-8',
        'html' => 'text/html; charset=utf-8',
        'ics' => 'text/calendar; charset=utf-8',
        'json' => 'application/json',
        'zip' => 'application/zip',
        'png' => 'image/png',
        'jpg' || 'jpeg' => 'image/jpeg',
        'gif' => 'image/gif',
        'webp' => 'image/webp',
        _ => 'application/octet-stream',
      };

  /// The name in a header: quoted, and for letters outside ASCII as in RFC 2231 too.
  String get _disposition {
    final plain = name.replaceAll(RegExp(r'[^\x20-\x7e]'), '_').replaceAll('"', "'");
    if (plain == name) return 'attachment; filename="$name"';
    return 'attachment; filename="$plain";\r\n filename*=UTF-8\'\'${Uri.encodeComponent(name).replaceAllMapped(RegExp(r"['()*!]"), (m) => '%${m[0]!.codeUnitAt(0).toRadixString(16).toUpperCase()}')}';
  }
}

class MailMessage {
  MailAddress? fromAddr;
  MailAddress? replyToAddr;
  final List<MailAddress> toAddrs = [];
  final List<MailAddress> ccAddrs = [];
  final List<MailAddress> bccAddrs = [];
  String subjectLine = '';
  String? htmlBody;
  String? textBody;
  final Map<String, String> customHeaders = {};
  final List<MailAttachment> attachments = [];

  /// The headers that [toMime] made last, besides those of the addresses and the subject.
  List<(String, String)>? _written;

  /// What a mail client would show under "all headers": those of the message as it was handed over, or what the app set where
  /// the mailer makes none.
  Iterable<(String, String)> get topHeaders => _written ?? customHeaders.entries.map((h) => (h.key, h.value));

  MailMessage();

  /// Sends a file along: `attach('invoice.pdf', bytes)`. The type comes from the name unless it is given.
  MailMessage attach(String name, List<int> bytes, {String? contentType}) {
    attachments.add(MailAttachment(name, bytes, contentType));
    return this;
  }

  MailMessage attachFile(String path, {String? name, String? contentType}) =>
      attach(name ?? File(path).uri.pathSegments.last, File(path).readAsBytesSync(), contentType: contentType);

  MailMessage from(String email, [String? name]) {
    fromAddr = MailAddress(email, name);
    return this;
  }

  MailMessage replyTo(String email, [String? name]) {
    replyToAddr = MailAddress(email, name);
    return this;
  }

  MailMessage to(String email, [String? name]) {
    toAddrs.add(MailAddress(email, name));
    return this;
  }

  MailMessage cc(String email, [String? name]) {
    ccAddrs.add(MailAddress(email, name));
    return this;
  }

  MailMessage bcc(String email, [String? name]) {
    bccAddrs.add(MailAddress(email, name));
    return this;
  }

  MailMessage subject(String value) {
    MailAddress._assertNoControlChars(value, 'subject');
    subjectLine = value;
    return this;
  }

  MailMessage html(dynamic value) {
    htmlBody = value is LynNode ? value.html : value.toString();
    return this;
  }

  MailMessage text(String value) {
    textBody = value;
    return this;
  }

  /// `Bcc` is what [bcc] does: those addresses get the mail, and nobody sees them in it.
  MailMessage header(String name, String value) {
    if (name.contains(':') || name.contains(' ')) {
      throw ArgumentError('Invalid mail header name "$name" (#17)');
    }
    MailAddress._assertNoControlChars(name, 'header name');
    MailAddress._assertNoControlChars(value, 'header value');
    if (name.toLowerCase() == 'bcc') {
      bccAddrs.addAll(MailAddress.list(value));
      return this;
    }
    customHeaders[name] = value;
    return this;
  }

  Map<String, dynamic> toMap() {
    Map<String, dynamic>? one(MailAddress? a) => a == null ? null : {'email': a.email, 'name': a.name};
    return {
      'from': one(fromAddr),
      'replyTo': one(replyToAddr),
      'to': toAddrs.map(one).toList(),
      'cc': ccAddrs.map(one).toList(),
      'bcc': bccAddrs.map(one).toList(),
      'subject': subjectLine,
      'html': htmlBody,
      'text': textBody,
      'headers': {...customHeaders},
      if (attachments.isNotEmpty)
        'attachments': [for (final a in attachments) {'name': a.name, 'type': a.contentType, 'data': base64.encode(a.bytes)}],
    };
  }

  factory MailMessage.fromMap(Map<String, dynamic> map) {
    MailAddress? one(dynamic a) => a is Map ? MailAddress(a['email'] as String, a['name'] as String?) : null;
    Iterable<MailAddress> all(dynamic list) => (list as List? ?? const []).map(one).nonNulls;
    final m = MailMessage()
      ..fromAddr = one(map['from'])
      ..replyToAddr = one(map['replyTo'])
      ..htmlBody = map['html'] as String?
      ..textBody = map['text'] as String?
      ..subject(map['subject'] as String? ?? '');
    m.toAddrs.addAll(all(map['to']));
    m.ccAddrs.addAll(all(map['cc']));
    m.bccAddrs.addAll(all(map['bcc']));
    (map['headers'] as Map? ?? const {}).forEach((k, v) => m.header('$k', '$v'));
    for (final a in (map['attachments'] as List? ?? const []).cast<Map<dynamic, dynamic>>()) {
      m.attach(a['name'] as String, base64.decode(a['data'] as String), contentType: a['type'] as String);
    }
    return m;
  }

  List<String> get allRecipients => [
        ...toAddrs.map((a) => a.email),
        ...ccAddrs.map((a) => a.email),
        ...bccAddrs.map((a) => a.email),
      ];

  /// RFC 2047: letters outside ASCII, in lines of at most 78 characters.
  static String _encodedWords(String text) {
    if (text.codeUnits.every((c) => c < 127)) return text;
    final words = <String>[];
    var part = '';
    for (final rune in text.runes) {
      final next = part + String.fromCharCode(rune);
      if (utf8.encode(next).length > 39) {
        words.add(part);
        part = String.fromCharCode(rune);
      } else {
        part = next;
      }
    }
    words.add(part);
    return words.map((w) => '=?UTF-8?B?${base64.encode(utf8.encode(w))}?=').join('\r\n ');
  }

  /// Base64 in lines of 76 characters: servers may refuse a line of more than 998.
  static String _base64Lines(List<int> bytes) =>
      base64.encode(bytes).replaceAllMapped(RegExp('.{76}(?=.)'), (m) => '${m[0]}\r\n');

  String toMime() {
    final sb = StringBuffer();
    if (fromAddr != null) sb.write('From: ${fromAddr!.format()}\r\n');
    if (toAddrs.isNotEmpty) {
      sb.write('To: ${toAddrs.map((a) => a.format()).join(', ')}\r\n');
    }
    if (ccAddrs.isNotEmpty) {
      sb.write('Cc: ${ccAddrs.map((a) => a.format()).join(', ')}\r\n');
    }
    if (replyToAddr != null) sb.write('Reply-To: ${replyToAddr!.format()}\r\n');
    sb.write('Subject: ${_encodedWords(subjectLine)}\r\n');
    final own = customHeaders.keys.map((k) => k.toLowerCase()).toSet();
    final written = [
      if (!own.contains('date')) ('Date', HttpDate.format(DateTime.now().toUtc()).replaceFirst('GMT', '+0000')),
      if (!own.contains('message-id')) ('Message-ID', '<${randomHex(16)}@${fromAddr?.email.split('@').last ?? 'localhost'}>'),
      ('MIME-Version', '1.0'),
      for (final h in customHeaders.entries) (h.key, h.value),
    ];
    _written = written;
    for (final (name, value) in written) {
      sb.write('$name: $value\r\n');
    }

    String part(String type, String text) =>
        'Content-Type: $type; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n${_base64Lines(utf8.encode(text))}\r\n';
    String several(String kind, List<String> parts) {
      final boundary = 'lyn_${randomHex(12)}';
      return 'Content-Type: multipart/$kind; boundary="$boundary"\r\n\r\n${parts.map((p) => '--$boundary\r\n$p').join()}--$boundary--\r\n';
    }

    final body = htmlBody != null && textBody != null
        ? several('alternative', [part('text/plain', textBody!), part('text/html', htmlBody!)])
        : htmlBody != null
            ? part('text/html', htmlBody!)
            : part('text/plain', textBody ?? '');
    sb.write(attachments.isEmpty
        ? body
        : several('mixed', [
            body,
            for (final a in attachments)
              'Content-Type: ${a.contentType}\r\nContent-Transfer-Encoding: base64\r\nContent-Disposition: ${a._disposition}\r\n\r\n${_base64Lines(a.bytes)}\r\n',
          ]));
    return sb.toString();
  }
}

abstract class MailTransport {
  Future<void> send(MailMessage message);
}

class ArrayMailTransport implements MailTransport {
  final List<MailMessage> messages = [];

  @override
  Future<void> send(MailMessage message) async {
    messages.add(message);
  }

  void clear() => messages.clear();
}

/// Log transport writing mail logs with 0600 permissions inside a 0700 folder (H-30).
class LogMailTransport implements MailTransport {
  final String filePath;

  LogMailTransport(this.filePath) {
    final parent = File(filePath).parent;
    if (!parent.existsSync()) {
      parent.createSync(recursive: true);
      if (!Platform.isWindows) {
        try {
          Process.runSync('chmod', ['700', parent.path]);
        } catch (_) {}
      }
    }
  }

  @override
  Future<void> send(MailMessage message) async {
    final f = File(filePath);
    final entry = '=== MAIL ${DateTime.now().toUtc().toIso8601String()} ===\n'
        '${message.toMime()}\n';
    await f.writeAsString(entry, mode: FileMode.append, flush: true);
    if (!Platform.isWindows) {
      try {
        Process.runSync('chmod', ['600', f.path]);
      } catch (_) {}
    }
  }
}

/// Hardened pure-Dart SMTP transport (H-28 & finding #8):
/// - `encryption`: `'tls'` (mandatory STARTTLS), `'ssl'` (SMTPS), or `'none'` (explicit plaintext)
/// - Refuses STARTTLS downgrade & AUTH over unencrypted socket unless `encryption == 'none'`
/// - Parses EHLO keywords strictly; checks STARTTLS response injection
/// - Normalizes bare CR and bare LF to CRLF BEFORE RFC 5321 dot-stuffing (H-28)
class SmtpTransport implements MailTransport {
  final String host;
  final int port;
  final String encryption; // 'tls' | 'ssl' | 'none'
  final String? username;
  final String? password;
  final Duration timeout;

  /// A file with the certificates to trust instead of the system's, for a mail server with its own authority.
  final String? caFile;

  SmtpTransport({
    required this.host,
    this.port = 587,
    this.encryption = 'tls',
    this.username,
    this.password,
    this.timeout = const Duration(seconds: 15),
    this.caFile,
  }) {
    if (encryption != 'tls' && encryption != 'ssl' && encryption != 'none') {
      throw ArgumentError('Unsupported SMTP encryption "$encryption" (#8)');
    }
  }

  /// Normalizes every CR, LF, or CRLF to CRLF BEFORE RFC 5321 dot-stuffing (H-28).
  static String dataSection(String rawMime) {
    final normalized = rawMime
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll('\n', '\r\n');
    final lines = normalized.split('\r\n');
    final stuffed = lines.map((l) => l.startsWith('.') ? '.$l' : l).join('\r\n');
    return stuffed.endsWith('\r\n') ? '$stuffed.\r\n' : '$stuffed\r\n.\r\n';
  }

  /// Strict keyword-by-keyword EHLO parser (a hostname like `starttls.mail.test` never matches — #8).
  static Set<String> parseEhloCapabilities(List<String> lines) {
    final caps = <String>{};
    for (var i = 1; i < lines.length; i++) {
      final l = lines[i].trim();
      if (l.length > 4 && (l[3] == '-' || l[3] == ' ')) {
        final rest = l.substring(4).trim();
        final kw = rest.split(RegExp(r'\s+')).first.toUpperCase();
        if (kw.isNotEmpty) caps.add(kw);
      }
    }
    return caps;
  }

  @override
  Future<void> send(MailMessage message) async {
    final trusted = caFile == null ? null : (SecurityContext()..setTrustedCertificates(caFile!));
    var wire = _SmtpWire(
      encryption == 'ssl'
          ? await SecureSocket.connect(host, port, timeout: timeout, context: trusted)
          : await Socket.connect(host, port, timeout: timeout),
      timeout,
    );
    try {
      await wire.expect(220);
      final caps = parseEhloCapabilities(await wire.command('EHLO localhost', 250));
      if (encryption == 'tls') {
        if (!caps.contains('STARTTLS')) {
          throw StateError('SMTP server does not advertise STARTTLS (downgrade blocked — #8)');
        }
        await wire.command('STARTTLS', 220);
        // The server's certificate must be valid for this host (H-28)
        wire = await wire.secure(host, trusted);
        await wire.command('EHLO localhost', 250);
      }
      await _sendEnvelopeAndBody(wire, message);
    } finally {
      wire.close();
    }
  }

  Future<void> _sendEnvelopeAndBody(_SmtpWire wire, MailMessage message) async {
    if (username != null && username!.isNotEmpty) {
      final auth = base64.encode(utf8.encode('\u0000$username\u0000${password ?? ''}'));
      await wire.command('AUTH PLAIN $auth', 235);
    }
    await wire.command('MAIL FROM:<${message.fromAddr?.email ?? 'noreply@localhost'}>', 250);
    for (final rcpt in message.allRecipients) {
      await wire.command('RCPT TO:<$rcpt>', 250);
    }
    await wire.command('DATA', 354);
    await wire.write(dataSection(message.toMime()));
    await wire.expect(250);
    try {
      await wire.command('QUIT', 221);
    } catch (_) {
      // the message is accepted
    }
  }
}

/// One connection to a mail server, read line by line.
class _SmtpWire {
  final Socket _socket;
  final Duration _timeout;
  late final StreamSubscription<List<int>> _input;
  final List<int> _bytes = [];
  Completer<void>? _more;
  Object? _ended;

  _SmtpWire(this._socket, this._timeout) {
    void end(Object why) {
      _ended ??= why;
      _wake();
    }

    _input = _socket.listen((data) {
      _bytes.addAll(data);
      if (_bytes.length > 64 * 1024) return end('the server sends too much');
      _wake();
    }, onError: (Object e) => end(e), onDone: () => end('the connection was closed'));
    unawaited(_socket.done.then((_) {}, onError: (Object e) => end(e)));
  }

  void _wake() {
    final waiting = _more;
    _more = null;
    waiting?.complete();
  }

  Future<String> _line() async {
    while (true) {
      final end = _bytes.indexOf(10);
      if (end >= 0) {
        final line = utf8.decode(_bytes.sublist(0, end), allowMalformed: true);
        _bytes.removeRange(0, end + 1);
        return line.trimRight();
      }
      if (_ended != null) throw StateError('SMTP: $_ended');
      await (_more ??= Completer<void>()).future.timeout(_timeout, onTimeout: () => throw StateError('SMTP: no answer in ${_timeout.inSeconds} seconds'));
    }
  }

  Future<List<String>> expect(int code) async {
    final lines = <String>[];
    do {
      lines.add(await _line());
    } while (lines.last.length > 3 && lines.last[3] == '-');
    if (!RegExp('^$code( |\$)').hasMatch(lines.last)) {
      throw StateError('SMTP expected $code, got: ${lines.join(' | ')}');
    }
    return lines;
  }

  Future<void> write(String text) async {
    _socket.add(utf8.encode(text));
    await _socket.flush();
  }

  Future<List<String>> command(String line, int code) async {
    await write('$line\r\n');
    return expect(code);
  }

  /// The same connection, encrypted. What was said before that could come from anyone, so nothing may be left of it.
  Future<_SmtpWire> secure(String host, SecurityContext? trusted) async {
    if (_bytes.isNotEmpty) throw StateError('SMTP: the server said more before the encryption began (#8)');
    _input.pause();
    return _SmtpWire(await SecureSocket.secure(_socket, host: host, context: trusted).timeout(_timeout), _timeout);
  }

  void close() => _socket.destroy();
}

/// HTTP API Mail transport for Resend, Postmark, and Mailgun (uses OutboundHttp — H-31).
class HttpApiMailTransport implements MailTransport {
  final String driver; // 'resend' | 'postmark' | 'mailgun'
  final String apiKey;
  final String? domain; // required for mailgun
  final String? endpointOverride;

  HttpApiMailTransport({
    required this.driver,
    required this.apiKey,
    this.domain,
    this.endpointOverride,
  });

  @override
  Future<void> send(MailMessage message) async {
    final d = driver.toLowerCase();
    if (d == 'resend') {
      final res = await OutboundHttp.send(
        method: 'POST',
        url: endpointOverride ?? 'https://api.resend.com/emails',
        headers: {
          'Authorization': 'Bearer $apiKey',
          'Content-Type': 'application/json',
        },
        body: utf8.encode(jsonEncode({
          'from': message.fromAddr?.format() ?? 'noreply@example.com',
          'to': message.toAddrs.map((a) => a.format()).toList(),
          if (message.ccAddrs.isNotEmpty) 'cc': message.ccAddrs.map((a) => a.format()).toList(),
          if (message.bccAddrs.isNotEmpty) 'bcc': message.bccAddrs.map((a) => a.format()).toList(),
          if (message.replyToAddr != null) 'reply_to': message.replyToAddr!.format(),
          if (message.customHeaders.isNotEmpty) 'headers': message.customHeaders,
          'subject': message.subjectLine,
          if (message.htmlBody != null) 'html': message.htmlBody,
          if (message.textBody != null) 'text': message.textBody,
          if (message.attachments.isNotEmpty)
            'attachments': [for (final a in message.attachments) {'filename': a.name, 'content': base64.encode(a.bytes), 'content_type': a.contentType}],
        })),
      );
      if (!res.isOk) throw StateError('Resend API failed (${res.status}): ${res.body}');
      return;
    }

    if (d == 'postmark') {
      final res = await OutboundHttp.send(
        method: 'POST',
        url: endpointOverride ?? 'https://api.postmarkapp.com/email',
        headers: {
          'X-Postmark-Server-Token': apiKey,
          'Content-Type': 'application/json',
        },
        body: utf8.encode(jsonEncode({
          'From': message.fromAddr?.format() ?? 'noreply@example.com',
          'To': message.toAddrs.map((a) => a.format()).join(', '),
          if (message.ccAddrs.isNotEmpty) 'Cc': message.ccAddrs.map((a) => a.format()).join(', '),
          if (message.bccAddrs.isNotEmpty) 'Bcc': message.bccAddrs.map((a) => a.format()).join(', '),
          if (message.replyToAddr != null) 'ReplyTo': message.replyToAddr!.format(),
          if (message.customHeaders.isNotEmpty)
            'Headers': [for (final h in message.customHeaders.entries) {'Name': h.key, 'Value': h.value}],
          'Subject': message.subjectLine,
          if (message.htmlBody != null) 'HtmlBody': message.htmlBody,
          if (message.textBody != null) 'TextBody': message.textBody,
          if (message.attachments.isNotEmpty)
            'Attachments': [for (final a in message.attachments) {'Name': a.name, 'Content': base64.encode(a.bytes), 'ContentType': a.contentType}],
        })),
      );
      if (!res.isOk) throw StateError('Postmark API failed (${res.status}): ${res.body}');
      return;
    }

    if (d == 'mailgun') {
      final dom = domain ?? 'example.com';
      final basic = base64.encode(utf8.encode('api:$apiKey'));
      final fields = {
        'from': message.fromAddr?.format() ?? 'noreply@$dom',
        'to': message.toAddrs.map((a) => a.format()).join(', '),
        if (message.ccAddrs.isNotEmpty) 'cc': message.ccAddrs.map((a) => a.format()).join(', '),
        if (message.bccAddrs.isNotEmpty) 'bcc': message.bccAddrs.map((a) => a.format()).join(', '),
        if (message.replyToAddr != null) 'h:Reply-To': message.replyToAddr!.format(),
        for (final h in message.customHeaders.entries) 'h:${h.key}': h.value,
        'subject': message.subjectLine,
        if (message.htmlBody != null) 'html': message.htmlBody!,
        if (message.textBody != null) 'text': message.textBody!,
      };
      final (type, body) = message.attachments.isEmpty
          ? ('application/x-www-form-urlencoded', utf8.encode(Uri(queryParameters: fields).query))
          : _form(fields, message.attachments);
      final res = await OutboundHttp.send(
        method: 'POST',
        url: endpointOverride ?? 'https://api.mailgun.net/v3/$dom/messages',
        headers: {
          'Authorization': 'Basic $basic',
          'Content-Type': type,
        },
        body: body,
      );
      if (!res.isOk) throw StateError('Mailgun API failed (${res.status}): ${res.body}');
      return;
    }

    throw ArgumentError('Unsupported HTTP mail driver "$driver"');
  }

  static (String, Uint8List) _form(Map<String, String> fields, List<MailAttachment> files) {
    final boundary = 'lyn_${randomHex(12)}';
    String quoted(String s) => s.replaceAll('"', '%22').replaceAll('\r', '%0D').replaceAll('\n', '%0A');
    final out = BytesBuilder();
    fields.forEach((name, value) {
      out.add(utf8.encode('--$boundary\r\nContent-Disposition: form-data; name="${quoted(name)}"\r\n\r\n$value\r\n'));
    });
    for (final f in files) {
      out
        ..add(utf8.encode('--$boundary\r\nContent-Disposition: form-data; name="attachment"; filename="${quoted(f.name)}"\r\nContent-Type: ${f.contentType}\r\n\r\n'))
        ..add(f.bytes)
        ..add(utf8.encode('\r\n'));
    }
    out.add(utf8.encode('--$boundary--\r\n'));
    return ('multipart/form-data; boundary=$boundary', out.takeBytes());
  }
}

class Mailer {
  static MailTransport _transport = ArrayMailTransport();
  static ArrayMailTransport? _faked;

  static void use(MailTransport transport) {
    _transport = transport;
    _faked = null;
  }

  static ArrayMailTransport fake() {
    _faked = ArrayMailTransport();
    _transport = _faked!;
    return _faked!;
  }

  static List<MailMessage> get sent => _faked?.messages ?? const [];

  /// Hands [message] to the transport. While developing, Lyn Studio keeps a copy (see its Sent Mail page).
  static Future<void> send(MailMessage message) async {
    final transport = _transport;
    final at = DateTime.now();
    message._written = null;
    void keep(String status, [Object? error]) {
      if (identical(transport, _faked)) return; // (a test asked for it)
      ActivityStore.keeping?.addMail(message, transport: _nameOf(transport), status: status, at: at, error: error);
    }

    try {
      await transport.send(message);
    } catch (e) {
      keep('failed', e);
      rethrow;
    }
    // A mail that only lies in a file or in memory reaches nobody
    keep(transport is LogMailTransport || transport is ArrayMailTransport ? 'logged' : 'sent');
  }

  static String _nameOf(MailTransport transport) => switch (transport) {
        SmtpTransport() => 'smtp',
        LogMailTransport() => 'log',
        ArrayMailTransport() => 'memory',
        HttpApiMailTransport(:final driver) => const {'resend', 'postmark', 'mailgun'}.contains(driver.toLowerCase()) ? driver.toLowerCase() : 'http',
        _ => '${transport.runtimeType}'.replaceFirst(RegExp('<.*'), ''),
      };

  static const String _job = '_lyn_mail_send';

  /// Sends [message] from the job queue, in whatever process works on it.
  static String queue(MailMessage message, {String queueName = 'mail'}) {
    registerJob();
    return LynQueue.dispatch(_job, message.toMap(), queue: queueName);
  }

  /// Every app knows the mail job, so a process that only works on the queue can run it.
  static void registerJob() => LynQueue.register(_job, (job) => send(MailMessage.fromMap(job.payload)));

  static void reset() {
    _transport = ArrayMailTransport();
    _faked = null;
  }
}
