# POCKETHANDS — First-Run Identity & Discovery PRD

> **Status**: drafted 2026-05-27 by Claude/Cursor after live debug session.
> **Predecessor PRDs**: `POCKETHANDS_NAV_OVERHAUL.md` (Settings hub + back-button + orphaned-route audit — currently running on Ralph) and `POCKETHANDS_OAUTH_HARDENING.md` (refresh-token plumbing — already shipped). This PRD picks up the gaps that surfaced in the 2026-05-27 emulator audit and should run AFTER `POCKETHANDS_NAV_OVERHAUL` and `POCKETHANDS_MCP_PRIVACY_AND_ISOLATION` complete (it depends on a working `/active` nav entry from NAV_OVERHAUL).
>
> **Scope**: durable fixes for three first-run identity & discovery bugs that the live audit uncovered:
>
> 1. **Stale-JWT silent-success bug** — `flutter_secure_storage` rows survive across emulator wipes / app updates; the auth controller reads them blindly with no server-side validation. Users land on an empty home with no way back to onboarding.
> 2. **Empty-home dead end** — the Home empty state literally says "Pick a project to start" but has zero tappable affordances. New users have to guess that the small folder icon in the AppBar is the way out.
> 3. **Linked Providers error UX (partial fix already shipped)** — the "Server response was not a JSON object" toast was caused by item 1 above bouncing off the GitLab linking endpoint. The service-side fix is in commit TBD (re-classify HTML bodies as `reasonUnauthorized`); this PRD wires the screen-side "Sign in again" CTA to actually exist.
>
> **NOT in scope**: anything in NAV_OVERHAUL or MCP_PRIVACY_AND_ISOLATION (those run first); the GitLab-as-primary-login expansion (the user asked but reading the existing PRD §1.1 confirms GitLab is link-only by design — that decision stands).
>
> **Out-of-band one-time unblock applied during audit**: `adb shell pm clear com.jeltechsolutions.pockethands` on `emulator-5554` to clear the stale account row and reproduce the intended `/onboarding` flow. The bugs below are about making that the durable outcome for ANY user who lands in the same state.
>
> **Test plan budget**: this PRD aims for ≤9 small commits (≤150 lines each) so it fits one Ralph session without timeout.

---

## §0 — Background (what the live audit found)

The 2026-05-27 emulator audit ran with `emulator-5554` showing the symptoms in the user's two screenshots:

- **Screenshot 1** ("PocketHands" home, "No chats yet"): user was signed in (per `FlutterSecureStorage.xml` having 3 encrypted rows) but the JWT was almost certainly stale from a previous OAuth round. Auth gating in `app.dart:82-108` doesn't validate the JWT — it just reads the secure-storage row — so the router silently lands the user on `/` instead of `/onboarding`.
- **Screenshot 2** ("Linked Providers — Server response was not a JSON object"): the dead JWT got bounced by a reverse-proxy auth wall, which returned `200 + HTML` instead of `401`. `LinkedProvidersService._parseProvidersList` threw `reasonMalformedResponse` because the body was a `String`, not a `Map`.

Both symptoms have the same root cause: **we trust the secure-storage row without ever asking the server "is this JWT still good?"**. Fixing that root cause durably eliminates both visible symptoms.

The empty-home dead-end is independent — it's a UX bug, not an identity bug — but it lives in the same conceptual cluster ("first-run experience") and is small enough to ship in the same PRD.

---

## §1 — Acceptance criteria

- **AC-1**: A user with a STALE secure-storage account row (JWT expired / revoked / server-side missing) gets bounced back to `/onboarding` on the next app cold start, never seeing a half-functional empty Home. ("Stale" defined empirically in §3 below.)
- **AC-2**: The Home empty state has at least one primary CTA button labelled "Browse projects" (or equivalent) that pushes `ProjectListScreen.routeName`. Secondary subtitle text still explains the bigger picture but is no longer the only affordance.
- **AC-3**: The Linked Providers screen, when shown `reasonUnauthorized`, renders an explicit "Sign in again" action button (re-runs the onboarding wizard step 2, or pushes `kSignInRoute`). The current behaviour is text-only with a Retry button that just re-throws the same error.
- **AC-4**: Existing `flutter analyze` clean, no new Sentinel-critical findings, all existing tests pass + ≥3 new tests covering the stale-JWT redirect path.
- **AC-5**: The bootstrap JWT validation is RACE-SAFE: under network outage we MUST NOT silently log the user out. The `/api/v1/web-client/config` probe is the canonical check; only a definitive 401 (NOT a timeout, NOT a 5xx, NOT a network error) triggers `markSignedOut()`. Test coverage required for all three non-401 branches.

