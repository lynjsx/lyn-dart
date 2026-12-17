# Security Architecture (`H-01`..`H-35`)

`lyn-dart` ships hardened by default, implementing the full Lyn common hardening baseline:

| Control | Implementation |
| --- | --- |
| **H-01 Studio & HMR** | Mounted before global middleware (never covered by CORS); refuses non-loopback, DNS-rebinding `Host` headers, foreign `Origin`, and `Sec-Fetch-Site: cross-site` on GET & POST. |
| **H-02 Production Mode** | `Env.isProduction()` checks `LYN_ENV` then `APP_ENV` (`production`/`prod`). Studio, HMR, debug errors, Admin dev-login, and unguarded Admin are disabled/refused. |
| **H-03 Secrets** | No default secret; `Env.checkSecret()` enforces >=32 bytes in production for Auth tokens, OAuth state, signed URLs, and `INTERNAL_SERVICE_KEY`. |
| **H-04 Fingerprinting** | `/_lyn/health` omits Dart version; `LynResponse.writeTo` strips `X-Powered-By`. |
| **H-05 Default Headers** | `SecurityHeaders` (including `Cross-Origin-Opener-Policy: same-origin`, `X-Frame-Options`, `X-Content-Type-Options`, HSTS on HTTPS) enabled by default on `LynApp`. |
| **H-06 Body/Depth Limits** | RPC: 1 MB body, JSON depth 64, 100-call batch cap. Endpoints: 50 MB body, 1000 multipart parts, HTTP 413. |
| **H-07 CSRF** | RPC requires `Content-Type: application/json`, `X-Lyn-Rpc: 1`, and same-origin/same-site (`Origin: null` refused). Non-JSON endpoints reject cross-site mutations. |
| **H-08/H-09 Headers & Redirects** | All headers reject CR/LF/NUL. `Page.redirect` & `LynResponse.redirect` block external, protocol-relative (`//evil`), and backslash (`/\evil`) open redirects unless `external: true`. Canonical 308 collapses repeated slashes and strips backslashes. |
| **H-10 Static Files** | Hides all dotfiles (`.env`, `.git`, `.htaccess`) except `.well-known`; verifies canonical realpath stays inside `public/`. |
| **H-11/H-12 Sessions & Proxies** | `HttpOnly`, `SameSite=Lax`, `Secure` in prod; rotates session ID + CSRF token on login; server-side invalidation on logout; right-to-left trusted-proxy CIDR XFF parsing. |
| **H-13/H-14 Guards & Limits** | Fail-closed auth/admin guards; bounded 10k-bucket in-memory `RateLimiter` and `0700` file-backed buckets. |
| **H-15..H-17 Auth & OAuth** | PBKDF2-HMAC-SHA256 (600,000 iterations) + dummy timing-safe verify + `needsRehash`; `typ`/`aud` claims & persistent `FileTokenRevocations` (`0700`); OAuth 2.0 PKCE S256 with `typ: lyn-oauth-state` and verified-only emails. |
| **H-18 Service Mesh** | HMAC-SHA256 or RFC 8032 Ed25519 signed service tokens with default-ON `jti` replay cache, fresh token per retry, never falling back to `APP_KEY`. |
| **H-19..H-23 Live, DB, Validator** | Deny-by-default `Live.channel`, max 32 channels; `Model.guarded = ['*']` with case/whitespace-normalized column checks and typed relations; strict SQL identifier quoting; numeric `Validator` bounds & unknown-rule exceptions. |
| **H-24..H-31 XSS, Mail, Storage, Outbound** | `Html.safeUrl()` (incl. `srcset`), `srcdoc`/`onclick` compile errors, `__pe.php.at/setKey` prototype-pollution guards, `LynJson.encodeEmbedded` escaping `<>&'`/U+2028/U+2029/lone surrogates, mandatory-STARTTLS SMTP with CR-to-CRLF dot-stuffing, upload filename sanitization + magic-byte MIME sniffing, `LocalDisk` symlink containment, `Outbound` `followRedirects: false`. |
