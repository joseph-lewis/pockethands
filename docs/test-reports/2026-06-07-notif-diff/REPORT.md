# Notification Differentiation — E2E + Live-Verify Report (T-N8)

**PRD:** `.ralph/prd.md` — *GoCode Notifications — Project/Chat Name + Autopilot Differentiation*
**Date:** 2026-06-08 (Ralph iter-009)
**Branch:** `ralph/20260607-225440`
**Scope of this doc:** T-N8 — the honest "what shipped vs what awaits a live app build /
npm publish" report. Per PRD §5.1 + §7, an **unattended** loop MUST NOT build/deploy the
APK or publish the npm package; the loop's deliverable here is *"commit the code + note in
the report that a build is required."* That is exactly what this report does, plus the
exact manual one-liners a human runs to close the on-device live-verify.

> **No overclaiming.** The PRD's §0 root cause for past failures was assuming
> *"code committed == live on phone."* This report keeps those two columns strictly
> separate. Everything in **§3 Shipped + auto-tested** is committed and proven by the
> automated suites named there. Everything in **§5 Awaits a human-run live step** is
> NOT yet proven on a physical device and is honestly deferred — it needs an app build +
> a real phone, which the unattended loop is forbidden to do.

---

## 1. Executive summary

| # | Acceptance criterion (PRD §6) | Status | Proven by |
|---|---|---|---|
| 1 | Every notification shows the **project name** (body, optionally title), all sources | **Shipped (client) + data-path proven by tests; on-device pixels PENDING app build** | client render tests + server-forward tests (§3) |
| 2 | A **loop completion** is visually distinct: reads **"Autopilot"** + distinct emoji/kind + carries project/PRD title | **Shipped + string-exact tested; on-device pixels PENDING app build** | `push_notification_autopilot_title_test.dart` (§3) |
| 3 | Friendly project name = REAL project (`OpenHandApp`), never `ralph-<timestamp>` | **Shipped (loop script T-N5 applied on disk) + npm fallback tested** | T-N5 edit + `on_stop.test.ts` (§3) |
| 4 | No double-notification for a single loop turn | **Confirmed: no double-fire exists today + defensive gate shipped** | `on_stop.test.ts` T-N7 cases + §4 trace |
| 5 | New logic has unit/widget tests; `flutter analyze` clean; npm tests pass; loop edits backed up + snapshotted | **Done** | this run + iters 1–7 (§3) |
| 6 | An honest REPORT.md states what is live vs awaits a build/publish | **This document** | — |

**Bottom line:** all THREE layers (Flutter client, `@trygocode/notify` npm package, Ralph
loop script) are coded, committed (client + npm) or applied-on-disk (loop script), and
covered by green automated tests. The **only** remaining work is the genuinely human/
key-safe live step: build the app onto a real phone and eyeball/snapshot the three
notification types against the live server. That step is documented in §5 with copy-paste
commands. It is honestly **NOT done** in this unattended run.

---

## 2. Exact copy each notification renders AFTER this PRD

These strings are produced by the committed client helpers
`decorateNotificationTitle` / `decorateNotificationBody` /`truncateNotificationName`
(`pockethands/lib/services/firebase_push_notification_service.dart:554/639/621`) and are
asserted character-for-character by the tests in §3.

| Trigger | source | autopilot | Title (phone) | Body (phone) |
|---|---|---|---|---|
| Normal Cursor chat turn ends | `cursor` | false | `✅ Cursor · openhandapp — Agent finished` | `openhandapp · Your coding run finished — tap to review.` |
| Normal Claude chat turn ends | `claude_code` | false | `✅ Claude · openhandapp — Agent finished` | `openhandapp · …` |
| **Ralph loop COMPLETED** | `ralph` | **true** | `✅ Autopilot — finished` | `OpenHandApp › <prd-title> · Loop completed — tap to review.` |
| **Ralph loop HALTED / question** | `ralph` | **true** | `⚠️ Autopilot — has a question` | `OpenHandApp › <prd-title> · …` |
| Homer loop completed | `homer` | true | `✅ Autopilot — finished` | `OpenHandApp › … · …` |
| IDE-launched server loop done | (any) | true | `✅ Autopilot (from <IDE>) — done` | project rides body |