---

## §2 — Tasks (numbered for queue / journal)

### T-FR-1 — Bootstrap JWT validation (≤120 lines, 1 commit)

- New service `pockethands/lib/core/auth/jwt_bootstrap_validator.dart`:
  - Single static entry-point `Future<JwtBootstrapResult> validate({required AuthenticatedDio dio, required String baseUrl}) async {…}`.
  - Calls `GET /api/v1/web-client/config` with a tight (5s) timeout.
  - Returns one of: `JwtBootstrapResult.valid`, `JwtBootstrapResult.expired` (401/403 only), `JwtBootstrapResult.networkUnknown` (any other failure — DO NOT log the user out on a network blip).
- New unit-test file `test/core/auth/jwt_bootstrap_validator_test.dart` covering all 4 branches (valid, 401, 503, network timeout).
- DO NOT wire it into `app.dart` yet — that's T-FR-2. This task is the pure service + tests, isolated to ship without UI fallout.

### T-FR-2 — Wire bootstrap validator into the auth controller (≤90 lines, 1 commit)

- `pockethands/lib/core/auth/auth_controller.dart` — extend `build()` to call `JwtBootstrapValidator.validate(…)` after reading the secure-storage row.
- ONLY on a definitive `JwtBootstrapResult.expired` outcome: call `markSignedOut()` (which clears the row and triggers the router redirect).
- On `JwtBootstrapResult.networkUnknown`: keep the row, render the existing offline banner from `server_status_provider.dart`. User can still navigate to settings, etc.
- On `JwtBootstrapResult.valid`: no-op (current behaviour).
- Add `test/core/auth/auth_controller_bootstrap_test.dart` — 3 tests covering each result branch.

### T-FR-3 — Add "Browse projects" CTA to Home empty state (≤60 lines, 1 commit)

- `pockethands/lib/features/home/home_screen.dart` — `_HomeEmptyState` (lines 340-377) gets a `FilledButton.icon` with `Icons.folder_open` and label "Browse projects" wired to `context.pushNamed(ProjectListScreen.routeName)`.
- Subtitle text shortened to a single sentence: "Tap below to pick a Git repo and start a conversation."
- The existing folder icon in the AppBar stays (power users + non-empty state still need it).
- New widget test in `test/features/home/home_screen_test.dart` — verifies the CTA exists, is tappable, and routes correctly.

### T-FR-4 — Linked Providers "Sign in again" CTA (≤80 lines, 1 commit)

- `pockethands/lib/features/settings/linked_providers/linked_providers_screen.dart`:
  - When `err is LinkedProvidersException && err.reason == LinkedProvidersException.reasonUnauthorized`, render a dedicated error state with:
    - `Icon(Icons.lock_outline)` (NOT the generic `error_outline`).
    - Title: "Your session has expired."
    - Subtitle: `err.message ?? 'Sign in again to load your linked providers.'`.
    - Primary action button: "Sign in again" → calls `ref.read(authControllerProvider.notifier).markSignedOut()` then `context.go(kSignInRoute)`.
    - Secondary "Retry" button: kept for parity but de-emphasised.
- All other reasons keep the existing generic error UI.
- New widget test verifying the unauthorized branch renders the right CTA + tapping it triggers the sign-out.

### T-FR-5 — Documentation + smoke-test SCRIPT (≤50 lines, 1 commit) — per Joseph's standing E2E policy

