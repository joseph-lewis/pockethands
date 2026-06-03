# GoCode — Unified Chat + Autopilot (Ralph rename) — Implementation Summary

> Companion to `docs/GOCODE_UNIFIED_CHAT_AND_AUTOPILOT_PRD_2026-06-02.md`.
> What shipped, the files touched, the routing thresholds, the rename map, the
> git-bar/merge endpoints, and the WSL-rebuild reminder for the two new
> server surfaces. Written at the close of the Autopilot build loop (iter-012).

## What changed (TL;DR)

The old Agent⇄Ralph **mode toggle** is gone. Sending a message now **auto-routes**
between a normal agent turn and starting an autonomous loop, using a cheap local
heuristic plus an optional server-side LLM classifier. The loop engine, its API
(`/api/v1/ralph/*`), runner kinds, prefs keys, Dart identifiers, and enum cases
are all **unchanged** — only user-facing display strings were renamed "Ralph" →
"Autopilot". A collapsible **git bar** + **Review & Merge** sheet were added to
the chat page so finished Autopilot work can be pulled/pushed/merged or turned
into a PR in one tap (optionally auto-published on loop finish).

## The auto-routing design (§3)

Two-stage classification decides, on send, between three outcomes:

| Outcome | When | Effect |
|---|---|---|
| `agent` | Default — small/short/question/single-file/most tasks. | Normal agent turn. |
| `autopilotAuto` | Very-high-confidence big job. | Auto-fire the loop + a non-blocking "Building this on Autopilot — Undo" snackbar (~8s, force-stops on Undo). |
| `autopilotSuggest` | Borderline / medium-confidence big job. | Inline suggestion chip: "Run on Autopilot" / "Just chat" (soft-bias to agent after "Just chat"). |

- **Stage 1 — local heuristic** (`classifyHeuristically`, pure Dart, no network):
  short-circuits obvious agent cases (short msgs, questions, single-file edits)
  and flags strong big-job keywords (overnight, e2e, marionette, playwright,
  "build the whole…", multi-item checklists, …).
- **Stage 2 — LLM classifier** (`POST /api/v1/ralph/classify`): a single
  tightly-bounded LLM turn using the caller's profile; degrades safely to the
  Stage-1 provisional on timeout/error/no-upstream. Never blocks the user.

### Routing thresholds (the "hybrid" mapping)

Constants live in **one place** — `pockethands/lib/features/conversations/autopilot_routing.dart`
(`AutopilotRoutingThresholds`):

| Constant | Value | Meaning |
|---|---|---|
| `autoFire` | **0.90** | `route == autopilot` AND `c >= 0.90` → `autopilotAuto` (auto-fire + Undo). |
| `suggestFloor` | **0.60** | `0.60 <= c < 0.90` → `autopilotSuggest` (chip). |
| (below floor) | `c < 0.60` | → `agent` (too weak to even suggest). |

`route == agent` always resolves to `agent`, no chip. Boundary cases
(0.59 / 0.60 / 0.89 / 0.90) are pinned by `autopilot_routing_test.dart`.

## The "Ralph" → "Autopilot" rename (§5 — display strings ONLY)

Rule: change only what a user can read. Every identifier (`ralph`/`Ralph` in
class/var/file names, `/api/v1/ralph/*`, runner kinds, prefs keys, enum cases
like `ComposerMode.ralph`) is **untouched**. Key display-string changes:

| Surface | Old | New |
|---|---|---|
| Slash command (canonical) | `/ralph <text>` | `/autopilot <text>` (+ `/auto`); all `ralph*` tokens kept as **hidden back-compat aliases**. |
| Chat status pill | `Ralph NN%` | `Autopilot NN%` |
| Queue screen | `Ralph queue` | `Autopilot queue` |
| LLM-profile setting | `Default Ralph Wiggums Loop Model` / `Ralph worker model` | `Default Autopilot Model` |
| Bottom nav destination | `Ralph` | `Autopilot` (route/identifier stays `ralph`) |
| Chat empty-state, snackbars, status tile/strip, PRD sheet, home tiles, the 5 loop screens' titles | "Ralph …" | "Autopilot …" |

## The git bar + Review/Merge/Push (§11)

- **Collapsible git bar** (`git_bar.dart`, key `chat-git-bar`): Pull + Push
  always; **Review & Merge** only when the conversation has a mergeable
  `ralph/*` Autopilot branch. Collapses while the composer is focused/non-empty.
- **Review & Merge sheet** (`review_merge_sheet.dart`): commit count + changed-
  files summary + target-branch picker (defaults to project default, remembers
  on change) + side-by-side **Merge & push** (default) and **Create PR**.
