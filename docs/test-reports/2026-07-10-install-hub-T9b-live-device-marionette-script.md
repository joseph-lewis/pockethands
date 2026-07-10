---
tags: [project-doc, pockethands, install-hub, e2e, human-checklist, background-jobs]
date: 2026-07-10
status: deferred-human
---
# T9(b) — Android background-continuation live-device Marionette leg (HUMAN class) — Manual Verification Script

> **Why this is deferred to a human (per PRD convention).** T9's tracker line is an
> explicit **a/b split**: "code-path widget/unit tests (a) + live-device Marionette
> leg (b, HUMAN class if budget-bound)". The a-leg landed in iter-016
> (`pockethands/test/features/install_hub/install_background_continuation_test.dart`,
> 5 tests, all green — proves a job persisted in `background_jobs` re-attaches the
> Hub row to `installing` on foreground re-entry against a REAL in-memory drift DB).
> The b-leg needs the **Marionette MCP** driving a physical device, and this Homer
> run has `runner.mcp.enabled = false` (confirmed via `.homer/config.json` this
> iter) — there is no Marionette tool available to the loop. Per the guardrail
> precedent set for T10 (`2026-07-10-install-hub-T10-human-e2e-script.md`), the
> loop defers HUMAN-class / live-device tasks by writing this operator checklist and
> flipping the tracker box; the operator performs the live-device leg and records
> the outcome here.

## Preconditions (operator sets these up)

1. Physical device `RF8R11D6J9T` attached (`adb devices` shows it `device`).
2. A debug build of the Flutter app installed & running on the device, VM service
   URI captured (see `GOCODE_FULL_E2E_TEST_AND_FIX_PRD_2026-07-07.md` §"launch").
3. A repo with at least one installable APK target already known to the Install Hub
   (single or multi-flavour — either is fine for this leg; T10 covers the
   multi-flavour applicationId assert specifically).
4. Marionette MCP available in the driving session (Cursor/Claude, or a Homer run
   with `runner.mcp.enabled=true` and `marionette` in `servers`).

## Steps — background/kill continuation

1. On the Install Hub, tap **Install** on any APK row. Confirm the row shows the
   inline progress state (spinner / progress ring) and a `background_jobs` row is
   created (visible via existing debug tooling or by the global badge lighting up).
2. **Background the whole app** (press Home, or open another app e.g. YouTube) while
   the job is still running server-side. Wait a few seconds.
3. **Return to the app** (not a cold relaunch) → navigate back to the Install Hub.
   ✅ if the row **instantly re-attaches** to `installing` state (no re-fetch delay,
   no lost progress) — this proves the SSE/job re-attach survives backgrounding.
4. **Kill the app process entirely** (swipe away from recents) while the job is
   still running server-side, then **cold-relaunch** the app and navigate back to
   the Install Hub. ✅ if the row still shows `installing` (re-attach survives a
   full process kill, not just backgrounding) — this is the stronger C5 guarantee
   the PRD asks for ("Android client work continues via the existing background-jobs
   pattern").
5. When the job completes server-side (either while backgrounded or after
   re-attach), confirm the row flips to **Open** promptly and the global badge
   clears.
6. If the Android install prompt fires while the app was backgrounded mid-install,
   confirm a notification/affordance exists to complete it on return (PRD §3 C5,
   second sentence). ✅ if a notification appears, or record as a gap if not.

## Sign-off

- [ ] Backgrounding mid-install: row re-attaches to `installing` instantly on return.
- [ ] Process kill mid-install: row still re-attaches to `installing` on cold relaunch.
- [ ] Job completion while backgrounded/killed: row flips to `Open` on return, badge clears.
- [ ] Backgrounded mid-install-prompt: completion affordance/notification present (or gap noted).

Operator records the outcome + screenshots under `docs/test-reports/` and, once
green on-device, this closes out the T9(b) FOLLOW-UP for good.
