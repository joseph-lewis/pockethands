# T17 — MemPalace auto-mine staleness (investigation)

## ### Needs server: re-enable mempalace auto-mine

The Knowledge Store Health screen surfaces MemPalace as **stale** ("not mined
~2 days") for this account. The client side of T17 (moving the Memory switch
into Knowledge Store Health) is shipped; the *freshness* problem is server-side
and needs a host check + a redeploy/relaunch — so it is documented here and NOT
blocking the loop (PocketHands guardrail: "server changes are overlays needing a
redeploy — note + keep going").

### Signal

- `GET /knowledge-health` returns the MemPalace block with `age_hours` /
  `last_mine_age_hours` in the 36–168 h (yellow) band — the `_classifyMempalace`
  ladder in `knowledge_health_screen.dart` renders it as `stale`.
- This is a *freshness* signal, not a schema problem: `schema_detected` is
  `chroma`/`legacy` (a real DB exists), so the per-user auto-mine lifecycle has
  simply not run recently rather than the DB being missing/unreadable.

### What to check on the host (human/diagnostic, not Ralph-runnable here)

The unattended loop has no shell on the WSL/host box, so these are a runbook:

1. **Is the per-user auto-mine job alive?** Look for the mempalace mine
   cron/idle hook:
   - `systemctl --user status 'mempalace-mine*'` (or the launchd plist on Mac),
   - `crontab -l | grep -i mempalace`,
   - host-diagnostics `journalctl_tail` for the `mempalace` mine unit — confirm
     the last successful run timestamp and any error lines.
2. **Did the idle-trigger stop firing?** The auto-mine is gated on an idle hook;
   if the host was busy / asleep / the hook was disabled during a prior deploy,
   no mine runs and `age_hours` climbs. Check the hook's enable flag and last
   fire time.
3. **Per-user isolation (AGENTS.md §3):** any re-enabled mine MUST key strictly
   on each user's OWN mempalace data dir / settings file — never a cross-user
   sweep. Confirm the unit's working dir resolves per-user.

### Fix (when prioritised)

Re-enable / restart the per-user mempalace auto-mine unit and confirm a fresh
mine drops `age_hours` back under 36 h (green). If the unit was removed by a
deploy, restore it as a versioned overlay under
`.pockethands-patches/v0/...` and redeploy. This requires host access + a
relaunch, so it is deferred to the human/deploy session.

### Manual one-liner to close this note

After the host fix, re-open **Settings → Knowledge Store Health**, tap
**Refresh**, and confirm the MemPalace chip reads **fresh** (green) with a
recent "last mine" relative time.
