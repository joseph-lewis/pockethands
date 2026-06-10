---
tags: [project-doc, pockethands, homer, ralph, autopilot, resilience, sync, fix]
date: 2026-06-10
status: complete
---
# Homer / Ralph / Autopilot — Loop-Script Pinning + Completion-Verifier Hardening + Cursor 3.x Sync Fix

## Summary

Three independent reliability fixes shipped together, each addressing a concrete
failure observed in the last Homer run + the user's phone:

1. **Cursor 3.x chat sync regression** (`@trygocode/sync`) — the "where are my
   chats?" bug. Cursor 3.x stopped putting the conversation inline in the
   stop-hook payload and now hands a `transcript_path` to a JSONL file. The
   adapter only read inline `messages`, so every Cursor turn since 2026-06-07
   ~02:22Z synced *nothing*. Fixed + the explicit "loop chats shouldn't sync"
   suppression added.
2. **Loop-script fragility (fix A — per-run pin)** — Homer/Ralph/Autopilot exec
   their loop body straight from a *mutable* global/host scripts dir. Editing (or
   rsync/patching) that dir while a loop is live can crash the running bash
   interpreter — which is exactly how the last run died at the completion
   boundary. Now each run snapshots the whole scripts dir + prompts into its own
   `.<pfx>/bin` + `.<pfx>/prompts` at launch and execs from that frozen copy.
3. **Completion-verifier bypass (fix B — verifier hardening)** — the final
   Oracle-Prime PRD verification could be skipped two ways: the `*_ALL_DONE`
   marker path exited without it, and a crash near the completion boundary
   skipped it. Now every "loop finished" path routes through a single
   `run_completion_verifier`, plus an EXIT-trap safety net runs it if the loop
   dies while the tracker is complete and it never ran.

All three were applied for **parity across all four loop installs** (Homer Mac,
Ralph project-local, Ralph Mac-global, WSL Autopilot) and the WSL Autopilot copy
was deployed live + verified.

## Why each was a real bug (from the last Homer run + phone)

- **Sync:** `~/.gocode/sync.log` shows the last successful Cursor capture at
  `2026-06-07T02:22:31Z`, then an unbroken wall of `nothing to sync` — the exact
  timestamp Cursor 3.x auto-updated its stop-hook payload. Phone showed only
  stale chats because no new chat ever uploaded.
- **Pin:** the run crashed at completion with a `_loop_inner.sh` bash syntax
  error. Root cause was a mid-run edit to the **global** `_loop_inner.sh` (bash
  re-reads the script file as it executes; an edit landing mid-iteration can
  introduce a parse error on a not-yet-read region and kill the live process).
- **Verifier:** because the crash happened on the completion path, the
  end-of-run Oracle-Prime PRD verification (`verify_on_complete`) never ran — so
  "did Oracle Prime verify the whole PRD at the very end?" was **NO**. The
  `*_ALL_DONE` marker path also exited `completed` without ever calling the
  verifier, independent of any crash.

## Fix 1 — Cursor 3.x sync (`tools/gocode-sync`)

### What changed
- `src/capture/cursor.ts` — `captureCursor` is now **async** and, when no inline
  conversation is present, reads the `transcript_path` JSONL file (mirroring the
  Claude adapter). It parses Cursor 3.x records `{ role, message: { content:
  [{type:"text",text}] } }` and tolerates Claude's `{type,...}` shape. Session id
  falls back to the transcript filename when `conversation_id` is absent.
- **Loop-origin suppression** — Ralph/Homer/Autopilot loop iterations inject
  distinctive sentinels the agent is told to emit (`RALPH_ALL_DONE`,
  `RALPH_ITER_OK`, `HOMER_QUESTION`, …). A captured transcript containing them in
  an early user turn is dropped from sync, so loop iterations never become chats —
  only their lifecycle *notifications* surface. Accurate-by-construction (markers
  are runner-injected → no false positives on human chats). Override via
  `GOCODE_SYNC_NO_LOOP_SUPPRESS=1`.

