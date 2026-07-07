---
tags: [project-doc, pockethands, gocode-notify, notifications, ide-hooks]
date: 2026-06-18
status: complete
---
# GoCode Notify — Cross-IDE Question Detection ("Agent needs you" vs "finished")

## Summary

Fixed the reported bug where **IDE questions in Cursor were arriving on the phone
as "completed" instead of "question"**. Root cause: Cursor exposes **no**
"agent needs input" signal, so a question is indistinguishable from a completion
at the only signal we get (the `stop` hook). Shipped a package-only fix
(`@trygocode/notify@0.5.0`) that wires the **best-available question signal into
every supported IDE**, and corrected the stale README mapping that wrongly said
`aborted → awaiting_input`.

## The real problem (and why the earlier fix was NOT the cause)

The user suspected the earlier force-stop fix broke question detection. It did
not. Two **separate** signals were being conflated:

- **User force-stop** = Cursor `stop` hook with `status: "aborted"` (pressing the
  Stop button). The 2026-06-13 fix correctly **suppresses** this — a manual stop
  should send nothing. This is correct and unchanged.
- **Agent asks a question** = a *different* event entirely. The problem is Cursor
  has **no event for it**:
  - Cursor's docs explicitly list `Notification` and `PermissionRequest` as
    **unsupported** (`| Notification | - | No |`).
  - The only end-of-turn signal is `stop` with `status: completed|aborted|error`
    — none of which means "asked a question, waiting."
  - Cursor's `AskQuestion` / `AskUserQuestion` tool fires **ZERO** `preToolUse` /
    `postToolUse` hooks — a **confirmed-open Cursor bug** (forum threads 152230 +
    161836, "no workaround", tracked internally by Cursor staff).

So a Cursor question ends the turn as `completed` (or absent status) →
`finished`. There is genuinely no live signal for it today on Cursor.

## What changed (per IDE)

| IDE | Question signal | Status after this change |
|---|---|---|
| **Claude Code** | dedicated `Notification` hook → `awaiting_input` | ✅ Already wired (unchanged) — questions show as "Agent needs you" |
| **OpenCode** | NEW: `permission.asked` plugin event → `awaiting_input` | ✅ Live — OpenCode genuinely exposes a needs-you signal |
| **Cursor** | NEW: dormant `postToolUse` hook scoped to `AskQuestion` → `awaiting_input` | ⏳ Installed but dormant (Cursor bug); auto-activates on upstream fix |

## Architecture / Design Decisions

- **Package-only, zero per-machine edits.** Everything ships in the published
  `@trygocode/notify` package. Users only ever run `gocode-notify setup --force`
  to re-merge the corrected hook set — we never hand-edit a specific machine's
  config.

- **Cursor: install the hook DORMANT, ahead of the fix.** Rather than wait for
  Cursor to fix their `AskQuestion` tool-hook bug, we install the
  `postToolUse` hook scoped to `^(AskQuestion|AskUserQuestion|ask_question)$`
  now. It fires nothing today (Cursor skips the hook), but the moment Cursor
  ships their fix it **auto-activates with no new install** for every user
  already running `@latest`. The `stop`-hook `finished` fallback stands until
  then. The matcher covers all three tool-name variants because the question
  tool has shipped under different names across IDE/CLI/versions.

- **OpenCode: use permission events as the real question signal.** Unlike Cursor,
  OpenCode's plugin event bus exposes `permission.asked` — fired the instant the
  agent pauses to ask the user to approve/answer something. We map it to
  `awaiting_input`. We deliberately listen to `permission.asked` **only** (NOT
  `permission.updated`/`permission.replied`, which also fire AFTER the user
  answers and would re-ping a resolved question — Sentinel finding `trca5kuh`). A
  **separate** per-session debounce (`lastAskedAt`, distinct from the end-of-turn
  `lastFiredAt`) ensures a permission request is never suppressed by a recent
  `finished` ping (different event class) and coalesces a burst of asks for one
  prompt into one ping. The permission branch is checked FIRST so a question is
  never misread as a plain end-of-turn.

- **Distinct dedupe-keys.** The Cursor question hook uses
  `--dedupe-key cursor-ask-question` and OpenCode uses
  `--dedupe-key opencode-permission`, so a question ping coalesces with itself
  but never collides with the end-of-turn ping.

- **Corrected stale README.** The old table claimed `aborted → awaiting_input`,
  which contradicted the actual (correct) 0.4.0 behaviour of suppressing aborted.
  Now documented as "suppressed — no notification" plus a cross-IDE question
  table and the Cursor caveat.

## Key Files

- `tools/gocode-notify/src/cursor.ts` — `CURSOR_ASK_QUESTION_COMMAND`,
  `CURSOR_ASK_QUESTION_MATCHER`, `mergeAskQuestionHook`, `stripOurToolHooks`,
  `isOurToolHookGroup`; wired into `writeCursorConfig` + `uninstallCursorConfig`.
- `tools/gocode-notify/src/opencode.ts` — `OPENCODE_ASK_COMMAND`; plugin body now
  has `lastAskedAt` + `maybeAsk()` + a `permission.asked` event branch (only);
  `fire()` now takes the command as a parameter.
- `tools/gocode-notify/src/claude.ts` — unchanged; already wires
  `Notification → send --kind awaiting_input` ("Agent needs you").
- `tools/gocode-notify/README.md` — corrected mapping table + new question
  section + 0.5.0 changelog.
- `tools/gocode-notify/src/version.ts` + `package.json` — 0.5.0.
- Tests: `test/cursor.test.ts` (+5 T-CUR3), `test/opencode.test.ts` (+3).

## Testing / Verification

- `npm run build` clean (tsc, no errors).
- Full suite: **497/497 passing** (489 prior + 8 new).
- Smoke: generated `~/.cursor/hooks.json` contains the `stop` hook +
  `postToolUse` group `{matcher:"^(AskQuestion|AskUserQuestion|ask_question)$",
  hooks:[{type:"command",command:"… --kind awaiting_input …"}]}`.
- Idempotency + surgical uninstall verified for the nested postToolUse shape.

## Dependencies / Side Effects

- Users must run `gocode-notify setup --force` once to wire the new hooks into
  Cursor + OpenCode. New installs get them automatically.
- Cursor question detection remains DORMANT until Cursor fixes their upstream
  `AskQuestion` tool-hook-skip bug — track forum 152230 / 161836.
- The `awaiting_input` kind already flows through the existing server gate
  (foreground-suppression + dedup) and Flutter deep-link, so no server/app
  change was required for the question kind itself.
