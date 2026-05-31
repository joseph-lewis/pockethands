---
tags: [openhandapp, mcp, isolation, reconciler, opt-in, ac-10, gate-outcome, morning-report]
date: 2026-06-01
iter: iter-012
status: green-path (AC-GATE passed; flag flipped; one known FOLLOW-UP)
prd: .ralph/prd.md
---

# AC-10 — AC-GATE outcome morning report (which branch was taken + evidence)

> PRD: `.ralph/prd.md` (PocketHands global "Recommended MCPs" opt-in). AC-10 §7,
> gate result handling §2 / §5.2, ordering §6 step 6.
>
> **AC-10 verbatim:** *"If AC-GATE failed, the flag stays `false`, backend fixes are
> still committed/deployed, and the morning report clearly states which gate failed
> with docker/journal evidence. (This AC is satisfied EITHER by the full green path
> OR by a clean, well-documented gate-fail stop — never by a silent flip with a red
> gate.)"*

## Verdict: GREEN PATH (AC-GATE-1..5 all passed) — NOT a gate-fail stop

AC-10 is the **branch-disambiguation** acceptance: it forces the run to end in one of
two clearly-documented states and forbids the third (a silent flip on a red gate).
This run ended in the **full green path** — the AC-GATE was empirically green on prod
BEFORE the Flutter flag was flipped, in the mandatory `A → B → verify gate → C` order
(PRD §1.4 / §6). This report is the explicit record so the morning reader does not
have to reverse-engineer which branch was taken.

| AC-10 disambiguation | This run |
| --- | --- |
| Was AC-GATE run before the flip? | ✅ yes — §6 ordering honored (gate at step 6, flip at step 7) |
| Did AC-GATE pass or fail? | ✅ **PASS** (AC-GATE-1..5 all green — see evidence below) |
| Flutter flag `kRecommendedMcpsEnabled` | ✅ flipped to `true` (AC-6, iter-008) — legitimate because the gate was GREEN, NOT a silent flip on red |
| Backend fixes committed + deployed | ✅ image `e3d9abf-patches-v34` deployed, `openhands-app` healthy (AC-8, iter-010) |
| Forbidden outcome (silent flip + red gate) | ✅ did NOT occur |

Because the gate passed, AC-10's conditional clause ("**If** AC-GATE failed, the flag
stays `false`…") is vacuously satisfied — the flag was flipped precisely because the
gate did NOT fail. AC-10 is met via its explicitly-allowed "full green path" branch.

## AC-GATE evidence (docker + journal), per sub-gate

All five sub-gates were verified on the prod WSL host on image `e3d9abf-patches-v34`.
Full evidence lives in the cited test reports; the load-bearing lines are reproduced
here so this single report stands on its own for the morning read.

### AC-GATE-1 — reconciler sees the real users (journal)
`journalctl --user -u openhands-app | grep desired_state_summary` →
```
per_user_desired_state.py:416 - desired_state_summary \
  users_scanned=2 catalog_entries=6 entries=0 shared_containers=0 \
  skipped_unknown=0 skipped_missing_resources=0
```
`users_scanned=2` (real users `github:42229769`, `github:224364721`) — NOT `0`. **PASS.**
Evidence: `docs/test-reports/2026-06-01-ac4-reconciler-gate-1-2.md`,
`docs/test-reports/2026-06-01-ac8-deploy-verify.md`.

### AC-GATE-2 — every catalog entry loaded, none skipped (journal)
Same tick: `catalog_entries=6` (dbmcp, sentinel, obsidian, mempalace, playwright,
marionette) and **zero** `skipping catalog file … missing name or isolation block`
lines since restart. **PASS.** (The stale host catalog mirror that previously skipped
all six was synced to the authoritative `category: C` YAMLs — DEFECT B, §3.3.)
Evidence: `docs/test-reports/2026-06-01-ac4-reconciler-gate-1-2.md`.

