# Security

What Lyn Dart does by itself, and what you must do.

## Check these first

1. Put `@Auth` on every server function, endpoint and page that isn't for everyone. Functions that handlers call are open by default.
2. A page's parameters come from the URL, all of them. Never decide access by one.
3. Keep whole rows out of `state()`, `context()`, `live()` and the results of server functions: those reach the browser as they are. See [Components](components.md#static-and-interactive).
4. Set `APP_ENV=production` and an `APP_KEY` of at least 32 bytes wherever others can reach the app, test sites included.

## Output

- Text and attributes are escaped. `html={…}`, `LynNode.raw(…)` and `Page.head(…)` aren't: they are for HTML you trust.
- URL attributes with a scheme other than `http`, `https`, `mailto`, `tel`, `sms` or `blob` become `about:blank` (images may use
  `data:image/…`).
- `srcdoc={…}` and `onclick={…}` are compile errors.
- Everything the browser works with is in the page's source: state, what of props and variables its code reads, and the code and text of
  handlers and of markup that changes. Keep secrets out of all of these.

## Requests

| Check | Details |
| --- | --- |
| Server functions | Only `POST` with `Content-Type: application/json` and `X-Lyn-Rpc: 1`, from the same origin. At most 1 MB, 64 levels of JSON, 100 calls in a batch. Arguments are checked against their types |
| Endpoints | Form requests from other sites are refused. At most 50 MB and 1000 form parts |
| Redirects | `Page.redirect` and `LynResponse.redirect` stay on the site unless you pass `external: true` |
| Headers | Line breaks in names or values are refused. Characters outside ASCII are percent-encoded, since Dart's server sends no others |
| Error pages | Source code, paths and the stack are for a browser on the developer's own computer, never in production. Passwords in messages are hidden |
| Caches | Answers to a request with a cookie or a token, or that set a cookie, have `Cache-Control: private, no-cache`, unless your code says otherwise. Server functions: `no-store` |
| Static files | Only files really inside `public/`. Names that start with a dot are hidden, except `.well-known` |

The page has a token in `<meta name="csrf-token">`, and the browser sends it along, but the server doesn't check it: the checks above are
what stops forged requests. `Session.verifyCsrf(token)` is there for forms of your own.

## Response headers

Set on every response that doesn't have them already:

| Header | Value |
| --- | --- |
| `X-Frame-Options` | `SAMEORIGIN` |
| `X-Content-Type-Options` | `nosniff` |
| `Referrer-Policy` | `strict-origin-when-cross-origin` |
| `Cross-Origin-Opener-Policy` | `same-origin` |
| `Permissions-Policy` | `camera=(), microphone=(), geolocation=()` |
| `Content-Security-Policy` | `default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob: https:; font-src 'self' data:; connect-src 'self'` |
| `Strict-Transport-Security` | Over HTTPS: one year, with subdomains |

Change them in the bootstrap file. An empty value leaves a header out:

```dart
// app/boot.dart
import 'package:lyn_dart/lyn_dart.dart';

void bootstrap(LynApp app) {
  app.use(const SecurityHeaders(
    overrides: {
      'Content-Security-Policy': "default-src 'self'; script-src 'self' 'unsafe-inline' https://js.example.com",
      'Cross-Origin-Opener-Policy': '',
    },
    hsts: false,
  ));
}
```

Pages need `'unsafe-inline'` for scripts: a component's code is in the page, and there is no option for a nonce. An OAuth sign-in in a
popup needs `Cross-Origin-Opener-Policy` off. `app.withoutSecurityHeaders()` removes them all.

## Behind a proxy

The client's address is the one that connected. Behind a reverse proxy that is the proxy's, so name the proxies you trust:

```text
LYN_TRUSTED_PROXIES=127.0.0.1,10.0.0.0/8
```

Then `req.clientIp` and rate limits use `X-Forwarded-For` (from the right, skipping trusted addresses), and `X-Forwarded-Proto: https`
counts as HTTPS. In code: `LynRequest.trustProxies(['10.0.0.0/8'])`.

## Secrets

`APP_KEY` signs tokens, OAuth state and storage links. There is no default: without it those calls fail with `APP_KEY is not
configured.`, and in production a short one fails with `APP_KEY must be at least 32 bytes in production (got 5 bytes).` Make one with
`openssl rand -hex 32`. Changing it ends all tokens and links. Keep `.env` out of version control, and out of `public/`.

## Development tools

[Studio](studio.md) and `/_lyn/hmr` exist only outside production. They answer this computer only, refuse unknown host names (which stops
DNS rebinding) and requests from other sites, and are outside your middleware, so a CORS rule can't open them.

## Reporting a problem

See [SECURITY.md](../SECURITY.md).
