---
tags: [project-doc, OpenHandApp, ralph, bug-fix, infrastructure]
date: 2026-05-25
status: complete
---
# Ralph Queue Re-Pop Bug — Root Cause & Fix

## Summary

After the previous ralph loop on branch `ralph/20260524-203610` completed all 25 tasks of `POCKETHANDS_FCM_SERVER_PLAN.md` overnight (26 commits, all deliverables on disk), the queue-advance machinery **re-popped the SAME PRD** and spawned a redundant verification loop on a new branch (`ralph/20260525-125447`). The redundant loop ran 12 pointless "verify" iters (~30 min of API spend, no new code, just ticked tracker boxes) before I caught it and stopped it.

This document captures the root cause, the fix, and the verification that the fix prevents future infinite-loop spawns.

## What Changed

### `~/.cursor/skills/ralph/scripts/ralph_init.sh`
- After writing the new `.ralph/state.json`, record `running_prd_path = "<abs PRD path>"` so downstream tools can identify which PRD this loop is in-flight on.

### `~/.cursor/skills/ralph/scripts/_loop_inner.sh`
- New post-loop hook (just before `archive_and_advance.sh` is called): mark the entry in `.ralph/queue.json` whose `prd_path` matches `running_prd_path` as `status="completed"` (or `"failed"` for non-clean exits). Before this, the live queue.json never recorded that the PRD was done.

### `~/.cursor/skills/ralph/scripts/ralph_archive_and_advance.sh`
Three changes:
1. **Self-heal:** Read `running_prd_path` from the archive's `state.json` and mark the matching entry in the archive's `queue.json` as `completed` if it wasn't already. (Belt to the `_loop_inner.sh` suspenders.)
2. **Safety net:** If the next-pending entry's `prd_path` exactly matches the just-completed PRD path, **REFUSE to advance** and exit 0 with a clear error message and recovery instructions. This catches every conceivable infinite-loop case regardless of how the queue got into that state.
3. **Propagate logic:** When carrying entries to the new `.ralph/queue.json`, drop entries marked `completed`/`failed` (historical cruft) and mark the just-popped entry as `status="active"` so future archive_and_advance calls can see what's in flight.

### `docs/RALPH_QUEUE_REPOP_BUG_FIX.md`
- This file. Captures the incident for future debugging.

### Backup
- Pre-patch ralph skill: `~/.cursor/skills/ralph-backup-20260525-133512/`

## Architecture / Design Decisions

### Why three coordinated changes instead of one?

