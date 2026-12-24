# Mail

```dart
// ui/api/welcome.lynd
LynNode WelcomeMail(String name) {
  return (
    <div style="font-family:sans-serif">
      <h1>Welcome, {name}</h1>
      <p>Your account is ready. <a href="https://shop.example.com/">Open the shop</a></p>
    </div>
  );
}

Future<void> sendWelcome(String email, String name) async {
  await Mailer.send(MailMessage()
    ..from('shop@example.com', 'Tea shop')
    ..to(email, name)
    ..subject('Welcome')
    ..html(WelcomeMail({'name': name}))
    ..text('Welcome, $name. Your account is ready.'));
}
```

A component makes the HTML body. In Dart code, call it with a map of its attributes. Keep it static, use inline styles, and full URLs.

| Method of `MailMessage` | |
| --- | --- |
| `from(email, [name])`, `replyTo(email, [name])` | |
| `to(email, [name])`, `cc(…)`, `bcc(…)` | Call again for more people |
| `subject(text)`, `html(textOrComponent)`, `text(text)` | With both bodies the reader's program chooses |
| `header(name, value)` | An extra header. `Bcc` adds people as `bcc(…)` does, and isn't shown to the others |

An address that isn't valid throws at once: `Malformed email address "bad"`. So does a line break in a subject, name or header.

## Attachments

```dart
// app/invoice.dart
import 'package:lyn_dart/lyn_dart.dart';

Future<void> sendInvoice(String email, List<int> pdf) async {
  await Mailer.send(MailMessage()
    ..from('shop@example.com')
    ..to(email)
    ..subject('Your invoice')
    ..text('Thank you. The invoice is attached.')
    ..attach('invoice.pdf', pdf)
    ..attachFile('/srv/shop/terms.pdf', name: 'Terms.pdf'));
}
```

The type comes from the name; `contentType: 'application/xml'` sets another. All transports and `Mailer.queue` take attachments. A queued
message is kept in the database with its files, so send large ones as a link.

## Where mail goes

Until you choose a transport, mail is kept in memory and goes nowhere, without a warning. Set one in the bootstrap file:

```dart
// app/boot.dart
import 'package:lyn_dart/lyn_dart.dart';

void bootstrap(LynApp app) {
  if (Env.isProduction()) {
    Mailer.use(SmtpTransport(
      host: Env.get('SMTP_HOST', '')!,
      username: Env.get('SMTP_USER'),
      password: Env.get('SMTP_PASSWORD'),
    ));
  } else {
    Mailer.use(LogMailTransport('${app.config.storageDir}/mail.log'));
  }
}
```

| Transport | |
| --- | --- |
| `LogMailTransport(file)` | Appends each message to a file that only you can read. Bodies are base64 |
| `SmtpTransport(host:, port: 587, encryption: 'tls', username:, password:, caFile:)` | `tls` is STARTTLS and refuses a server that doesn't offer it. `ssl` is for port 465; `none` sends everything in the clear, for a test server. Signs in with `AUTH PLAIN`. `caFile` is for a server with a certificate of your own authority |
| `HttpApiMailTransport(driver:, apiKey:, domain:)` | `resend`, `postmark` or `mailgun` (which needs `domain`) over HTTPS |
| `ArrayMailTransport()` | Memory, the default |

A failure throws a `StateError` with the server's answer, such as `SMTP expected 250, got: 550 No such user`.

## Sending later

`Mailer.queue(message)` puts the message in the [job queue](queue-and-schedule.md), so the visitor doesn't wait. It is sent by whatever runs the
queue, with the transport of that process: `LynQueue.start()` in the app, or `lynd queue:work --watch`.

## While developing

[Studio](studio.md#sent-mail) shows the last mails with their links and how they look, whatever the transport.

## In tests

```dart
final box = Mailer.fake();
await Mailer.send(MailMessage()..from('a@example.com')..to('b@example.com')..subject('Hi')..text('Hello'));
print(box.messages.first.subjectLine);          // Hi
print(Mailer.sent.first.allRecipients);         // [b@example.com]
```
