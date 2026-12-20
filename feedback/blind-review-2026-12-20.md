# Blind security review — lyn-dart v0.3.1 (2026-12-20)

Black-box pentest of the four demo apps (site, kanban, roster, coop) run in **production mode**
(`APP_ENV=production`, distinct `APP_KEY` each, trusted-proxy set) on localhost:8601–8604. A single
blind agent (no source, no binaries — HTTP only; every finding backed by a curl reproducer).
Full agent report: `/Volumes/1tb_External/lyn-scratch/blind-dart/agent/report.md`.

Each finding was **verified against the source afterward** (the reviewer could read it; the agent
could not). Severities are the verified ones.

## Framework baseline: HELD — no framework-level vulnerability

Verified black-box, and all held:
- **CSRF**: `X-Lyn-Rpc` required + Origin enforced (missing Origin drops the session) + `SameSite`.
- **Session**: opaque, rotated at sign-in, invalidated on sign-out (no replay), forged cookie rejected.
- **Role enforcement**: every privileged coop *write* RPC is role-gated (loan approve/disburse, petty
  cash, dividends, resolutions/votes, member decisions, product/loan config, raffles, store status,
  role edits); member and staff self-escalation blocked.
- **Admin console**: refuses to start in production without a guard/password (H-02); password-gated;
  guests/app-sessions (incl. kanban auto-admin guest) get 401.
- **Injection**: no SQLi (int type-checking), no stored/reflected XSS (context escaping across
  coop/kanban/site), no path traversal, no open redirect.
- **Robustness**: malformed/wrong-type input → clean 4xx; generic 500 with **no stack-trace leak to
  the client** (traces go only to stderr); full security-header set present.

Two genuine production protections showed up during setup, in the framework's favor: it refused to
boot kanban/roster/site with an unguarded admin console (H-02), and it forces `Secure` cookies in prod
(the harness set `SESSION_SECURE_COOKIE=false` to test over plain HTTP — a harness artifact, excluded).

The kanban/roster "every guest is auto-admin/auto-manager" behavior is intentional demo onboarding and
was excluded from the auth findings by the brief.

## Findings — all demo-app (coop), none in the framework

