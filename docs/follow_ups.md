# Follow-ups

Deferred work spotted while executing PRDs. Append-only. Each entry says what
was observed, why it didn't fit the PRD that found it, and what a future task
would need to do.

---

## POCKETHANDS_NAV_OVERHAUL

### T-NV-S3 — orphaned-route probe: the three PRD-named screens do not exist

**Observed (2026-05-27, iter-013).** T-NV-S3 (and AC-7 / AC-13) instruct Ralph
to probe and wire "the orphaned routes W3/W4/W6 (`notification_history_screen`,
`oauth_logs_screen`, `secret_metadata_screen`)" into Settings hub → Diagnostics.
A full `find` / `grep` of `pockethands/lib/` shows **none of those three files
or classes exist anywhere** (no `NotificationHistory*`, `OauthLogs*`, or
`SecretMetadata*` symbol; no `notifications/`, `auth_diagnostics/`, or
`secrets/` feature dir). They are also absent from the QA report that the PRD
cites as the source of W3/W4/W6
(`docs/test-reports/2026-05-27-pockethands-e2e-mac-report.md`).

**What W3/W4/W6 actually are** (per that QA report §5 — the cited source):
- **W3** — Active Runs (`/active`, `ActiveRunsScreen`). Route registered at
  `lib/app.dart:162`, no in-app caller. Fully implemented (505 lines — NOT a
  skeleton).
- **W4** — System Prompt (`/settings/system-prompt`), Rules — Global
  (`/settings/rules`), MCP — Global (`/settings/mcp`). All registered, no
  callers.
- **W6** — Server / Appearance (`/settings/server`, `ServerSettingsScreen`).
  Registered, no caller.

**What iter-013 did.** W4 and W6 were already wired into the hub by T-NV-H1
(iter-007): System Prompt / Rules — Global / MCP — Global live under
**AI & Agents**; Server & Appearance lives under **Diagnostics**. The only
still-orphaned, real route was **Active Runs (W3)**, so iter-013 wired it into
the **Diagnostics** section of `SettingsHubScreen` (one `_SettingsRow` pushing
`ActiveRunsScreen.routeName`). No skeleton found — Active Runs is fully
implemented and already covered by `test/active_runs_screen_test.dart`, so no
incomplete-screen follow-up is owed for it.

**Why not fixed/created here.** The PRD adds "exactly ONE new screen"
(`SettingsHubScreen`) and forbids new screens otherwise (PRD §2 "Out of scope").
The three PRD-named screens were never built, so there is nothing to probe or
wire; creating them would be out of scope. The file names in T-NV-S3 / AC-7 /
AC-13 appear to be a drafting error (they contradict the QA report the same PRD
cites). Proceeded with the substantive intent — making the real orphaned routes
reachable — per the loop's "proceed with the reasonable, reversible default
guess and document it" guidance.

**Suggested future work (if these features are actually wanted).** Decide
whether a Notification History screen, an OAuth Logs / auth-diagnostics screen,
and a Secret Metadata screen should exist. If yes, spec each as its own task
(screen + route registration + Settings hub Diagnostics row + widget test).
That is a feature addition, not navigation cleanup, so it belongs in a new PRD.
