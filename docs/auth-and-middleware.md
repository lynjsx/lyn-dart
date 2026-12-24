# Auth, Permissions and Middleware

## Signing in

`Auth.login(user)` signs a user in for the session; `Auth.user()` gives that user back. The user is a map you choose. It stays as it was at the sign-in, so ask the
database for what may change meanwhile, such as a role. For passwords,
tell `Auth` how to find the user, in the bootstrap file:

```dart
// app/boot.dart
import 'package:lyn_dart/lyn_dart.dart';

void bootstrap(LynApp app) {
  Schema.create('users', (t) {
    t.id();
    t.string('email').unique();
    t.string('name');
    t.string('role').defaultValue('member');
    t.string('password_hash');
  });
  if (Db.table('users').count() == 0) {
    Db.table('users').insert({
      'email': 'ada@example.com',
      'name': 'Ada',
      'role': 'admin',
      'password_hash': Auth.hashPassword('correct horse'),
    });
  }

  Auth.configure(
    credentialsResolver: (input) => Db.table('users').where('email', '=', input['email']).first(),
  );
  Auth.defineGate('orders.refund', (user, args) => user['role'] == 'admin');
}
```

```dart
// ui/pages/login.lynd
@RateLimit(max: 5, perSeconds: 60)
@RateLimit(max: 5, perSeconds: 60, by: 'email')
void signIn(String email, String password) {
  if (!Auth.attempt({'email': email.trim().toLowerCase(), 'password': password})) {
    throw RpcError('Wrong email or password', 401);
  }
}

void signOut() => Auth.logout();

LynNode Login() {
  var email = state('');
  var password = state('');
  var error = state('');

  return (
    <form onSubmit={(e) {
      e.preventDefault();
      try {
        signIn(email, password);
        navigate('/account', reload: true);
      } catch (err) {
        error = err.message;
      }
    }}>
      <input type="email" value={email} onInput={(e) { email = e.target.value; }} />
      <input type="password" value={password} onInput={(e) { password = e.target.value; }} />
      <button>Sign in</button>
      <p class="error">{error}</p>
    </form>
  );
}

LynNode SignOut() {
  return (<button onClick={() { signOut(); navigate('/login', reload: true); }}>Sign out</button>);
}
```

```dart
// ui/pages/account.lynd
LynNode Account() {
  if (!Auth.check()) Page.redirect('/login');
  return (<main><h1>Hello, {Auth.user()['name']}</h1><SignOut /></main>);
}
```

`reload: true` makes the browser render the layout again, which may show the user.

`Auth.attempt` checks the password against the row's `password_hash` (or `password`) and signs in with the row without those two
keys. For an unknown email it does the same amount of work, so timing doesn't tell which emails exist. `Auth.login(user)` signs in
without a password, after OAuth for example.

