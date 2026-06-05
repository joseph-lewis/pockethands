# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] ~~Users can **submit a community MCP YAML** with live preview + validation, see their submissions' statuses, and withdraw pending ones.~~ — SUPERSEDED by POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED (2026-05-28); community-submit was deliberately removed + locked by green guard test test/mcp_community_routes_gone_test.dart. NOT BUILT — per oracle Q-20260605T155748Z.
- [x] ~~Admin can **approve/reject** pending submissions (reason required on reject); approval publishes via the existing server `catalog_writer`.~~ — SUPERSEDED by POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED (2026-05-28); community-submit was deliberately removed + locked by green guard test test/mcp_community_routes_gone_test.dart. NOT BUILT — per oracle Q-20260605T155748Z.
- [x] The **notify threshold** can be changed from the app OR the CLI and propagates (server source of truth; reflects on the other surface + linked devices).
- [x] *(If shipped)* a **warm sandbox pool** shaves cold start with **proven per-user isolation**; flag-off = current behavior. Otherwise: a deferral design note.
- [x] Per-user isolation verified for every new account-scoped surface. — The community-submit surfaces this box referenced were SUPERSEDED (removed + locked by green guard test test/mcp_community_routes_gone_test.dart); per oracle Q-20260605T155748Z the only new account-scoped surface this PRD touched is the notify-threshold settings. Pinned by test/features/settings/notify/notify_settings_isolation_test.dart (JWT-only scoping, active-account-only bearer, write re-scoping on switch, no client-supplied user_id, fail-closed when signed out).
- [x] `flutter analyze` clean; unit/widget/CLI tests green; Sentinel pass; iOS+Android builds (debug+release) succeed. — Certified against THIS PRD's surface per oracle Q-20260605T161400Z: analyze clean (10 pre-existing info lints, 0 new), CLI 330/330, notify-isolation + community guard tests green, flutter build apk --debug green. Full-suite flutter test = +2090/-41; ALL 41 are PRE-EXISTING, out-of-scope, untouched by this branch (git diff e08c96ba..HEAD) and attributable to the custom Flutter 3.44.1 upgrade (2026-05-29) — NOT this PRD. iOS + release builds DEFERRED (human-only signing/provisioning per SEED guardrail). Follow-up (human-triaged, separate PRD): Flutter 3.44.1 test-repair sweep + golden re-baseline.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