- **Auto-publish on finish** (§11.6): when `git_publish.auto_on_finish` is ON, a
  finished loop auto Merge&push (or opens a PR per `git_publish.mode`), respects
  the branch guard + pull-before-push safety, and sends a phone notification on
  success/failure. OFF → an explicit "Review & Merge" affordance is surfaced.

### New server endpoints (additive overlay — WSL rebuild required)

All under `/api/v1/git`, same per-user JWT isolation as conversations:

| Endpoint | Action |
|---|---|
| `POST /api/v1/git/pull` | `git pull --rebase --autostash`. |
| `POST /api/v1/git/push` | FF-only push, never `--force`. |
| `GET  /api/v1/git/diff` | Changed-files summary for the merge sheet. |
| `POST /api/v1/git/merge` | Merge source→target (merge commit) + push target. |
| `POST /api/v1/git/pull-request` | Push source + open GitHub/GitLab PR (linked OAuth token); return URL. |
| `GET  /api/v1/git/branches/search` | Read-only branch list for the picker. |

Every write endpoint: branch guard (refuse protected-branch direct merge/push
unless allowed), no force-push ever, structured `{reason, detail}` errors.

## Files touched (Flutter / Dart)

**New**
- `lib/features/conversations/autopilot_routing.dart` — pure routing logic + thresholds.
- `lib/features/conversations/autopilot_loop_active.dart` — `autopilotLoopActiveProvider` (drives the orange chrome off "is a loop live").
- `lib/features/conversations/autopilot_suggestion_chip.dart` — the borderline-case chip.
- `lib/features/conversations/git_bar.dart` — the collapsible chat git bar.
- `lib/features/conversations/review_merge_sheet.dart` — the merge/PR bottom sheet.
- `lib/services/autopilot_classifier_api.dart` — typed client for `/ralph/classify`.
- `lib/services/git_ops_api.dart` — typed client for the 6 `/git/*` endpoints.

**Edited**
- `lib/features/conversations/chat_screen.dart` — `_send()` auto-route rework,
  `_startAutopilot` (renamed from `_sendRalphMode`), Undo snackbar, manual
  override, git-bar mount + auto-publish-on-finish, orange chrome re-keyed off
  `autopilotLoopActiveProvider` (no toggle).
- `lib/features/conversations/slash_command_handler.dart` — `/autopilot` + `/auto`
  (+ aliases); `ralph*` tokens kept as hidden back-compat.
- Display-string renames across the 5 loop screens, status pill/tile/strip, queue,
  home tiles, LLM-profiles setting, settings copy.

**Removed**
- `composer_mode_toggle.dart` (+ its tests). The `composer_mode.dart` store is
  kept for the per-conversation soft-bias.

## Server overlay files (`.pockethands-patches/v0/openhands/server/routes/`)

- `ralph_synthesis.py` — `classify_task_route()` (guarded LLM seam, off-thread
  `llm.completion()`, `POCKETHANDS_RALPH_CLASSIFY_TIMEOUT_SEC` default 12.0 floor 1.0).
- `ralph_classify_prompt.md` — co-located strict-JSON classify prompt asset.
- `ralph.py` — `POST /api/v1/ralph/classify` (auth `ralph:start`, defensive parse,
  `422 empty_message`, fallback agent route, never 5xx for model errors).
- `git_ops.py` — the 6 `/api/v1/git/*` endpoints, mounted on the app factory.

### ⚠️ WSL-rebuild reminder

The classify endpoint (`/api/v1/ralph/classify`) and the git endpoints
(`/api/v1/git/*`) are **Mac-side overlay edits only**. They are NOT live until a
human triggers the WSL server rebuild per **deploy runbook §2.5**. Until then the
Dart clients degrade safely: the classifier falls back to the local heuristic
(default `agent`), and the git bar surfaces structured errors rather than 5xx.

## Test/quality notes (final gate, iter-012)

- `flutter analyze` — clean across `pockethands/`.
- `flutter test` — green across the suite, with **3 pre-existing** LLM-profiles
  tests skipped (they fail at the PRD base commit `672937f`, are unrelated to
  this PRD, and are caused by the empty/unauthorized state rendering below the
  list fold). These are tracked as a tracker **FOLLOW-UP**, not silently dropped.
- The orange-chrome `autopilotLoopActiveProvider` was reworked from an async
  generator (which leaked a pending timer past widget disposal, failing every
  chat-mounting widget test) to a cancellable `Timer.periodic` cancelled in
  `ref.onDispose` — mirroring the status-strip/tile pattern.
- The composer attachment sheet was made scrollable so the added "Run on
  Autopilot" row (§3.5) no longer overflows on short surfaces.
