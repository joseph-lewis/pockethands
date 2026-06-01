# MemPalace Per-User Auto-Mine — Deploy Runbook (PRD §5)

> Source PRD: `POCKETHANDS_MEMPALACE_AUTOMINE_LIFECYCLE_WIRING` (`.ralph/prd.md`).
> Tracker: **AC-8**. Authoritative build flow: `POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5.
>
> This document captures PRD §5's rebuild + deploy steps **verbatim** so a human (or a
> later attended Ralph run with the WSL host reachable) can execute the deploy. The
> code wiring (`_per_user_mining_lifespan` in `app.py`, `per_user_mining_loop.py`, and
> tests) and the env-key script edit (§5.1) have already landed in the overlay. The
> **live WSL rebuild + restart (§5.2/§5.3) is `[DEFERRED — needs human deploy]`** — see
> the deploy-decision note at the bottom.

---

## §5.1 — Add the enable + tuning env keys  ✅ DONE (in overlay)

`.pockethands-patches/v0/server/scripts/apply_knowledge_health_env.sh` now appends
(idempotently, same style as the existing 4 health keys):

```bash
OH_MEMPALACE_AUTOMINE_ENABLED=1
OH_MEMPALACE_MINE_INTERVAL_SECONDS=3600
# OH_MEMPALACE_MINE_COMMAND=...        # optional: lock-aware in-container invocation
# OH_MEMPALACE_STALE_AFTER_HOURS=...   # optional override of the staleness gate
```

The two active keys are written via `ensure_key` (idempotent; an operator override
already present is left untouched). The two commented optionals are documented in the
script header — set them by hand on the env file only if you want to override the
in-container mine command or the staleness threshold.

To apply the env keys on the WSL host (run from the Mac, with the AGENTS.md ssh
credentials in place at `~/.config/openhandapp/wsl_password`):

```bash
.pockethands-patches/v0/server/scripts/apply_knowledge_health_env.sh
```

This appends only the keys not already present and never prints the env file contents.

---

## §5.2 — Rebuild + restart (per runbook §2.5)  ⏸️ DEFERRED — needs human deploy

Run on WSL as `claude` (verbatim from `POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5):

```bash
cd /home/claude/openhands-build/current/openhands-upstream/.pockethands-patches/v0/

# After writing files into v0/openhands/server/auth/, v0/openhands/app_server/settings/, etc.,
# verify the tree mirrors what's under /app/openhands/ in the image:
find openhands -type f -name '*.py' | sort
# Each file path here will replace the corresponding /app/openhands/<same-path>.py at build.

# Rebuild
cd /home/claude/openhands-build/current/openhands-upstream
docker build \
    -f Dockerfile.pockethands \
    --build-arg UPSTREAM_IMAGE=upstream-openhands:e3d9abf \
    --build-arg OPENHANDS_BUILD_VERSION=e3d9abf-patches-v1 \
    -t pockethands-openhands:e3d9abf-patches-v1 \
    .

# Bump the systemd unit to use the new image tag
sed -i 's|pockethands-openhands:e3d9abf|pockethands-openhands:e3d9abf-patches-v1|g' \
    /home/claude/.config/systemd/user/openhands-app.service
systemctl --user daemon-reload

# Restart and verify
systemctl --user restart openhands-app
sleep 15
systemctl --user is-active openhands-app
journalctl --user -u openhands-app -n 30 --no-pager
```

> Do NOT improvise docker build args. The exact tag bump above is the runbook's; if the
> live unit is already on a `-patches-vN` tag, advance to `-patches-v(N+1)` consistently
> in BOTH the `docker build -t` and the `sed` substitution.

---

## §5.3 — Verify mining is live (read-only host diagnostics)  ⏸️ DEFERRED (run after §5.2)

- `journalctl --user -u openhands-app` → expect `per-user mempalace auto-mine task spawned`.
- `docker logs oh-mcp-mempalace-<safe_id>` → expect a mine run after one interval (3600s).
- Knowledge Store Health card in the app → MemPalace age drops from 120h+ to fresh
  after the first successful tick.

