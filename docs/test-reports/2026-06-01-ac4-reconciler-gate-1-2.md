# AC-4 — Reconciler Gate (AC-GATE-1/2) — PROD VERIFIED GREEN

**Date:** 2026-06-01 (Ralph iter-004)
**PRD:** `.ralph/prd.md` §2 (AC-GATE-1/2), §3, §5
**Host:** prod WSL Ubuntu-24.04 (`oh.jeltechsolutions.com`)
**Result:** ✅ GREEN — `users_scanned=2`, `catalog_entries=6`, zero "skipping catalog file" lines, no tick failures.

## What AC-4 requires

> On prod, reconciler tick shows `users_scanned >= 2` and `catalog_entries == 6`
> with ZERO "skipping catalog file" lines (AC-GATE-1/2).

## Baseline (before this iter)

```
desired_state_summary users_scanned=0 catalog_entries=0 ...
settings_dir /data/openhands/settings does not exist; treating as empty
skipping catalog file dbmcp.yml — missing name or isolation block   (x6 MCPs)
```

Both DEFECT A (wrong settings dir + flat glob) and DEFECT B (stale catalog mirror)
confirmed live.

## Fixes applied this iter

### DEFECT B — stale catalog mirror (no rebuild needed)
- The reconciler reads `/workspace/pockethands/mcp-catalog`, an RO bind-mount from
  `/home/claude/mac-repos-mirror/OpenHandApp/pockethands/mcp-catalog`.
- That mirror is **not a git repo** (PRD §3.3's `git pull` assumption is wrong) — it
  is a plain directory of stale YAMLs (no `isolation:`/`category:`, `marionette.yml`
  missing entirely).
- Fix: synced the 6 authoritative Mac-repo catalog YAMLs
  (`pockethands/mcp-catalog/{dbmcp,sentinel,obsidian,mempalace,playwright,marionette}.yml`,
  each `category: C` + isolation block) into the mirror. Old files backed up to
  `.bak-ac4-20260601/`. RO bind-mount → picked up on the next 60s tick, no restart.

#### Gotcha — macOS AppleDouble sidecars crashed the reconciler
- The first `tar czf` on macOS embedded xattr metadata and extraction produced
  `._*.yml` AppleDouble sidecars (163 bytes, binary, byte `0xa3` at pos 45).
- `_load_catalog_dir` globs `*.yml` (which on the deployed `pathlib` matched the
  `._*.yml` files) and its `except (yaml.YAMLError, OSError)` does **not** catch
  `UnicodeDecodeError`, so the whole tick crashed:
  `reconciler_tick failed: 'utf-8' codec can't decode byte 0xa3 in position 45`.
- Fix: deleted the `._*` sidecars; re-synced overlay code with `COPYFILE_DISABLE=1`.
- Latent backend risk recorded as a tracker FOLLOW-UP (harden `_load_catalog_dir`
  to skip non-UTF8 files instead of crashing the pass).

### DEFECT A — wrong settings dir + flat glob (rebuild + env)
- Deployed the Mac overlay's `per_user_desired_state.py` (nested
  `settings_dir/*/settings.json` discovery, AC-1/AC-2) and
  `background_reconciler.py` (4-rung settings-dir resolver, AC-3) into the WSL build
  tree `patches/v0/openhands/server/mcp_catalog/`.
- Built thin layer `Dockerfile.v33` (`FROM pockethands-openhands:e3d9abf-patches-v32`,
  COPY `mcp_catalog/` to runtime + forensics mirror) → image
  `pockethands-openhands:e3d9abf-patches-v33`.
- Env (`/home/claude/openhands-app.env`, backed up to
  `…env.bak-20260601-pre-ac4`): bumped `POCKETHANDS_IMAGE` v32→v33 and appended
  `OH_USER_SETTINGS_DIR=/.openhands/users` (belt; the 4-rung resolver is braces).
- `systemctl --user restart openhands-app`; app returned HTTP 200.

## PROOF — reconciler tick after deploy (03:34–03:35 host time)

```
per_user_desired_state.py:411 - desired_state_summary \
  users_scanned=2 catalog_entries=6 entries=0 shared_containers=0 \
  skipped_unknown=0 skipped_missing_resources=0
```

- `users_scanned=2` ✅ (real users `github:224364721`, `github:42229769`, each with
  `settings.json`; the `github_42229769` dir without settings.json is correctly skipped).
- `catalog_entries=6` ✅ (all 6 MCPs loaded).
- Zero "skipping catalog file" lines ✅.
- No `settings_dir … does not exist` ✅.
- No `reconciler_tick failed` ✅.
- Log line moved `:368` → `:411`, confirming the new code is the running code.

`entries=0` is expected: no user has opted into any MCP yet, so there is no desired
per-user container. AC-GATE-4/5 (two-user opt-in → two containers) is the separate
AC-5 task.

### Negative-log proof (absence-of-lines audit trail)

The acceptance criterion includes the *absence* of certain log lines, so the exact
queries + raw counts over the post-deploy window (host time, 6-minute window
covering ≥3 ticks) are preserved here:

```
$ journalctl --user -u openhands-app --since '6 min ago' | grep -cE 'skipping catalog file'
0
$ journalctl --user -u openhands-app --since '6 min ago' | grep -cE 'reconciler_tick failed'
0
$ journalctl --user -u openhands-app --since '6 min ago' | grep -cE 'settings_dir .* does not exist'
0
```

Positive proof — three consecutive ticks, all identical:
```
per_user_desired_state.py:411 - desired_state_summary users_scanned=2 catalog_entries=6 entries=0 shared_containers=0 skipped_unknown=0 skipped_missing_resources=0
per_user_desired_state.py:411 - desired_state_summary users_scanned=2 catalog_entries=6 entries=0 shared_containers=0 skipped_unknown=0 skipped_missing_resources=0
per_user_desired_state.py:411 - desired_state_summary users_scanned=2 catalog_entries=6 entries=0 shared_containers=0 skipped_unknown=0 skipped_missing_resources=0
```

### Deferred follow-up (concrete pointer)

The non-UTF8 catalog-loader crash is a latent prod risk independent of AC-4. It is
recorded as the **`FOLLOW-UP (AC-4)`** line in `.ralph/tracker.md`:
harden `_load_catalog_dir` in
`.pockethands-patches/v0/openhands/server/mcp_catalog/per_user_desired_state.py`
so a non-UTF8 / unreadable `*.yml` file is skipped with a warning (bounded, like the
existing per-file skips) instead of raising `UnicodeDecodeError` and failing the
entire tick. Acceptance: add `UnicodeDecodeError`/`ValueError` to the caught
exceptions in the `_load_catalog_dir` read loop + a unit test feeding a non-UTF8
fixture that asserts the other catalog entries still load.

## Sentinel review

`pass_with_warnings` (runId `nbzdv5hyb30rk1487peykdxs`, confidence 0.78, 0 Critical):
1 medium (the deferred `_load_catalog_dir` hardening above — tracked as FOLLOW-UP),
2 low (preserve negative-query evidence — done above; name the follow-up — done above).

## Rollback (if needed)
- Env: restore `…env.bak-20260601-pre-ac4`, `systemctl --user restart openhands-app`
  (reverts to image v32 + drops the new env var).
- Catalog mirror: restore from `.bak-ac4-20260601/` (but the synced YAMLs are the
  authoritative current ones — no reason to revert).
