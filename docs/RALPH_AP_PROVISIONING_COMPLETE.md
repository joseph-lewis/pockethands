---
tags: [project-doc, openhandapp, pockethands, ralph, agent-provisioning, merge]
date: 2026-05-21
status: complete
---
# Ralph Agent-Provisioning v2 — Complete + Merged to main

## Summary

The PocketHands agent-provisioning-v2 plan completed autonomously over a 36h 39m Ralph loop (iters 001-083, branch `ralph/20260519-192907`). Two-account isolation (T-D2) was reconfirmed as already-done (not actually deferred), the server allow-list was locked to `joseph-lewis,iworkr`, and the full branch was merged to `main` and pushed to GitHub.

## What Changed

- **`main` on `joseph-lewis/pockethands`** is now at `f321eb8`, the merge commit of the ralph branch (was orphan `e62d144` with only AGENTS.md + .gitignore).
- **168 ralph commits** merged with `--allow-unrelated-histories` + `--no-ff`. Conflicts on `.gitignore` and `AGENTS.md` resolved by taking the ralph branch versions (curated supersets of the orphan-main stubs).
- **`.ralph/SUMMARY.md`** committed as iter-083's T-AP-FINAL artifact (Ralph had staged the file empty earlier; we re-added with the 19KB content before the merge).
- **Server allow-list lockdown** on WSL: `/home/claude/openhands-app.env` line `OPENHANDS_ALLOWED_GITHUB_LOGINS=joseph-lewis,iworkr` (was empty = open to any GitHub login). `systemctl --user restart openhands-app` → active.
- **`RALPH_PROGRESS.md`** at `/Users/bigsms/notes/openhandapp/` (outside repo, intentionally) appended with the T-D2 reconfirmation + D2-FINAL-LOCKDOWN + RALPH-AP-COMPLETE-FINAL markers.

## Architecture / Design Decisions

### T-D2 was already green — "brother's handle" was a stale framing

The PRD §13 LOOP4070 deferral text framed T-D2 (two-account isolation empirical test) as blocked on the user supplying a brother's GitHub handle. But sibling-plan iter-011 on 2026-05-19 18:30 UTC had already executed the full test using `iworkr` (`github:224364721`) as the second account against `joseph-lewis` (`github:42229769`). All three exit criteria (settings isolation, per-user dirs, conversation search isolation) green. The brother-handle text never updated when iworkr was used instead.

**Per-user isolation layers (all GREEN):**
1. OS user dirs — `/.openhands/users/github:<id>/` (T-A1/T-A2 audited SAFE)
2. SQL row isolation — `user_id` columns on 6 tables, JWT-derived filter (T-B2 `:patches-v5-fix1`)
3. OAuth gating — `OPENHANDS_ALLOWED_GITHUB_LOGINS` env var (now locked to two real accounts)
4. JWT cookie — 30d, `sub: github:<numeric-id>`
5. Empirical proof — T-D2 marker-string test 2026-05-19

### Merge strategy: `--allow-unrelated-histories --no-ff`

`main` was deliberately created as an orphan branch by iter-006 (oracle Q-20260519T032345Z) to ensure the very first push to GitHub couldn't accidentally leak secrets — orphan = no shared history with the unvetted ralph work. The ralph branch contained all the actual work but was never based on main. `--allow-unrelated-histories` is the intentional join point; `--no-ff` preserves the 168-commit ralph history as a forensic record of the autonomous loop.

## Key Files

- `/Users/bigsms/src/Projects/OpenHandApp/.ralph/SUMMARY.md` — 209-line close-out artifact written by iter-083
- `/Users/bigsms/src/Projects/OpenHandApp/pockethands/docs/AGENT_PROVISIONING_OVERVIEW.md` — public-facing system docs (iter-081)
- `/Users/bigsms/src/Projects/OpenHandApp/AGENTS.md` — root agent instructions (final form on ralph branch)
- `/Users/bigsms/notes/openhandapp/RALPH_PROGRESS.md` — append-only operational log (outside repo)
- `/home/claude/openhands-app.env` (WSL server) — `OPENHANDS_ALLOWED_GITHUB_LOGINS=joseph-lewis,iworkr`
- `/home/claude/openhands-app.env.bak-pre-d2-lockdown-<ts>` (WSL server) — pre-lockdown backup

## Testing / Verification

Post-lockdown smoke tests (2026-05-21 10:17 NZST):

```
$ systemctl --user is-active openhands-app
active

$ grep ^OPENHANDS_ALLOWED /home/claude/openhands-app.env
OPENHANDS_ALLOWED_GITHUB_LOGINS=joseph-lewis,iworkr

$ curl -H "Authorization: Bearer JWT_A" http://localhost:3000/api/v1/users/me
HTTP 200 — {"language":"en-A-marker", ...}     ← T-D2 marker still persisted

$ docker exec openhands-app ls /.openhands/users/
github:224364721
github:42229769
```

Post-merge GitHub verification:

```
$ git ls-remote origin main
f321eb80d94d5f57f4a1b7d410fc8c62da512579  refs/heads/main
```

## Dependencies / Side Effects

- **Subsequent Ralph runs** (Part 2 of provisioning, "PocketHands phone-side" testing, etc.) should start from `main` now, not `ralph/20260519-192907`. The Part 2 PRD's GATE-3 ("RALPH-AP-COMPLETE marker present") is satisfied.
- **Any third user** added later (e.g. brother's GitHub handle) is a single edit:
  ```
  ssh ... 'sed -i "s|^OPENHANDS_ALLOWED_GITHUB_LOGINS=.*|OPENHANDS_ALLOWED_GITHUB_LOGINS=joseph-lewis,iworkr,<new-handle>|" /home/claude/openhands-app.env && systemctl --user restart openhands-app'
  ```
- **The ralph branch** (`ralph/20260519-192907`) is preserved on origin for archival. Don't delete — it's the forensic record of the autonomous loop.
- **Live image** on the server remains `pockethands-openhands:e3d9abf-patches-v16`. Merging to main does NOT redeploy — that's a separate step.

## Stats (for posterity)

- 36h 39m wall-clock
- 83 iterations, 0 failed, 0 unrecovered hangs
- 31 oracle questions raised, 34 answers (some duplicates merged)
- 15 task-splits authorized by oracle (chunking large tasks to dodge total_timeout kills)
- 21 Sentinel reviews invoked
- 14 patch image tags built + deployed (v3 → v16, v8 burned per "never reuse a tag")
- 168 commits merged
- ~100+ unit tests added
- 5 MCP catalog entries reconciled into `oh-mcp-*` containers
- 3 Flutter Settings screens added
- 1.5GB MemPalace data migrated Mac → WSL
- 1 server-canonical Obsidian install on Windows host
- 0 manual interventions required during the loop (1 outside it: this lockdown)