- `docs/FIRST_RUN_AND_DISCOVERY.md` — short post-implementation note explaining (a) the stale-JWT root cause we found, (b) the validator's behaviour matrix, (c) the new home CTA's discoverability win.
- `docs/test-reports/<date>-first-run-discovery-joseph-e2e-script.md` — checklist for Joseph to run on his emulator after Ralph ships: (1) manually clear app data → confirm `/onboarding`; (2) sign in → confirm empty Home now has CTA; (3) tap → land on Projects; (4) simulate stale JWT by editing the secure-storage row to a 90-day-old fake → confirm boot-time validator catches it → confirm we land back on `/onboarding`. Mark `[DEFERRED — Joseph runs E2E]` in the tracker. Ralph does NOT execute the script.
- Ralph DOES run: `flutter analyze` clean + `flutter test` green + `flutter build apk` succeeds. That's the in-loop smoke.
- Sentinel review pass.

---

## §3 — Definitions / glossary

- **"Stale JWT"**: a secure-storage account row whose JWT either (a) is past its `exp` claim, (b) is rejected by `/api/v1/web-client/config` with 401, or (c) was minted against a different OpenHands server than the current `serverConfigProvider.baseUrl`. The bootstrap validator is the canonical source of truth — it does NOT introspect the `exp` claim locally (server-side might have revoked the JWT before its claimed expiry, e.g. via `T-OH-F3` logout).
- **"Network unknown"**: any non-401/non-403 failure of `/api/v1/web-client/config` — timeouts, 5xx, connection refused, TLS, DNS, etc. We MUST NOT log the user out on these (offline Tailscale, server reboot, brief Caddy hiccup → all transient). The existing offline banner handles this UX.
- **"Definitive 401"**: an HTTP 401 with a JSON body the server returns specifically for `auth_required` → JWT-validation failure. We CAN also accept a 403 to be safe (the server's `permissions_required` decorator returns 403 when the JWT itself parses but the user has been removed from `OPENHANDS_ALLOWED_GITHUB_LOGINS`). Both → `markSignedOut`.

---

## §4 — Open questions for the user (defer; ralph should NOT block on these)

1. Should "Sign in again" preserve the previously-typed server URL, or always re-prompt from step 1 of the wizard? **Default answer for Ralph**: preserve the URL (call `markSignedOut()` only; `serverConfigProvider` state survives).
2. Should we proactively decode the `exp` claim before even hitting the server (fast-path "obvious expiry" cases without a network round-trip)? **Default answer for Ralph**: no — keep it simple. Always ask the server. Adds <300ms on a healthy network and avoids a "JWT clock-skew on the device" failure mode.

If Ralph hits any other ambiguity not covered by §1–§3, ask the user (via the oracle on Mac) — do NOT silently choose.

---

## §5 — Non-goals (explicit)

- Multi-account support (multiple GitHub identities on the same device): the `AccountStore` schema already supports it, but the UI doesn't. Out of scope.
- GitLab as a primary login: the existing `gitlab_link_service.dart` header (lines 1-10) deliberately makes GitLab link-only. Out of scope.
- Project list "recents" / per-row chat counts: deferred to a future M5 task — `project_list_screen.dart:14-16` already flags it. Out of scope here.
- "All chats" global history surface: out of scope. `ActiveRunsScreen` (running-only) already exists and `NAV_OVERHAUL` is wiring its nav entry.

---

## §6 — Risks / rollback

- **Risk**: bootstrap validator becomes a startup bottleneck. **Mitigation**: 5s timeout + run AFTER the secure-storage read, in parallel with the rest of `AuthController.build()` if Dart's async semantics permit. If the validator hasn't returned within 3s, the router shows a brief "Checking your session…" splash (small extension to onboarding wizard's step-0 layout).
- **Risk**: false-positive sign-outs on network blips. **Mitigation**: AC-5 is explicit — only definitive 401/403 logs out. AC-5 test coverage required.
- **Rollback**: each of T-FR-1..4 is independent; revert any one without touching the others. T-FR-1 ships behind no feature flag because it's pure service code with no caller; T-FR-2 is gated on `pockethands/lib/core/auth/auth_controller.dart`'s call site — gate behind `kEnableBootstrapJwtValidation` const (default `true`) for trivial rollback.

---

End of PRD.
