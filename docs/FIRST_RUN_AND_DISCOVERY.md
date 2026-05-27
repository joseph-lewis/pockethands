# First-Run Identity & Discovery — Implementation Note

> Post-implementation note for the **First-Run Identity & Discovery** PRD
> (`docs/POCKETHANDS_FIRST_RUN_AND_DISCOVERY.md`). Written 2026-05-28 after
> Ralph shipped T-FR-1..T-FR-4. Covers (a) the stale-JWT root cause, (b) the
> bootstrap validator's behaviour matrix, and (c) the new Home CTA's
> discoverability win.

## (a) The stale-JWT root cause

`flutter_secure_storage` account rows survive emulator wipes and app updates.
The auth controller used to read the active row blindly and resolve the user
to signed-in — it never asked the server *"is this JWT still good?"*. A row
left over from a previous OAuth round (expired / server-side revoked / minted
against a different OpenHands server) sent the user to a half-functional empty
Home instead of `/onboarding`.

That single root cause produced **both** visible symptoms from the
2026-05-27 emulator audit:

- the empty Home with no escape hatch (Screenshot 1), and
- the *"Server response was not a JSON object"* Linked Providers toast
  (Screenshot 2) — the dead JWT bounced off a reverse-proxy auth wall that
  returned `200 + HTML` instead of `401`, which the providers parser then
  choked on.

The durable fix is to validate the stored JWT against the server **at boot**,
before the router trusts the row.

## (b) Bootstrap validator behaviour matrix

`pockethands/lib/core/auth/jwt_bootstrap_validator.dart` exposes a single
static entry point that probes `GET /api/v1/web-client/config` with the
authenticated Dio (so the active JWT rides along) and a 5s timeout:

| Server response                                   | `JwtBootstrapResult` | Auth controller action |
|---------------------------------------------------|----------------------|------------------------|
| 2xx                                               | `valid`              | no-op (stay signed in) |
| **401 or 403 only**                               | `expired`            | clear active pointer → redirect to `/onboarding` |
| Timeout / 5xx / connection refused / TLS / DNS    | `networkUnknown`     | **keep the row**; show the existing offline banner |
| Malformed / un-normalisable base URL              | `networkUnknown`     | keep the row (cannot form a request) |

**Race-safety contract (AC-5):** only a *definitive* 401/403 signs the user
out. Every other failure is treated as transient so a brief Tailscale blip or
a server reboot never silently logs anyone out. All three non-401 branches
have test coverage.

**Wiring (T-FR-2):** `AuthController.build()` calls the validator after the
secure-storage read, gated behind the `kEnableBootstrapJwtValidation` const
(default `true`) for trivial rollback. On `expired` it calls
`store.clearActive()` and returns `null` rather than `markSignedOut()` —
Riverpod would otherwise overwrite the state with `build()`'s return value.

## (c) Home empty-state discoverability win

`_HomeEmptyState` in `pockethands/lib/features/home/home_screen.dart`
previously said *"Pick a project to start"* with zero tappable affordances —
new users had to guess that the small AppBar folder icon was the way out.

It now renders a primary `FilledButton.icon` (`Icons.folder_open`, label
**"Browse projects"**) that pushes `ProjectListScreen.routeName`, with the
subtitle shortened to a single sentence: *"Tap below to pick a Git repo and
start a conversation."* The AppBar folder icon stays for power users and the
non-empty state.

## Related Linked Providers fix (T-FR-4)

`linked_providers_screen.dart` now renders a dedicated error state for
`LinkedProvidersException.reasonUnauthorized`: `Icon(Icons.lock_outline)`,
title *"Your session has expired."*, the server message as subtitle, a
primary **"Sign in again"** button (`markSignedOut()` → `context.go(kSignInRoute)`),
and a de-emphasised secondary **Retry**. All other reasons keep the generic
error UI.

## Verification

- In-loop (Ralph): `flutter analyze` clean, scoped `flutter test` green,
  Sentinel pass. See the matching commit history (`ralph(iter-002..005)`).
- Manual emulator E2E is **[DEFERRED — Joseph runs E2E]** per the standing
  E2E policy. The runbook is
  `docs/test-reports/2026-05-28-first-run-discovery-joseph-e2e-script.md`.