| Call | |
| --- | --- |
| `Auth.user()` | The user, or `null`. It is the copy made at sign-in: a role changed in the database shows after the next one |
| `Auth.check()` | Whether someone is signed in |
| `Auth.can('orders.refund')` | Whether the user has an [ability](#abilities) |
| `Auth.logout()` | Ends the session on the server |

## Passwords

`Auth.hashPassword(text)` makes a salted PBKDF2-SHA256 hash with 600,000 rounds, and `Auth.verifyPassword(text, hash)` checks one.
Either takes most of a second, and the server does nothing else meanwhile, so limit the rate of sign-ins as above. When you raise the
rounds later, `Auth.attempt(…, onRehash: (user, hash) { … })` gives you a new hash to store at the next sign-in.

## Protecting functions, endpoints and pages

Guards are annotations:

| | Server function, endpoint, page, layout | Component in a page |
| --- | --- | --- |
| `@Auth()`, `@Auth('ability')` | Someone must be signed in, and have the ability | Left out for others |
| `@Permission('key')` | The user must have the [permission](#permissions) | Shows the `fallback` to others |
| `@RateLimit(max: 30, perSeconds: 60)` | Counts calls, see [below](#rate-limits) | A compile error |
| `@Middleware(MyMiddleware)` | Runs around the request, see [Middleware](#middleware) | A compile error |

```dart
// ui/api/orders.lynd
@Auth('orders.refund')
Dict refund(int orderId) => {'refunded': orderId};

@Permission('tasks.delete')
void deleteTask(int id) {
  Db.table('tasks').where('id', '=', id).delete();
}

@Route('/api/export')
@Auth()
@RateLimit(max: 10, perSeconds: 60)
List<Dict> export() => Db.table('tasks').get();

@Auth()
@Route('/settings')
LynNode Settings() {
  return (<h1>Settings</h1>);
}
```

| Guard refuses | Server function and endpoint | Page |
| --- | --- | --- |
| Nobody is signed in | 401 `Unauthenticated` | A redirect to `/login`. In an app without that page, or when it is behind a guard itself, 401 and the text `Unauthenticated` |
| The user may not | 403 `Forbidden`, or `Missing permission "tasks.delete"` | 403, the text `Forbidden`, or the `fallback` of `@Permission` |
| Too many calls | 429 `Too Many Requests. Retry after 42s.`, with `retryAfter` in the data and a `Retry-After` header | 429, the same text |

To send visitors to another page than `/login`, leave the guard out and redirect in the page as `Account` does.

- Guards check calls from outside. A page that calls `refund(1)` while it renders isn't checked.
- What stands inside a component that refuses isn't rendered, and nothing of it is in the page: `<Vault><Salaries /></Vault>` is safe.
- Every function that a handler calls can be called by anyone. A button that isn't shown protects nothing.
- The guards of a **layout** hold for every page inside it, and for the 404 page if it is the outermost one. Keep the sign-in page out of such a
  layout's folder.
- A function with `@Admin` and no guard of its own is for users of [the admin console](admin.md#who-may-call-them) only.

### Rate limits

`@RateLimit(max: 30, perSeconds: 60)` counts calls per function, endpoint or page and client address. On a server function `by: 'email'` counts
per value of that argument instead. Several may stand together, as on `signIn`. In code, `RateLimiter.enforce(key, max: …, perSeconds: …)` throws the same 429.

IPv6 visitors are counted by their network (`/64`). Counts are kept in memory, per process, for up to 10,000 keys. `RateLimiter.useDirectory('/srv/app/limits')` keeps them in files, which
survive a restart. Behind a proxy, name it in [`LYN_TRUSTED_PROXIES`](security.md#behind-a-proxy); otherwise all visitors share one
address.

## Abilities

`Auth.can(name)` asks, in this order:

1. The gate registered with `Auth.defineGate(name, (user, args) => bool)`.
2. The user's [permissions](#permissions).

Guests can do nothing. A name that neither knows is refused. `Auth.can('posts.edit', [post])` hands `[post]` to the gate as `args`.

## Permissions

Permissions are names such as `tasks.delete`. A user has those of their roles, of the roles of their groups, and the ones in the
`permissions` list of the user map:

```dart
Permissions.ensureTables();
final lead = Permissions.createRole('lead', 'Team lead', permissions: ['tasks.*', 'reports.view']);
final sales = Permissions.createUserGroup('sales', 'Sales');
Permissions.assignRoleToGroup(sales['id'], lead['id']);
Permissions.addUserToGroup(sales['id'], 7);
Permissions.assignRoleToUser(8, lead['id']);

print(Permissions.allowed('tasks.delete', user: {'id': 7}));            // true
print(Permissions.allowed('tasks.edit|reports.view', user: {'id': 8})); // true: one of them is enough
print(Permissions.inspectUser(7)['permissions']);                       // [reports.view, tasks.*]
```

- `*` grants everything, `tasks.*` and `tasks:*` everything below that word.
- The user's id is `user['id']`, else `sub`, else `email`.
- With a database the roles are in seven tables, `lyn_roles` and others, made by `Permissions.ensureTables()`. Without one they are in
  memory. Creating a role whose first argument (its slug) exists updates it.
- `Permissions.resolveUsing((user) => [...])` replaces all this by your own rule.

In `.lynd` files:

```dart
// ui/components/reports.lynd
@Permission('reports.view', label: 'See reports', group: 'Reports', fallback: '<p>Ask your manager for access.</p>')
LynNode ReportPanel() {
  return (<section>Sales: 1200</section>);
}

LynNode Bar() {
  return (
    <nav>
      <a href="/trash" permission="tasks.delete">Trash</a>
      {isAllowed('reports.view') ? <a href="/reports">Reports</a> : null}
      <ReportPanel />
    </nav>
  );
}
```

`permission="…"` takes the element or component away, `@Permission` shows `fallback` (HTML) instead, and `isAllowed(key)` answers in
markup, component bodies and server functions. In the browser it uses the list of the user's permissions, which a page
carries when its browser code asks for one. Other pages don't look for it in the database.

Keys used in `.lynd` files are known to the app as **Permission Objects**. [The admin console](admin.md#roles-and-permission-objects)
can list them and give them to roles.

## Sessions

```dart
Session.put('filter', 'open');
final filter = Session.get('filter', 'all');
Session.forget('filter');
Session.flash('notice', 'Saved');           // for the next request only
final notice = Session.getFlash('notice');
print([filter, notice]);
```

A session starts when something is kept in it, or a page is shown. With sessions in the database, an endpoint or a server function that asks for
neither the session nor the user doesn't read it. Values must be JSON. Signing in changes the session's id.

Where sessions are kept:

| | Sessions are in |
| --- | --- |
| In production, with a database | Its table `_lyn_sessions`, without a setting |
| `lynd serve` while developing | Files in `.lyn-cache/` |
| Without a database | The memory of the process. A restart signs everyone out |

Choose for yourself in the bootstrap file:

```dart
Session.use(DatabaseSessions());                          // shared by all processes with this database
Session.use(RedisSessions(RedisRespClient.url('redis://127.0.0.1:6379')));  // shared through Redis
Session.useDirectory('/srv/app/sessions');                // files, for one process
Session.use(null);                                        // memory
```

The store has a hash of the id and not the id itself. With the first two, requests that run at once keep each other's changes, and a session lasts
two hours from its last use. With files and memory it lasts two hours from the sign-in, or from the last time something was stored.
`Session.maxLifetimeSeconds` sets another time.

The cookie `lyn_session` is `HttpOnly` and `SameSite=Lax`, and `Secure` over HTTPS and in production. For a store of your own, implement
`SessionStore` (`load`, `create`, `change`, `delete`).

## Tokens

For apps and scripts that can't keep a cookie:

```dart
final token = Auth.issueToken({'id': 7, 'name': 'Ada'}, ttlSeconds: 3600);
final claims = Auth.verifyToken(token);      // the map, or null when expired, changed or revoked
Auth.revokeToken(token);
Auth.revokeUserTokens(7);                    // all of this user's tokens so far
print(claims?['name']);
```

A request with `Authorization: Bearer <token>` is signed in as that user: `Auth.user()` is the map you put in, and `@Auth` works. Tokens
are signed with `APP_KEY` (or `Auth.configure(secret: …)`). Anyone can read what is in them.

For a link in a mail, use another type, so it can't be used to sign in:
`Auth.issueToken({'sub': 7}, type: Auth.tokenReset, ttlSeconds: 900)` and `Auth.verifyToken(token, expectedType: Auth.tokenReset)`.

Revoked tokens are remembered in memory. `Auth.useRevocationStore(FileTokenRevocations('/srv/app/revoked'))` keeps them across restarts.

## OAuth

GitHub, Google, Discord and Microsoft are built in: `registerGitHub`, `registerGoogle`, `registerDiscord`, `registerMicrosoft`.
`registerProvider(OAuthProviderConfig(…))` takes any other OpenID Connect provider.

```dart
// app/oauth.dart
import 'package:lyn_dart/lyn_dart.dart';

void setUpOAuth() {
  OAuth.registerGitHub(
    clientId: Env.get('GITHUB_ID', '')!,
    clientSecret: Env.get('GITHUB_SECRET', '')!,
    redirectUri: 'https://shop.example.com/auth/github/callback',
  );
}
```

```dart
// ui/api/oauth.lynd
@Route('/auth/github')
LynResponse githubStart() {
  final start = OAuth.begin('github');
  return LynResponse.redirect(start.url, external: true).withCookie(start.stateCookie);
}

@Route('/auth/github/callback')
Future<LynResponse> githubCallback(LynRequest req) async {
  final person = await OAuth.handleCallback('github', req);
  if (person.email == null) throw RpcError('Verify your email address at GitHub first', 403);
  Db.table('users').upsert({'email': person.email, 'name': person.name ?? '', 'password_hash': ''}, ['email'], ['name']);
  Auth.login(Db.table('users').where('email', '=', person.email).first());
  return LynResponse.redirect('/').withCookie(OAuth.clearStateCookie());
}
```

`person` has `id`, `name`, `email`, `unverifiedEmail`, `avatar`, `accessToken` and `raw`. `email` is set only when the provider says it is
verified; Microsoft never does, so use `provider` with `id` there. PKCE and the `state` check are built in; the state is signed with
`APP_KEY` and valid for 10 minutes. A failed callback throws a `StateError`, such as `OAuth state expired`.

## Middleware

Middleware sees every request and response except those of Studio and hot reloading. Add it in the bootstrap file; the first one added is
the outermost:

```dart
// app/middleware.dart
import 'package:lyn_dart/lyn_dart.dart';

class RequireSignIn implements LynMiddleware {
  @override
  Future<LynResponse> handle(LynRequest request, NextHandler next) async {
    if (request.path.startsWith('/app') && !Auth.check()) {
      return LynResponse.redirect('/login');
    }
    return next(request);
  }
}

void setUpMiddleware(LynApp app) {
  app.use(FnMiddleware((request, next) async {
    final watch = Stopwatch()..start();
    try {
      final response = await next(request);
      print('${request.method} ${request.path} ${response.status} ${watch.elapsedMilliseconds}ms');
      return response;
    } on RpcError catch (error) {
      print('${request.method} ${request.path} ${error.status}');
      rethrow;
    }
  }));
  app.use(RequireSignIn());
}
```

Exceptions are [logged](building-and-deploying.md#errors) without a middleware.

For some functions, endpoints or pages only, name the class on them: `@Middleware(RequireSignIn)`, `@Middleware(Stamp('x'))`, or a list. It
must be a class that the file can see, from a `.lynd` file or an import. On a server function, a middleware that answers itself refuses the
call: the browser gets its status, or 403, and its text or `error`.

`response.withHeader(name, value)` gives a copy with a header. `Cors` and `SecurityHeaders` are middleware too; see
[Security](security.md).