---

## §5.4 — Unattended deploy preconditions (§0 rule 7)

Ralph MAY run §5.2 unattended ONLY if **all** hold:

- **(a)** the WSL host is reachable via the sshpass wrapper, AND
- **(b)** the overlay tests are green, AND
- **(c)** no destructive migration is implied (this change adds a background task + 2 env
  keys — non-destructive ✅).

If any precondition is unmet, STOP at §5.1 (env keys added) and leave §5.2/§5.3 as
`[DEFERRED — needs human deploy]` with the exact commands above ready to paste.

---

## Deploy-decision note (AC-8, 2026-06-01)

**Status: §5.1 DONE (env keys added to the overlay script); §5.2/§5.3 DEFERRED — needs human deploy.**

The live WSL rebuild + production server restart was deliberately **not** executed by
this unattended Ralph iteration:

- Precondition **(c)** is satisfied (non-destructive — only a background task + 2 env keys).
- Precondition **(a)** (WSL host reachability) was not probed: initiating a production
  Docker image rebuild and a live `systemctl restart openhands-app` against the user's
  running server is an outward-facing, hard-to-reverse action that should be human-gated
  rather than fired off in an overnight loop. A failed build/restart would take the live
  server down (the runbook itself warns "If the build fails or the service won't start…").
- Precondition **(b)** (overlay tests green) cannot be fully verified via the loop's
  configured no-op test gate; the authoritative pytest runs in the WSL build context.

Per PRD §0 rule 7 ("Production deploy is OPTIONAL/deferred-to-human") and §5.4, the
deploy is left as a clearly-scoped follow-up. **To execute:** run the `§5.1` command to
sync env keys, then the `§5.2` block on WSL, then verify with `§5.3`.

---

## Deploy outcome

**Deployed 2026-06-01** to `MVRAdmin@100.74.102.102 → WSL Ubuntu-24.04 (user `claude`)`,
advancing the live image from `pockethands-openhands:e3d9abf-patches-v38` to
**`pockethands-openhands:e3d9abf-patches-v39`** (the prior `DEFERRED — needs human deploy`
note above is now superseded — this PRD's pre-cleared unattended-deploy guardrail authorized
Ralph to run the rebuild + restart itself). The v39 overlay is a surgical, automine-ONLY slice:
it adds only the `OH_MEMPALACE_AUTOMINE_ENABLED`-gated `_per_user_mining_lifespan` block to
`app.py` plus the two new modules (`settings_paths.py`, `per_user_mining_loop.py`), boot-smoke-
tested in throwaway containers before live cutover, with the env keys
`OH_MEMPALACE_AUTOMINE_ENABLED=1` / `OH_MEMPALACE_MINE_INTERVAL_SECONDS=3600` applied to the live
env file and passed through via two `-e` lines in the systemd drop-in. **Journal evidence
(2026-06-01 16:23:55, v39 restart):** `app.py:133 - per-user mempalace auto-mine task spawned
(name=oh-per-user-mempalace-automine)` → `per_user_mining_loop.py:304 - loop starting
interval=3600.0s` → `:311 - tick complete: 0 mine attempt(s)`; `docker ps` shows `openhands-app`
`Up` on the v39 tag with all `oh-mcp-*` sidecars healthy; `systemctl --user is-active
openhands-app` → `active` (AC-1..AC-4 all PASS). **Sentinel review** (runId
`etiutjupc253wbowzf34gsme`, verdict `pass_with_warnings`, 0 Critical): 3 medium findings — two
flag that the detached auto-mine asyncio task has no done-callback/liveness signal so a later
task death wouldn't trip `is-active` (pre-existing in the verbatim overlay block; recommended for
a future hardening PRD, not a v39 regression); the third (interval env var "not visibly used")
is a false positive resolved by the source — `DEFAULT_MINE_INTERVAL_SECONDS =
_default_mine_interval_seconds()` reads `OH_MEMPALACE_MINE_INTERVAL_SECONDS` at module load, and
the live `interval=3600.0s` journal line confirms the configured value flows through.
