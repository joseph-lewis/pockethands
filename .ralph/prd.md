---
tags: [project-doc, openhandapp, mempalace, deploy, prd]
date: 2026-06-01
status: planned
---
# MemPalace Per-User Auto-Mine — Deploy & Verify

## Summary

The `per_user_mining_loop.py` overlay and its lifespan wiring in `app.py` were
built and tested by the previous PRD (MEMPALACE_AUTOMINE_LIFECYCLE_WIRING). The
env keys are already in the overlay script. The **live WSL rebuild + restart was
deferred** because the guardrail for unattended deploys wasn't in place yet. It is
now. This PRD's entire job is to deploy and verify.

**All three unattended deploy preconditions from guardrails.md are met:**
1. WSL reachable — ssh ping passes (same host used in every previous deploy).
2. Overlay tests green — 17/17 shipped in the previous PRD, `flutter analyze` clean.
3. Non-destructive — adds a background task + 2 env keys; zero schema changes,
   zero user-data mutations, zero auth changes.

**Ralph MUST run the deploy itself per the guardrails.md STANDING RULE.**
Do NOT mark any task `[DEFERRED — needs human deploy]`. The preconditions
are pre-cleared. If the SSH ping fails, raise a `user_blocking` question;
otherwise deploy and verify.

---

## §0 — Key paths

- Deploy runbook: `POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5 (authoritative build flow)
- Detailed step-by-step (verbatim commands): `docs/MEMPALACE_AUTOMINE_DEPLOY.md`
- Env key script: `.pockethands-patches/v0/server/scripts/apply_knowledge_health_env.sh`
- Post-deploy verification checklist: `docs/MEMPALACE_AUTOMINE_POSTDEPLOY_VERIFICATION.md`
- SSH credentials: `~/.config/openhandapp/wsl_password` (never echo, pipe only)

---

## §1 — Tasks

<!-- TASKS_START -->
- [ ] **T-1 — SSH reachability check.** Run the SSH ping:
  `sshpass -p "$(cat ~/.config/openhandapp/wsl_password)" ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "echo ok"'`
  If it returns `ok`, proceed. If it fails, raise `user_blocking` with the error and stop.

- [ ] **T-2 — Get current live image tag.** SSH into WSL and read the current image
  tag from the systemd unit file so we know what `-patches-vN` to advance to:
  `grep pockethands-openhands /home/claude/.config/systemd/user/openhands-app.service | head -1`
  Record the tag (e.g. `e3d9abf-patches-v38`). The new tag will be `v(N+1)`.

- [ ] **T-3 — Apply env keys + rebuild.** Execute the overlay deploy sequence from
  `docs/MEMPALACE_AUTOMINE_DEPLOY.md` §5.2 verbatim (using the tag discovered in T-2).
  Steps:
  1. `rsync` the overlay to the WSL build tree (or confirm it's already synced from the runbook flow).
  2. `docker build` with the new patch tag.
  3. `sed` the systemd unit to the new tag.
  4. `systemctl --user daemon-reload && systemctl --user restart openhands-app`.
  5. `sleep 15 && systemctl --user is-active openhands-app` — must return `active`.

- [ ] **T-4 — Verify mining is live via host diagnostics.**
  Call these three host diagnostics in parallel and confirm each:
  - `journalctl_tail` → look for `per-user mempalace auto-mine task spawned` (or
    the lifespan startup log from `per_user_mining_loop.py`).
  - `docker_ps` → `openhands-app` container is running.
  - `uptime` → host load is normal (not spiking from a crash loop).
  If the journal doesn't show the mining log yet (it fires after one interval),
  look for the lifespan mount log instead — that confirms the code is loaded.

- [ ] **T-5 — Sentinel review + docs summary.**
  Run a Sentinel review of the deploy diff (the env key script change + any
  build-time changes). Triage findings. Record verdicts.
  Write a one-paragraph addition to `docs/MEMPALACE_AUTOMINE_DEPLOY.md` under
  a new `## Deploy outcome` section: date deployed, new image tag, journal evidence.
<!-- TASKS_END -->

---

## Acceptance criteria

- **AC-1** — `openhands-app` systemd unit is `active` on the new patch tag after deploy.
- **AC-2** — `journalctl_tail` contains evidence the automine lifespan started (startup
  log or first tick log).
- **AC-3** — `OH_MEMPALACE_AUTOMINE_ENABLED=1` is present in the live env file on WSL.
- **AC-4** — No regression: `docker_ps` shows the same set of containers as before
  (no containers unexpectedly stopped).
- **AC-5** — Deploy outcome documented in `docs/MEMPALACE_AUTOMINE_DEPLOY.md`.

---

## When all boxes are checked

Ralph commits, writes the `/docs` summary update, and the loop self-advances to
the next PRD in the queue (GoCode Notify MCP).