**Deviation from PRD §3.5 (intentional, authorized):** PRD §3.5 wrote the loop title as
`✅ Ralph · Autopilot — Autopilot finished`. The explicit user preference recorded in
`.ralph/guardrails.md` #1 (2026-06-07) overrides that: loop pings must read **"Autopilot"**
and must **never expose the loop-tool brand** ("Ralph"/"Homer"). The decorator therefore
(a) drops the brand source label when `autopilot == true`, and (b) collapses a redundant
leading "Autopilot" token from the raw copy, yielding `✅ Autopilot — finished` /
`⚠️ Autopilot — has a question`. The project rides the **body** for loop pings (not the
title) to keep the banner short. This is asserted by
`push_notification_autopilot_title_test.dart`.

---

## 3. Shipped + auto-tested (the proven column)

| Task | Layer | Change | Commit | Automated coverage (named tests) | Verified this run |
|---|---|---|---|---|---|
| T-N0 | docs | located npm source @ `tools/gocode-notify/` (v0.2.0, all 24 files); §9 reconstruction moot | `8d5f6a70` | n/a (doc) | — |
| T-N1 | Flutter client | render `project`(+ optional `chat`) in body; fold project into per-turn title | `b23ef2d1` | `push_notification_project_render_test.dart` (19 cases: present/absent/truncate/all sources) | ✅ green |
| T-N2 | Flutter client | Autopilot loop title = `✅ Autopilot — …`, brand dropped, exact-string asserted per kind | `867fdbe6` | `push_notification_autopilot_title_test.dart` (9 cases) | ✅ green |
| T-N3 | npm pkg | `--autopilot` flag on `send` (already in `cli.ts:254`/`send.ts`) + unit test | `04c95e21` | `send-cmd.test.ts` (9, incl 2 autopilot) | ✅ (iter-004) |
| T-N4 | npm pkg | `on_stop.ts` empty `repo_label` → cwd-basename fallback (`projectLabel` helper) | `b9f05415` | `on_stop.test.ts` (24, incl 6 T-N4) | ✅ (iter-005) |
| T-N5 | loop script | friendly project (`origin_repo` basename = `OpenHandApp`) + PRD-title body context + `--autopilot` in `~/.cursor/skills/ralph/scripts/_loop_inner.sh::push_notify_local` | **applied on disk** (snapshot in `loop-script-edits/`) | `bash -n` valid; backup `.bak-tn5-20260608-024419` | snapshot present |
| T-N6 | server | VERIFY `notify_routes.py` forwards `project`+`autopilot` into FCM data + 6 tests | `f3423d31` | `tests/push/test_notify_send_no_regression.py` (31, incl 6 T-N6) | ✅ (iter-006) |
| T-N7 | npm pkg | dedup gate: `autopilotOwnsTurn()` env-marker suppression of per-turn ping | `2575ce18` | `on_stop.test.ts` (29, incl 5 T-N7) | ✅ (iter-007) |

**This run re-ran the client suites as live evidence (scoped — full suite forbidden by the
loop hazard rule):**

```
flutter test --timeout=30s \
  test/push_notification_project_render_test.dart \
  test/push_notification_autopilot_title_test.dart \
  test/push_notification_loop_decoder_test.dart \
  test/push_notification_ralph_decoder_test.dart \
  test/push_notification_service_test.dart
→ All tests passed!  (99 tests)

flutter analyze lib/services/firebase_push_notification_service.dart
→ No issues found! (ran in 1.0s)
```

The npm (`on_stop`/`send-cmd`/`send`) and server (`test_notify_send_no_regression.py`)
suites were each run green in their landing iters (4/5/6/7) — see `.ralph/journal.md`.
They are TS-/Python-only and untouched since, so they are not re-run here (touching zero
of their files this iter; the loop hazard rule forbids gratuitous full-suite runs).

---

## 4. Dedup (T-N7) — why no double-fire exists today

Traced in iter-007: a Ralph/Homer loop iteration runs `claude` in its **own tmux pane**,
NOT a Cursor turn, so the Cursor per-turn stop hook (`~/.cursor/hooks.json` →
`on-stop --source cursor`) **never fires** for a loop iteration. `~/.claude/settings.json`
has `hooks: []` (no Claude Stop hook). The loop's own `push_notify_local` Autopilot ping is
therefore the **sole** notification for a loop turn — matching PRD §10 #6 / acceptance #4.
A **defensive** gate was still added (`GOCODE_AUTOPILOT_OWNS_TURN` env marker read by
`on_stop.ts::autopilotOwnsTurn()` → `autopilot-suppressed` mode) so that IF a future config
ever ran the agent inside a hooked IDE, the per-turn ping self-suppresses. The loop-script
half that *exports* that marker is noted as a follow-up in `loop-script-edits/T-N5-NOTES.md`.