### Verification
- `tsc` build clean; **59/59 unit tests pass** (added a transcript_path test + a
  loop-suppression test).
- **Live end-to-end:** fed the real sync CLI a simulated Cursor 3.x stop-hook
  payload (`transcript_path` only) → `ON-SYNC: captured 843 msg(s), 400273B` →
  `upload ok`. A synthetic loop-iter transcript correctly returned
  `nothing-to-sync`.
- The fix is in the durable TS source (rebuilds to `dist`, republishes) AND the
  live npx cache copy (`~/.npm/_npx/2643fc30e443e81b/...`), so it works
  immediately and survives the next publish. (Installed == npm latest 0.2.6, so
  `npx -y` won't re-fetch and clobber the cache patch in the meantime.)

## Fix A — Per-run script pin (immutability)

### Design
At launch, `<pfx>_run.sh` snapshots the **entire** scripts dir (small — ~2M) into
`$PROJECT_ROOT/.<pfx>/bin` and the prompts into `.<pfx>/prompts`, then sets
`EXEC_DIR` to the pin and execs `_loop_inner.sh` (and sources `_common.sh`, and
exports `<PFX>_PROMPTS`) from there. The whole dir is copied (not a minimal set)
so no transitive dependency — Python siblings imported via `sys.path`, sourced
`.sh`, the `../prompts` fallback — is ever missing. `cp -rf` tolerates the stray
`__pycache__` subdir; success is re-checked via `[[ -f .../_loop_inner.sh ]]`.

### Properties
- **Mid-run edits to the global/host dir can no longer touch a running loop** —
  the live process only ever reads its frozen `.<pfx>/bin` copy.
- **Per-project** — the pin lives in *this* project's `.<pfx>/`, so parallel
  loops on other projects are unaffected, and the Layer-2 duplicate-driver scan
  (`pgrep -f _loop_inner.sh`, cwd-filtered) still works (filename unchanged).
- **Fail-open** — if the pin can't be written (perms/disk), it falls back to the
  global dir (old, still-functional behaviour) rather than refusing to run.
- **Queue-advance** inherits the snapshot: `<pfx>_archive_and_advance.sh` (exec'd
  from the pinned copy) re-launches `<pfx>_run.sh` from the pin, which re-pins a
  fresh `.<pfx>/bin` for the next PRD — still immutable per run.

## Fix B — Completion-verifier hardening

### Design
A single `run_completion_verifier()` helper is the ONE place `_verify_complete.sh`
is invoked. It stores the verifier rc in a **global `_VC_RC`** (`0`=approved/
disabled, `10`=REOPEN, other=approved/fail-open) and sets a global `_VERIFY_RAN=1`.
Three call sites now route through it: `run_completion_verifier` then `(( _VC_RC
== 10 ))`.

> **rc-capture caveat (fixed in the follow-up commit, self-review catch):** the
> helper must NOT be called via command substitution
> (`_vc_rc="$(run_completion_verifier)"`). `_verify_complete.sh` writes
> human-readable status to **stdout** (`_vc_say`), so capturing its output would
> fold that text into the rc and corrupt the `== 10` comparison. The helper runs
> the verifier with stdout flowing to the terminal (as the original inline code
> did) and returns the rc via the global `_VC_RC`. Verified in isolation: a chatty
> verifier returning 10 yields `_VC_RC=[10]`; the buggy cmd-subst form yielded the
> polluted multi-line value.

Three call sites now route through it:

1. **Tracker-complete gate** (`unchecked==0`) — sets `_TRACKER_COMPLETE_SEEN=1`,
   then calls the helper (unchanged behaviour, refactored to the shared site).
2. **`*_ALL_DONE` marker path** — previously exited `completed` with NO
   verification. Now sets `_TRACKER_COMPLETE_SEEN=1` and routes through the helper;
   a REOPEN (rc 10) keeps looping (and runs the fix iter on Oracle Prime when
   Prime is enabled) instead of declaring done.
3. **`on_driver_exit` EXIT trap** — last-resort safety net: if the loop is dying
   while `_TRACKER_COMPLETE_SEEN=1` but `_VERIFY_RAN=0` (e.g. a crash near the
   completion boundary), it runs the verifier from the trap in a guarded subshell
   so a finished PRD still gets its final check. Runs at most once; best-effort;
   never blocks lock release or changes the exit code.

Net: there is no longer any "loop finished" path — self-reported ALL_DONE, tracker
exhaustion, or a crash at the boundary — that can skip the final Oracle-Prime PRD
verification when `verify_on_complete` is enabled.

## Autopilot (WSL) parity — why it needed BOTH fixes

The WSL Autopilot loop is NOT immune: its `ralph_supervisor.py` is baked into the
Docker image (immutable), but it only *shells out* to mutable host bash in
`/home/claude/openhands-ralph/bin/` (`ralph_run.sh` → `_loop_inner.sh`), which is
live-patched via `patch`/rsync. So a mid-run host edit can crash a live Autopilot
loop (needs fix A), and the same `*_ALL_DONE`/crash verifier-skip exists (needs
fix B). Both were applied to the WSL copy and **deployed live**.

## Deployment + verification (all four installs)

| Install | Path | Status |
|---|---|---|
| Homer (Mac global) | `~/.cursor/skills/homer/scripts/` | pin + verifier, `bash -n` OK, pin copy functionally tested |
| Ralph (project-local) | `OpenHandApp/.cursor/skills/ralph/scripts/` | pin + verifier, `bash -n` OK, committed to repo |
| Ralph (Mac global) | `~/.cursor/skills/ralph/scripts/` | pin + verifier, `bash -n` OK |
| **Autopilot (WSL prod)** | `/home/claude/openhands-ralph/bin/` | pin + verifier, **deployed live**, `bash -n` OK on host, SHA256 == local, originals backed up `.bak-pin-verifier-<ts>` |

- WSL transfer was byte-perfect (SHA256 of deployed files == local patched
  files). No loop was running at deploy time.
- `verify_on_complete` is **inert unless `loop.verify_on_complete: true`** in a
  run's `config.json`, so existing loops are unchanged by fix B.

## Key Files

- `tools/gocode-sync/src/capture/cursor.ts` — transcript_path read + loop suppression
- `tools/gocode-sync/test/capture.test.ts` — new tests (59/59)
- `~/.cursor/skills/homer/scripts/homer_run.sh` — pin block + EXEC_DIR repoint
- `~/.cursor/skills/homer/scripts/_loop_inner.sh` — verifier helper + ALL_DONE + EXIT-trap
- `OpenHandApp/.cursor/skills/ralph/scripts/{ralph_run.sh,_loop_inner.sh}` — same (repo-tracked)
- `~/.cursor/skills/ralph/scripts/{ralph_run.sh,_loop_inner.sh}` — same
- WSL `/home/claude/openhands-ralph/bin/{ralph_run.sh,_loop_inner.sh}` — same (deployed)

## Dependencies / Side Effects

- The pin writes `.<pfx>/bin` + `.<pfx>/prompts` into the run's `.homer`/`.ralph`
  dir. These are loop-bookkeeping artifacts and should be treated as ephemeral
  (already covered by `.gitignore` `.homer/` / `.ralph/` patterns).
- If you edit a loop script and want a RUNNING loop to pick it up, you must stop +
  restart that loop (the pin intentionally ignores live global edits — that's the
  whole point). New runs always re-pin from the latest global/host scripts.
- The sync suppression keys on `RALPH_*`/`HOMER_*` sentinels; if a new marker is
  introduced, add it to `LOOP_SENTINELS` in `cursor.ts` to keep suppression
  complete.