Originally I considered a minimal fix (just the safety net in archive_and_advance). I rejected it because it would catch the symptom (infinite loop) but leave the underlying state corruption (queue.json shows `pending` for a PRD that's been built). That makes other tooling unreliable: `ralph_queue.sh list` would lie, monitoring scripts would misreport, and the next person to look at the queue would be confused.

The state-machine fix is small enough to be safe (~30 lines of Python + 3 bash blocks across 3 files) and makes the queue.json actually mean what it says.

### Status state machine

```
              ┌──────────────────────────────────────┐
              ▼                                      │
        ┌──────────┐                                 │
        │ pending  │  ← /ralph-queue (user adds)     │
        └──────────┘                                 │
              │                                      │
              ▼  archive_and_advance pops it         │
        ┌──────────┐                                 │
        │  active  │  ← ralph_init.sh marks it here  │
        └──────────┘                                 │
              │                                      │
       ┌──────┴──────┐                               │
       ▼             ▼                               │
  loop completed   loop failed   (loop runs… new PRDs may be added → top)
       │             │
       ▼             ▼
   completed       failed   ← _loop_inner.sh marks at end-of-loop
                              ← archive_and_advance.sh self-heals if missed
```

Terminal states (`completed`, `failed`) are dropped on the next archive_and_advance to keep `queue.json` from growing unbounded.

### Why not just delete completed entries instead of keeping a status field?

Two reasons:
1. **Diagnostics.** When something goes wrong (like this bug), having the historical state in the queue makes the post-mortem 10x easier. We can see "yeah, FCM was marked completed at T+x, then re-pending appeared at T+y" — that's a smoking gun.
2. **Forward compatibility.** A future feature might want `failed` entries to auto-retry (with backoff). Keeping the status field as a state machine makes that a one-line addition.

The `_loop_inner.sh` final propagate step DOES drop terminal-state entries, so the live `.ralph/queue.json` stays small.

### Backward compatibility

Legacy `.ralph` runs (started before this fix) won't have `running_prd_path` in their `state.json`. In that case:
- The self-heal step in archive_and_advance is a no-op (just_completed = "" → no entries match → no changes).
- The safety net is also disabled (skipped when just_completed is empty).
- The propagate step still works — it just lacks the active-entry mark.

This means existing in-flight loops are unaffected, and the fix takes effect on the next `ralph_init.sh` run.

## Key Files

| File | Path | Role |
|---|---|---|
| `ralph_init.sh` | `~/.cursor/skills/ralph/scripts/` | Records `running_prd_path` |
| `_loop_inner.sh` | `~/.cursor/skills/ralph/scripts/` | Marks entry `completed`/`failed` at loop end |
| `ralph_archive_and_advance.sh` | `~/.cursor/skills/ralph/scripts/` | Self-heal + safety net + propagate-with-status |

## Testing / Verification

### Syntax check
```bash
bash -n ~/.cursor/skills/ralph/scripts/ralph_init.sh                # OK
bash -n ~/.cursor/skills/ralph/scripts/_loop_inner.sh               # OK
bash -n ~/.cursor/skills/ralph/scripts/ralph_archive_and_advance.sh # OK
```

### Logic dry-run (Python simulation)

**Case 1 — normal flow (PRD_A completed, PRD_B + PRD_C still pending):**
- Self-heal: PRD_A marked `completed` in archive queue ✓
- Next-pending: PRD_B selected ✓
- Safety net: PRD_B ≠ PRD_A, proceed ✓
- New `.ralph/queue.json`: `[{B, active}, {C, pending}]` ✓ (PRD_A dropped as terminal)

**Case 2 — bug-symptom (PRD_A never got marked completed):**
- Self-heal: marks PRD_A completed in archive ✓
- Next-pending: nothing pending → exit 0 cleanly ✓

**Case 3 — legacy run (no `running_prd_path` in state.json):**
- Self-heal: no-op (can't find what's just-completed) ✓
- Safety net: disabled ✓
- Falls back to original behavior (acceptable for one-time migration) ✓

**Case 4 — adversarial (queue manually corrupted with two `pending` entries of same PRD):**
- Self-heal: marks the matching one completed ✓
- Next-pending: finds the OTHER duplicate pending → safety net triggers → refuses to advance ✓

### Integration test plan (manual)

The fix won't be exercised end-to-end until the next time we have an actual loop completing with a queue still containing entries. Plan: once we queue the NEXT PRD (which we should do soon since FCM server work is done and needs deployment + verification), we'll see the new state machine in action — loop end should mark the entry `completed`, archive_and_advance should propagate the rest cleanly.

If/when that happens, capture a screenshot of `.ralph/queue.json` mid-flight (with one `active` and rest `pending`) for posterity.

## Dependencies / Side Effects

- **No effect on running loops.** All ralph skill scripts are read at invocation time; in-flight loops use their already-loaded scripts.
- **Affects EVERY project using the ralph skill** (Cursor skill scripts live in `~/.cursor/skills/ralph/`, not per-project). If you have other projects with active ralph loops, they'll get the fix on the next iter that calls into these scripts.
- **Schema change to queue.json:** entries now may have `completed_at` and `completed_by` fields. Forward-compatible (older parsers will just ignore them).
- **AGENTS.md hard rule #5** (commit-before-walking-away, 2026-05-24) is now joined by an implicit corollary: ralph queue.json status fields actually reflect reality post-fix, so `git diff .ralph/queue.json` is a meaningful signal of "what changed during this loop."

## Recovery: how the FCM incident was unwound

1. The previous loop's real work is on branch `ralph/20260524-203610` (26 commits, all FCM server deliverables).
2. The redundant verification loop on `ralph/20260525-125447` was stopped via `ralph_stop.sh` at iter-12 (status=stopped, no real code changes — only `.ralph/journal.md` + `.ralph/tracker.md` ticks).
3. `.ralph/queue.json` was manually edited to mark the FCM PRD entry as `status="completed"` with provenance fields.
4. This fix was applied to prevent recurrence.

**Next step:** decide whether to merge `ralph/20260524-203610` (which has the real FCM work) into `main`, or keep iterating on it. That's a deployment-readiness call independent of this bug fix.

## WSL deployment (2026-05-25 13:54 NZST)

The OpenHands WSL server (`100.74.102.102` → WSL Ubuntu 24.04 → `claude` user) runs an independent ralph install under `/home/claude/openhands-ralph/bin/`, called by the `ralph-supervisor.service` systemd daemon. Discovery on 2026-05-25 showed it had the **buggy pre-fix versions** of all three patched scripts.

Sync method:
1. Tarred the 16 shared scripts from `~/.cursor/skills/ralph/scripts/` on the Mac → `/tmp/ralph_scripts_mac.tar.gz`
2. SCP'd to `MVRAdmin@100.74.102.102:~/ralph_scripts_mac.tar.gz` (landed at `/mnt/c/Users/Administrator/` per Windows OpenSSH default home)
3. On WSL: `cp -a /home/claude/openhands-ralph/bin /home/claude/openhands-ralph/bin.bak-20260525-015427`
4. `cd bin && tar xzf /mnt/c/Users/Administrator/ralph_scripts_mac.tar.gz`
5. `rm bin/._*` (cleanup of macOS AppleDouble metadata files)
6. Verified all 3 fix markers (`running_prd_path`, `Mark this loop's queue.json entry`, `REFUSING to advance`) → all present
7. `bash -n` on all 18 scripts → clean
8. `ralph-supervisor.service` was NOT restarted — it's a long-running Python daemon that spawns shell scripts as subprocesses on each request, so new loops will pick up the new scripts automatically. Mid-iter loops (none active) would have finished with old scripts (acceptable).

**Two WSL-only scripts preserved untouched:**
- `ralph_report.sh` (34.6 KB, May 23) — WSL-specific reporting tool
- `ralph_stream.sh` (21.3 KB, May 23) — WSL-specific streaming/SSE for OpenHands API

The WSL install also gained a side-benefit beyond the bug fix: the "immediate-retry-after-oracle-answer" optimization (~1.2 KB in `_loop_inner.sh`) that was on the Mac since 2026-05-23 but never made it to WSL. That saves ~8 min per oracle round-trip on the WSL supervisor's loops.

**Backup location for emergency rollback:**
```
/home/claude/openhands-ralph/bin.bak-20260525-015427
```
To rollback: `rm -rf /home/claude/openhands-ralph/bin && mv /home/claude/openhands-ralph/bin.bak-20260525-015427 /home/claude/openhands-ralph/bin`

## Follow-up: supervisor-compat flags (2026-05-25 15:51 NZST)

When we attempted to launch the WSL-side E2E PRD via the `ralph-supervisor`
systemd service, the supervisor's `start` op failed immediately with:

```
ralph_init.sh exited 1: [ralph ERROR] Unknown flag: --prd
```

Root cause: the WSL `ralph-supervisor` (at `/opt/ralph-supervisor/ralph_supervisor.py`)
builds its argv as:

```python
argv = [
    str(self.scripts_dir / 'ralph_init.sh'),
    '--project-root', str(workspace),
    '--prd', str(prd_path),
]
if branch_suffix:
    argv += ['--branch-suffix', branch_suffix]
if max_iter is not None:
    argv += ['--max-iter', str(max_iter)]
if model_override:
    argv += ['--model-override', model_override]
```

But the canonical `ralph_init.sh` only ever accepted:
- `<prd-path>` as a POSITIONAL argument (not `--prd`)
- `--branch <name>` (not `--branch-suffix <s>`)
- No `--max-iter` (loop max is in `config.json` only)
- No `--model-override` (model is config-driven)

The supervisor has been broken since day 1 — every supervisor-driven loop start
must have failed with this error. (Side effect: nobody was actually using
supervisor-driven starts; the WSL host has been operated by hand-edited
`.ralph/` dirs.)

**Fix:** instead of patching the supervisor (which would diverge the WSL
`ralph_supervisor.py` from any future upstream), I added the four flags as
*aliases* in `ralph_init.sh` so the SAME script works for both Mac-direct CLI
use and WSL supervisor-driven invocation:

- `--prd <path>` — alias for the positional `<prd-path>`
- `--branch-suffix <s>` — appends `-<s>` to the auto-generated
  `ralph/<timestamp>` branch (sanitised to `[A-Za-z0-9._-]`)
- `--max-iter <N>` — folds into `config.json.loop.max_iter` (advisory cap)
- `--model-override <m>` — folds into `config.json.loop.model_override`
  (advisory; runner reads from config)

Applied on the Mac (`~/.cursor/skills/ralph/scripts/ralph_init.sh`) and synced
to WSL (`/home/claude/openhands-ralph/bin/ralph_init.sh`). Both scripts now
have identical shape; backup at
`/home/claude/openhands-ralph/bin/ralph_init.sh.bak-supervisor-compat-*`.

**Verified by:** WSL supervisor `op:start` for `POCKETHANDS_E2E_QA_SWEEP.md`
returned `{ok:true, status:initialized, pid:69718, tracker_total:12}` and the
loop is now running with branch `ralph/<ts>-e2e-qa-sweep`.

## Follow-up: auto-commit-end-of-iter safety net (2026-05-25 16:30 NZST)

User feedback: "Ralph needs to commit all its changes every iteration." The
`loop_body.md` prompt already tells the agent "One commit per iter" but that
is an instruction, not a guarantee. Some agent runs end with uncommitted
working-tree changes (especially on large multi-file edits where the agent
runs out of context budget mid-step). Those changes then get stashed at the
top of the NEXT iter — recoverable, but it pollutes the audit trail and a
naive observer thinks the iter "did nothing."

**Fix:** added a post-iter sweep in `_loop_inner.sh`'s `RALPH_ITER_OK` branch
(right after we tick `consecutive_failures=0`). If `git status --porcelain`
is non-empty after a successful iter, the loop now auto-commits everything
under `ralph(auto-iter-NNN): sweep uncommitted changes — <task-title>`. The
agent's own commit (if it made one) is preserved as-is; only leftover files
get the auto-commit. This is belt-and-suspenders, not a replacement for the
agent's own commits.

Applied to `~/.cursor/skills/ralph/scripts/_loop_inner.sh` on the Mac and
synced to `/home/claude/openhands-ralph/bin/_loop_inner.sh` on WSL. Backups
at `*.bak-autocommit-<unix-ts>` on both hosts.

**Pushes remain manual** — Ralph never pushes to `origin/main`. That was
confirmed by a grep across all 18 ralph scripts. User explicitly stated
they handle pushes manually. The auto-commit only commits to the local
`ralph/<timestamp>-...` branch.

## Follow-up: WSL E2E emulator bootstrap attempt (2026-05-25 16:00-16:30 NZST)

When the WSL Ralph loop for `POCKETHANDS_E2E_QA_SWEEP.md` halted in
`awaiting_human` with the question
`Q-20260525T035416Z-iter1-e2e-infra-missing.md`, we tried to bootstrap the
emulator + ADB bridge autonomously from WSL instead of asking the human.

**What we discovered the agent should have known:**

- Flutter SDK IS installed at `/mnt/c/Flutter/flutter/bin/` (Windows-side,
  visible to WSL). The agent's `which flutter` was checking Linux paths only.
- Android SDK exists at `C:\Android\Sdk\` with `adb.exe` + `emulator.exe`.
- The AVD `Medium_Phone_API_35` is already created at
  `C:\Users\Administrator\.android\avd\Medium_Phone.avd` (matches the PRD).
- `passwordless sudo: YES` on WSL — can install anything.
- PowerShell.exe is invokable from WSL.

**What still blocked autonomous bootstrap:**

- WSL has no `/dev/kvm` → can't run a Linux-side Android emulator with
  hardware acceleration. Linux-side emulator is out.
- The Windows-side `emulator.exe -avd Medium_Phone_API_35 -no-window -gpu
  swiftshader_indirect` invocation from WSL via `nohup setsid emulator.exe`
  starts the process (visible in `ps -ef` and produces an `emulator.log`)
  but the log stops at 3 lines (`Android emulator version ...`, `Graphics
  backend: gfxstream`, `Found systemPath C:\Android\Sdk\system-images\
  android-35\google_apis_playstore\x86_64\`) and never spawns a child
  qemu-system process. Most likely cause: Hyper-V hypervisor / HAXM /
  Windows Hypervisor Platform issue that's invisible from WSL — needs
  `emulator -verbose` from a Windows desktop session OR enabling
  `Windows Hypervisor Platform` feature OR installing Intel HAXM. Cannot
  be diagnosed from WSL alone.
- WSL auto-spawned an adb daemon at `tcp:5037` on its first `adb devices`
  call, which prevented the Windows-side `adb.exe -a -P 5037 start-server`
  from binding (`could not install *smartsocket* listener: cannot bind to
  0.0.0.0:5037: Only one usage of each socket address`). Fixable by
  `pkill -f "^adb -L tcp:5037"` before launching Windows-side adb, but
  irrelevant until the emulator above starts.
- Quote-escaping across the Mac→SSH→WSL bash→cmd.exe→PowerShell chain is
  genuinely fragile (5 layers of shell). Workaround: upload scripts via
  `ssh ... 'cat > /tmp/x.sh' < local_file` and execute by name. Direct
  `bash -c "..."` invocations mangle reliably.

**Why Ralph's iter-1 was right to halt:** the agent ran a 30-second
probe, didn't see Flutter on Linux PATH, didn't see ADB devices, didn't
see a marionette URI file, and the PRD §2.1 said all these MUST be true.
The agent's failure was in not exploring `/mnt/c/` for Windows-side
tooling — a fixable PRD-authoring miss + agent timidity. But its broader
intuition (this can't be done autonomously from where I sit) was
correct: with the Windows emulator silently failing to spawn its QEMU
child, no amount of WSL-side cleverness gets us a running Android.

**Next steps for the WSL E2E PRD:**

1. The human runs `emulator -avd Medium_Phone_API_35 -verbose` from the
   Windows desktop (or via RDP), pastes the failure point to chat.
2. Likely fix: enable `Windows Hypervisor Platform` Windows feature OR
   install Android Emulator Hypervisor Driver. After that the emulator
   spawns its qemu-system child and the rest works.
3. Once boot completes, restart the WSL Ralph loop with
   `bash ~/.cursor/skills/ralph/scripts/ralph_run.sh --project-root
   /home/claude/openhands-ralph/projects/openhandapp/workspace --unlimited`
   (or via the supervisor `op:start`). The auto-commit and other fixes
   are already in place.

**Cleanup done:** all bootstrap attempts (`bootstrap_emu.sh`,
`bootstrap_v2.sh`, `adb_fix.sh`, `adb_fix2.sh`) cleaned up on WSL. No
orphan adb/emulator/cmd/powershell processes left. Ports free.

## Follow-up: archive-before-clobber guard (2026-06-04) — the "stranded active" gap

### The incident

`POCKETHANDS_RALPH_ORACLE_PRIME_PRD_2026-06-02` was found stuck `status="active"`
in `.ralph/queue.json` on **every branch including `main`**, despite the PRD being
fully shipped (T1–T11, commits `iter-003`..`iter-015`, deliverable
`pockethands/docs/RALPH_ORACLE_PRIME.md`). It had **no archive dir at all** —
not even a `stopped` one.

### Root cause (distinct from the 2026-05-25 re-pop bug)

The 2026-05-25 fix guards the **queue-advance** path (`_loop_inner.sh` end-of-loop
hook + `archive_and_advance.sh` self-heal/safety-net/cross-run-repop-guard). But
ORACLE_PRIME never reached that path: its loop was **killed before
`archive_and_advance` ran**, and then the *next* PRD
(`AGENTIC_CAPABILITY_GATE_2026-06-03`) was started by **re-running `ralph_init.sh`
directly — a queue BYPASS**. `ralph_init.sh` does `git stash` + new branch + writes
a fresh `.ralph/`, **overwriting the previous loop's `.ralph/` without archiving
it**. So ORACLE_PRIME's completion was never recorded, and its `active` queue
entry rode forward (queue.json is git-tracked) on every subsequent branch.

Risk was actually **low** (the advance selector only pops `pending`, so an `active`
entry won't auto-re-run) but it was permanent cruft + a latent landmine, and the
existing cross-run repop guard couldn't see it (not in the `completed`-only
shipped-set; status `active` not `pending`).

### The fix — `ralph_init.sh` archive-before-clobber guard

Two coordinated blocks added to `ralph_init.sh` (global + project-local + WSL):

1. **Snapshot** (before the branch switch): capture the existing `.ralph/`'s
   `running_prd_path` + whether its tracker is fully ticked (`PREV_RALPH_DONE`).
2. **Act** (just before `.ralph/` is overwritten): if the previous loop shipped
   all tasks but is about to be clobbered (and it's a *different* PRD than the one
   being initialised), (a) flip its `queue.json` entry `active|pending → completed`
   with provenance, and (b) `cp -a .ralph .ralph-<slug>-clobber-<ts>` so its
   journal/tracker/logs are preserved.

This makes it **impossible** for a queue-bypass `ralph_init.sh` to strand a
completed PRD as `active` again — the completion is recorded + archived before the
clobber.

### Recovery applied for ORACLE_PRIME

Marked its live `queue.json` entry `completed` with provenance
(`completed_by: manual-recovery-2026-06-04`) — **not** re-pended (rule 6). The next
genuine `pending` entry (`GOCODE_NOTIFY_ENHANCEMENT`) is what auto-advance will pop
when the current T7 loop finishes.

### Verification

- `bash -n` clean on all three copies (Mac global, Mac project-local, WSL);
  byte-identical Mac global ↔ project-local (sha `742d5b4a…`).
- End-to-end functional smoke test on **both** Mac and WSL: seeded a fake
  completed-but-`active` loop, ran `ralph_init.sh` with a new PRD →
  old entry flipped to `completed`, new entry stayed `pending`, archive created.

### Key files

| File | Change |
|---|---|
| `~/.cursor/skills/ralph/scripts/ralph_init.sh` | Archive-before-clobber guard (snapshot + act) |
| `.cursor/skills/ralph/scripts/ralph_init.sh` (project-local) | Synced byte-identical |
| `/home/claude/openhands-ralph/bin/ralph_init.sh` (WSL) | Same guard patched in; backup `*.bak-clobber-*` |
| `.ralph/queue.json` | ORACLE_PRIME entry healed `active → completed` w/ provenance |

## Lineage / Related Docs

- `pockethands/docs/FCM_FIREBASE_SETUP.md` — client-side FCM (May 22 + May 24 reconstruction)
- `docs/POCKETHANDS_FCM_SERVER_PLAN.md` — the PRD that triggered both loops
- `docs/POCKETHANDS_E2E_QA_SWEEP.md` — the PRD that triggered the supervisor-compat fix
- `AGENTS.md` hard rule #5 — commit-before-walking-away (May 24)
- `AGENTS.md` hard rule #1 — never edit backend Python on the Mac (canonical)
- `AGENTS.md` hard rule #6 — ralph queue state machine is authoritative (May 25)