### AC-GATE-3 — `user_safe_id` resolves to a regex-valid value
Per-user settings carry content-derived ids that satisfy
`^[A-Za-z0-9][A-Za-z0-9-]{0,31}$` (sanitized from the colon-form
`github:<id>` dir name via `_detect_user_safe_id`, NOT the raw dir name). Asserted by
the T-BE4 unit test on the real prod nested colon-form layout. **PASS.**
Evidence: `.pockethands-patches/v0/tests/mcp_catalog/test_two_user_same_mcp_isolation.py`.

### AC-GATE-4 — two-user opt-in → TWO separate containers (the rule-#3 crux)
Proven at the `build_desired_state` level by the T-BE4 unit test (iter-007): two users
opting into the SAME `category: C` MCP (playwright) yield TWO distinct
`PerUserContainerEntry` and ZERO `SharedContainerEntry`. Live prod docker round-trip
was not used for the create assertion because minting a second real user's JWT in the
loop is impractical (PRD §2 AC-GATE-4's sanctioned fallback to the T-BE4 test, which
was read and confirmed to exercise the two-container path). **PASS.**
Evidence: T-BE4 test + `docs/GLOBAL_MCP_OPTIN_ENABLED.md` §2.

### AC-GATE-5 — opt-out cleanup leaves no orphan
The same T-BE4 test asserts: both opt-out → zero entries / no orphan; a single opt-out
leaves only the other user's container. **PASS.**

## Backend fixes committed + deployed (AC-10 second clause)

Regardless of branch, AC-10 requires the backend fixes to be committed AND deployed.
Both hold:
- **Committed** — overlay edits across iters 1–5 (nested settings discovery, resolver
  precedence, `_load_catalog_dir` non-UTF8 hardening, T-BE4 isolation test) are on the
  `ralph/20260601-030354` branch (see `.ralph/journal.md` iters 001–007).
- **Deployed** — image `e3d9abf-patches-v34` is the running prod image;
  `systemctl --user is-active openhands-app` → `active`; public
  `https://oh.jeltechsolutions.com/` → HTTP 200; container Up on v34.
  Evidence: `docs/test-reports/2026-06-01-ac8-deploy-verify.md`.

## One known FOLLOW-UP — does NOT change the gate outcome

The opt-in **WRITE** path (`POST/DELETE /api/users/me/mcp_opt_ins/{name}`) returns
`HTTP 404 {"detail":"no settings file for this user"}` on prod's nested per-user
layout (`mcp_opt_ins/router.py` resolves the FLAT `_settings_dir()/f'{safe_id}.json'`
at 5 call sites; prod is nested `/.openhands/users/github:<id>/settings.json`). This is
the tracked `FOLLOW-UP (AC-8)` line and is **separate from AC-GATE**:

- It is NOT one of AC-GATE-1..5 — the isolation gate (reconciler sees users + full
  catalog + two-container isolation) is independently green.
- It does NOT make the flag-flip a "silent flip on a red gate" — the gate was green;
  the flip was legitimate. The FOLLOW-UP is an end-to-end opt-in **usability** gap
  (Install/Uninstall round-trip), not an isolation/leak regression.
- PRD §8.3 fenced the opt-in router out-of-scope ("the opt-in router's POST/DELETE
  routes already work") — an assumption now falsified for the nested layout. The fix
  therefore needs explicit scope-fence authorization and is handled by the Ralph loop
  as an oracle `blocking` question once it is the only remaining tracker task.

Evidence + precise root cause: `docs/test-reports/2026-06-01-ac8-deploy-verify.md`,
`docs/GLOBAL_MCP_OPTIN_ENABLED.md` ("Known FOLLOW-UP").

## Bottom line for the morning reader

- **AC-GATE:** GREEN (1..5 all passed) — full green path, not a gate-fail stop.
- **Flag:** `kRecommendedMcpsEnabled = true` — legitimately flipped after a green gate.
- **Backend:** committed + deployed (image v34), app healthy.
- **Forbidden outcome (silent flip on a red gate):** did NOT occur.
- **Outstanding:** one tracked FOLLOW-UP (opt-in WRITE 404, nested layout) — a separate
  usability fix awaiting scope-fence authorization; it does not affect the gate verdict.
