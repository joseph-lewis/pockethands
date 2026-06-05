# Ralph Journal — Per-Iteration Log

> Each iteration appends a SHORT block here. Used to spot patterns across many iterations.
> Keep entries terse — full logs live in `.ralph/iterations/iter-NNN/`.

## Entry format

```
### iter-NNN @ YYYY-MM-DD HH:MM
- Task picked: <tracker line>
- Result: success | partial | failed
- Tests: pass | fail | skipped
- Lint: pass | fail | skipped
- Sentinel: pass | findings | unreachable | skipped
- Files changed: file1.dart, file2.dart
- Commit: <sha or "none">
- Notes: <one line, optional>
```

### iter-027 @ 2026-06-05 17:44
- Task picked: Tier config + entitlement store; everyone defaults Free. (PRD §4 T-C1)
- Result: success
- Tests: pass (83 billing tests via .venv-ralph: 47 pre-existing unchanged + 36 new — config-numbers lock, CRUD round-trip, default-Free-no-row, Pro→past_due transition keeps created_at+stripe ids, per-user isolation, delete reverts, ValueError on bad tier/status)
- Lint: pass (flutter analyze "No issues found"; ruff clean on all 5 new files)
- Sentinel: skipped (infra) — ANALYZER_NO_REPO_ACCESS run vp9szjt8oqdpi30xcxok326n: Core's registered repoPath is the nested pockethands/ dir, can't read parent .pockethands-patches overlay (not bind-mounted); not a code finding → skip_if_unreachable=true → gate passed
- Files changed: .pockethands-patches/v0/openhands/server/billing/tiers.py, tier_models.py, tier_store.py, tests/billing/test_tiers_config.py, tests/billing/test_tier_store.py
- Commit: <pending>
- Notes: Server overlay lives in PARENT OpenHandApp repo (one git repo tracks both pockethands/ Flutter + .pockethands-patches/ server overlay; no nested .git). NEW per-user tier subsystem, fully additive — existing per-feature models.UserEntitlement/storage (community-MCP gate, §9 PRD) untouched. tiers.py = §0 source-of-truth (Free/Pro/Power/Team + Status active/past_due/canceled, DEFAULT_TIER=FREE). UserTier table keyed by user_safe_id (github:<id>) cols tier/status/current_period_end/stripe_customer_id/stripe_subscription_id. Default-Free synthesized (no row written for default). tier_store reuses storage.py engine cache (same sqlite file; user_tier table lazy-created) so shared tmp_db_path fixture covers it.
