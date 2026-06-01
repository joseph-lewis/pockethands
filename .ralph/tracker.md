# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] **T-1 — SSH reachability check.** Run the SSH ping: `sshpass -p "$(cat ~/.config/openhandapp/wsl_password)" ssh MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -lc "echo ok"'` If it returns `ok`, proceed. If it fails, raise `user_blocking` with the error and stop.
- [x] **T-2 — Get current live image tag.** SSH into WSL and read the current image tag from the systemd unit file so we know what `-patches-vN` to advance to: `grep pockethands-openhands /home/claude/.config/systemd/user/openhands-app.service | head -1` Record the tag (e.g. `e3d9abf-patches-v38`). The new tag will be `v(N+1)`.
- [ ] **T-3 — Apply env keys + rebuild.** Execute the overlay deploy sequence from `docs/MEMPALACE_AUTOMINE_DEPLOY.md` §5.2 verbatim (using the tag discovered in T-2). Steps: 1. `rsync` the overlay to the WSL build tree (or confirm it's already synced from the runbook flow). 2. `docker build` with the new patch tag. 3. `sed` the systemd unit to the new tag. 4. `systemctl --user daemon-reload && systemctl --user restart openhands-app`. 5. `sleep 15 && systemctl --user is-active openhands-app` — must return `active`.
- [ ] **T-4 — Verify mining is live via host diagnostics.** Call these three host diagnostics in parallel and confirm each: - `journalctl_tail` → look for `per-user mempalace auto-mine task spawned` (or the lifespan startup log from `per_user_mining_loop.py`). - `docker_ps` → `openhands-app` container is running. - `uptime` → host load is normal (not spiking from a crash loop). If the journal doesn't show the mining log yet (it fires after one interval), look for the lifespan mount log instead — that confirms the code is loaded.
- [ ] **T-5 — Sentinel review + docs summary.** Run a Sentinel review of the deploy diff (the env key script change + any build-time changes). Triage findings. Record verdicts. Write a one-paragraph addition to `docs/MEMPALACE_AUTOMINE_DEPLOY.md` under a new `## Deploy outcome` section: date deployed, new image tag, journal evidence.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
