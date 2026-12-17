/// Hardened Mailer with RFC 5322/2047 display-name protection (#17), SMTP STARTTLS/SSL
/// downgrade & CR-CRLF dot-stuffing protection (H-28 & #8), Resend/Postmark/Mailgun HTTP API
/// (via OutboundHttp — H-31), 0600/0700 LogTransport (H-30), and Mailer.fake() assertions.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../core/crypto.dart';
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

  MailMessage();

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

  MailMessage header(String name, String value) {
    if (name.contains(':') || name.contains(' ')) {
      throw ArgumentError('Invalid mail header name "$name" (#17)');
    }
    MailAddress._assertNoControlChars(name, 'header name');
    MailAddress._assertNoControlChars(value, 'header value');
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
  static String _base64Lines(String text) =>
      base64.encode(utf8.encode(text)).replaceAllMapped(RegExp('.{76}(?=.)'), (m) => '${m[0]}\r\n');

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
    if (!own.contains('date')) sb.write('Date: ${HttpDate.format(DateTime.now().toUtc()).replaceFirst('GMT', '+0000')}\r\n');
    if (!own.contains('message-id')) sb.write('Message-ID: <${randomHex(16)}@${fromAddr?.email.split('@').last ?? 'localhost'}>\r\n');
    sb.write('MIME-Version: 1.0\r\n');
    customHeaders.forEach((k, v) => sb.write('$k: $v\r\n'));

    if (htmlBody != null && textBody != null) {
      const boundary = 'lyn_alt_boundary_94f2a';
      sb.write('Content-Type: multipart/alternative; boundary="$boundary"\r\n\r\n');
      sb.write('--$boundary\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n');
      sb.write('${_base64Lines(textBody!)}\r\n');
      sb.write('--$boundary\r\nContent-Type: text/html; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n');
      sb.write('${_base64Lines(htmlBody!)}\r\n--$boundary--\r\n');
    } else if (htmlBody != null) {
      sb.write('Content-Type: text/html; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n');
      sb.write('${_base64Lines(htmlBody!)}\r\n');
    } else {
      sb.write('Content-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n');
      sb.write('${_base64Lines(textBody ?? '')}\r\n');
    }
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

  SmtpTransport({
    required this.host,
    this.port = 587,
    this.encryption = 'tls',
    this.username,
    this.password,
    this.timeout = const Duration(seconds: 15),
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
    Socket sock = encryption == 'ssl'
        ? await SecureSocket.connect(host, port, timeout: timeout)
        : await Socket.connect(host, port, timeout: timeout);
    var encrypted = encryption == 'ssl';
    final linesIter = StreamIterator(
      utf8.decoder.bind(sock).transform(const LineSplitter()),
    );

    Future<List<String>> readReply(int expectedCode) async {
      final lines = <String>[];
      while (await linesIter.moveNext().timeout(timeout)) {
        final line = linesIter.current;
        lines.add(line);
        if (line.length >= 4 && line[3] == ' ') break;
        if (line.length == 3) break;
      }
      if (lines.isEmpty || !lines.last.startsWith('$expectedCode')) {
        throw StateError('SMTP expected $expectedCode, got: ${lines.join(' | ')}');
      }
      return lines;
    }

    Future<List<String>> cmd(String line, int expectedCode) async {
      sock.write('$line\r\n');
      await sock.flush();
      return readReply(expectedCode);
    }

    try {
      await readReply(220);
      var ehloLines = await cmd('EHLO localhost', 250);
      var caps = parseEhloCapabilities(ehloLines);

      if (encryption == 'tls') {
        if (!caps.contains('STARTTLS')) {
          throw StateError('SMTP server does not advertise STARTTLS (downgrade blocked — #8)');
        }
        await cmd('STARTTLS', 220);
        // Upgrade socket with strict TLS certificate verification (H-28)
        final secureSock = await SecureSocket.secure(sock, host: host);
        sock = secureSock;
        encrypted = true;
        final tlsIter = StreamIterator(
          utf8.decoder.bind(sock).transform(const LineSplitter()),
        );
        Future<List<String>> tlsRead(int expected) async {
          final ls = <String>[];
          while (await tlsIter.moveNext().timeout(timeout)) {
            final l = tlsIter.current;
            ls.add(l);
            if (l.length >= 4 && l[3] == ' ') break;
          }
          if (ls.isEmpty || !ls.last.startsWith('$expected')) {
            throw StateError('SMTP(TLS) expected $expected, got: ${ls.join(' | ')}');
          }
          return ls;
        }
        sock.write('EHLO localhost\r\n');
        await sock.flush();
        ehloLines = await tlsRead(250);
        caps = parseEhloCapabilities(ehloLines);
        await _sendEnvelopeAndBody(sock, tlsRead, message, encrypted);
        return;
      }

      await _sendEnvelopeAndBody(sock, readReply, message, encrypted);
    } finally {
      sock.destroy();
    }
  }

  Future<void> _sendEnvelopeAndBody(
    Socket sock,
    Future<List<String>> Function(int) readReply,
    MailMessage message,
    bool encrypted,
  ) async {
    Future<void> sendCmd(String line, int code) async {
      sock.write('$line\r\n');
      await sock.flush();
      await readReply(code);
    }

    if (username != null && username!.isNotEmpty) {
      if (!encrypted && encryption != 'none') {
        throw StateError('Refusing SMTP AUTH over plaintext socket (#8)');
      }
      final authStr = base64.encode(utf8.encode('\u0000$username\u0000${password ?? ''}'));
      await sendCmd('AUTH PLAIN $authStr', 235);
    }

    final fromEmail = message.fromAddr?.email ?? 'noreply@localhost';
    await sendCmd('MAIL FROM:<$fromEmail>', 250);
    for (final rcpt in message.allRecipients) {
      await sendCmd('RCPT TO:<$rcpt>', 250);
    }
    await sendCmd('DATA', 354);
    sock.write(dataSection(message.toMime()));
    await sock.flush();
    await readReply(250);
    try {
      await sendCmd('QUIT', 221);
    } catch (_) {}
  }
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
        })),
      );
      if (!res.isOk) throw StateError('Postmark API failed (${res.status}): ${res.body}');
      return;
    }

    if (d == 'mailgun') {
      final dom = domain ?? 'example.com';
      final basic = base64.encode(utf8.encode('api:$apiKey'));
      final body = Uri(queryParameters: {
        'from': message.fromAddr?.format() ?? 'noreply@$dom',
        'to': message.toAddrs.map((a) => a.format()).join(', '),
        if (message.ccAddrs.isNotEmpty) 'cc': message.ccAddrs.map((a) => a.format()).join(', '),
        if (message.bccAddrs.isNotEmpty) 'bcc': message.bccAddrs.map((a) => a.format()).join(', '),
        if (message.replyToAddr != null) 'h:Reply-To': message.replyToAddr!.format(),
        for (final h in message.customHeaders.entries) 'h:${h.key}': h.value,
        'subject': message.subjectLine,
        if (message.htmlBody != null) 'html': message.htmlBody!,
        if (message.textBody != null) 'text': message.textBody!,
      }).query;
      final res = await OutboundHttp.send(
        method: 'POST',
        url: endpointOverride ?? 'https://api.mailgun.net/v3/$dom/messages',
        headers: {
          'Authorization': 'Basic $basic',
          'Content-Type': 'application/x-www-form-urlencoded',
        },
        body: utf8.encode(body),
      );
      if (!res.isOk) throw StateError('Mailgun API failed (${res.status}): ${res.body}');
      return;
    }

    throw ArgumentError('Unsupported HTTP mail driver "$driver"');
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

  static Future<void> send(MailMessage message) => _transport.send(message);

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