---

## 5. Awaits a human-run live step (the NOT-yet-proven column) — DEFERRED

The following CANNOT be done by the unattended loop and is honestly **not** done here:

1. **App build onto a real phone.** The client changes (T-N1/T-N2) only manifest as pixels
   after an APK/IPA build. PRD §5.1 + §7 explicitly forbid the loop from building/deploying
   the APK unattended ("code only" per the user). → **human-only.**
2. **On-device screenshots** of the three notification types ((a) Cursor chat finish shows
   project; (b) Ralph loop completion shows "Autopilot" + project + PRD title; (c) halt
   shows the ⚠️ Autopilot needs-you copy). → needs #1 first + a physical device.
3. **npm publish + global reinstall** of `@trygocode/notify` so the loop's `--autopilot`
   flag + friendly-name path run from the *published* CLI rather than the in-repo build.
   PRD §5.2 / §7 make publish a human decision. (The loop-script T-N5 edit is already live
   on the next iteration without a publish, since it calls the global CLI directly.)

**Why deferring (not faking) is correct:** the *data path* is fully proven by automated
tests — the server forwards `project`+`autopilot` (T-N6 tests) and the client renders the
exact strings from that data (T-N1/T-N2 tests). The ONLY unproven thing is the literal
rendering on the user's physical screen, which is a pure verification step gated on a
human-run build. This is exactly the §14 "testing/verification blocker" class.

### 5a. Manual E2E checklist for the human (closes T-N8)

Run these once the app build is on a phone registered to your GoCode user. Each `send`
goes through the LIVE server → FCM → your device; inspect the banner against §2.

```bash
# (a) Normal Cursor chat finish — expect:  ✅ Cursor · OpenHandApp — Agent finished
#                                    body:  OpenHandApp · Your coding run finished — tap to review.
gocode-notify send --source cursor --kind finished \
  --title "Agent finished" --body "Your coding run finished — tap to review." \
  --project "OpenHandApp"

# (b) Ralph loop COMPLETED — expect:  ✅ Autopilot — finished
#                              body:  OpenHandApp › <prd-title> · Loop completed — tap to review.
gocode-notify send --source ralph --kind loop_completed --autopilot \
  --title "Autopilot finished" \
  --body "OpenHandApp › Notification Differentiation · Loop completed — tap to review." \
  --project "OpenHandApp"

# (c) Ralph loop HALTED / question — expect:  ⚠️ Autopilot — has a question
#                                     body:  OpenHandApp › <prd-title> · …
gocode-notify send --source ralph --kind loop_halted --autopilot \
  --title "Autopilot has a question" \
  --body "OpenHandApp › Notification Differentiation · paused — needs you." \
  --project "OpenHandApp"
```

Then drop the three screenshots beside this report
(`docs/test-reports/2026-06-07-notif-diff/`) and the live-verify is closed. Note: the
real loop sends (b)/(c) automatically via `_loop_inner.sh::push_notify_local` (T-N5
applied) — the commands above just let you trigger them on demand.

---

## 6. Rollout state per layer (PRD §5)

| Layer | Ships via | State |
|---|---|---|
| Flutter client (T-N1/T-N2) | App build (APK/IPA) | **code committed**; awaits a human-run build to reach the phone |
| npm package (T-N3/T-N4/T-N7) | in-repo build → `npm i -g .` / publish | **code committed**; `npm i -g .` relink or publish is a human step (§5.2) |
| Loop script (T-N5) | edit-in-place under `~/.cursor/skills/ralph/scripts/` | **applied on disk**, backed up + snapshotted; live next iteration (no build). Homer-copy edit + `GOCODE_AUTOPILOT_OWNS_TURN` export deferred (don't edit mid-run) |
| Server (T-N6) | overlay → image rebuild | **verify-only — no change needed**; already forwards all 3 fields |

---

## 7. Honest gaps / follow-ups (not blocking PRD acceptance)

- `loop-script-edits/T-N5-NOTES.md`: the Homer copy of `_loop_inner.sh` and the
  `GOCODE_AUTOPILOT_OWNS_TURN=1` export are deferred (apply when no Homer loop runs).
- Guardrail #5 ("npm edits BLOCKED until v0.2.0 reconstruction") is **stale** — T-N0 proved
  the source is in-repo at `tools/gocode-notify/`; npm edits were unblocked and landed.
- The PRD §9 Homer "source reconstruction" task is **moot** (source was never lost).