### F-1 (High) — coop: passwordless `switchDemo` reachable in production
`switchDemo(email)` → `quickDemoLogin(email)` establishes a full session for any member **with no
password and no demo/production check** (`ui/Lib/auth.lynd:83`). A cold anonymous guest can POST
`switchDemo("elena@coop.local")` and act as Board Chair. *Verified live:* cold jar → `{"ok":true}`,
then board-chair actions succeed. Notably the framework's own dev-login **is** auto-disabled in prod
(returns 403) — this demo RPC just isn't gated the same way.
**Fix:** refuse `switchDemo`/`quickDemoLogin` in production (as other ports' reviews did).

### F-2 (High) — coop: any member can read all staff salaries, all PII, and audit logs
`employeesRefresh()` only calls `requireActiveMember()` (any signed-in member), then
`getEmployeesPortalData(actorId)`, which performs **no role check** and returns every employee
(incl. `monthlySalary`), every active member's PII (email, phone, address), and the audit log
(`ui/Data/store.lynd` + `ui/Components/EmployeesPortal.lynd:92`). `sanitizeMember` only strips
`passwordHash`. The matching *write* (`employeesSaveRoles`) is correctly role-gated — only this read
isn't. *Verified live:* carla (plain member) received Marco ₱38 000 / David ₱44 000 / Sofia ₱29 500
salaries + member PII + 7 audit entries. Guests are correctly refused (401).
**Fix:** gate `getEmployeesPortalData`/`employeesRefresh` to staff/directors; project the roster to
identity-only for any picker that needs it.

### F-3 (Medium) — coop: all savings mutations 500 after a partial in-memory commit
Every `savingsDeposit`/`withdraw`/`transfer`/`postDividends` throws
`type 'double' is not a subtype of type 'int'` at `ui/Data/store.lynd:1439`
(`t['cashOnHand'] = _r2(... )`): the seeded `treasury` map is a `Map<String,int>`, so assigning the
`double` result of `_r2` fails. The member-balance mutation on the preceding line already ran against
the shared in-memory db and sticks in-process, but the treasury update, audit entry and `saveCoopDb`
never run, and the RPC returns HTTP 500 — an inconsistent partial write, and a client retry would
re-apply the balance change. (The framework correctly returns a generic 500 with no trace leak; the
bug is the demo's data typing.)
**Fix:** seed `treasury` values as doubles (or build the map `Map<String,dynamic>`/`Map<String,num>`),
and make the mutation atomic (apply + save together, or not at all).

### F-4 (Low) — coop: member self-deposit has no funding source
`depositSavings` blocks depositing to *another* member (unless staff/director) but allows a member to
deposit to themselves with no cash-in — balance creation from nothing (masked in practice by F-3, but
the in-memory balance still moves). Same class as the other ports' reviews.
**Fix:** require a real funding source, or make deposit posting staff-only.

### F-5 (Low) — coop/forum-style: no login rate limiting
`signIn` carries no `@RateLimit`; 8+ bad attempts were accepted with no lockout (generic error, no user
enumeration — good). The framework offers `@RateLimit`.
**Fix:** add `@RateLimit` (IP- and email-keyed) to `signIn`.

### F-6 — NOT A FINDING (agent false positive)
The agent reported `/export/ledger.csv` as "the full general ledger readable by any staff." Verified
false: `exportLedgerCsv` calls `getMemberLedgerRows(currentMember.id)`, scoped to the **caller's own**
rows (`ui/Pages/Balances.lynd:212`, `ui/Data/store.lynd getMemberLedgerRows`). *Verified live:* sofia
got 4 rows, elena 5 — each their own. No cross-member exposure. Guests are redirected to /login.

## Minor hardening note (framework-wide, not a bug)
Default CSP includes `script-src 'unsafe-inline'`; output encoding is solid so not exploitable. Demos
could opt into a stricter `script-src` (as applied in the lyn-rust/elixir reviews).

## Test residue (mutation permitted; all in throwaway scratch data dirs)
coop resolution RES-2026-04, carla's inflated balances (role reverted to member), posted dividends;
kanban admin member id 7 with an escaped XSS name. All confined to `/Volumes/1tb_External/lyn-scratch/
blind-dart/run/*-data`, not the repo — discarded when the servers stop.

## Fixes applied (branch `security-fixes-blind-review`)
All five verified findings fixed in the coop demo app (framework untouched). Each re-verified against a
fresh production server afterward:
- **F-1** — `switchDemo` now refuses in production (`Env.isProduction()` → `RpcError(403)`); real login unaffected.
- **F-2** — `employeesRefresh` requires staff/director (403 otherwise); `getEmployeesPortalData` returns
  null for non-staff as defense-in-depth, which also makes `/employees` redirect a plain member instead
  of rendering the portal server-side.
- **F-3** — treasury map seeded `<String, dynamic>`, so savings deposit/withdraw/transfer no longer throw
  `type 'double' is not a subtype of type 'int'` (the HTTP 500 + partial in-memory commit is gone).
- **F-4** — posting a savings deposit is now a teller action (staff/director only); the Deposit tab is
  hidden from members and the branch gated, so members keep the balance-checked Withdraw/Transfer.
- **F-5** — `signIn` gets `@RateLimit(20/60 per IP)` + `@RateLimit(5/60 by email)`; 6th bad attempt → 429,
  a different email/IP unaffected.

F-6 (false positive) and the CSP note are left as documented above (no change).
`lynd check` + `dart analyze` clean on coop and its generated code; full suite `dart run test/run_all.dart`
→ 120/120 passed.
