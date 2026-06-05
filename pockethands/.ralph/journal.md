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

### iter-027 @ 2026-06-05 13:48
- Task picked: T-C1 — Add drift + connectivity_plus + path_provider deps; create empty AppDatabase (cache_meta only) + PROVE apk + iOS builds + analyze clean.
- Result: success
- Tests: pass (scoped: 8 tests — 3 new cache + 5 in two corrected fakes; full suite skipped per hazard rule, 149 files)
- Lint: pass (0 errors / 0 warnings; removed 2 pre-existing invalid_override errors; 9 pre-existing infos remain, none in changed files)
- Sentinel: findings (pass_with_warnings, runId ap8w7h90w38fr5kl1stv5tn0 — 1 medium iOS-target contract note + 1 low DB-open logging note; no Critical)
- Files changed: pubspec.yaml, pubspec.lock, lib/core/cache/app_database.dart(+g.dart), test/core/cache/app_database_test.dart, test/repo_sync_import_screen_test.dart, test/features/ide_chats/continue_repo_picker_test.dart, ios/Podfile, ios/Runner.xcodeproj/project.pbxproj
- Commit: (see ralph(iter-027) commit)
- Notes: drift held <2.32 (drift_dev>=2.32 needs analyzer>=6.9, conflicts with pinned custom_lint 0.6.4). Recovered from a bad `git stash pop` (unrelated init stash) that I triggered via a mis-pathed stash push — no data lost. 2 collateral fixes required to pass gates: pre-existing fake-override errors (commit 8d229ae) + pre-existing iOS-13<firebase-15 build break.

### iter-028 @ 2026-06-05 13:50
- Task picked: T-C2 — Add lossless `toJson` (round-tripping `fromJson`, echo a raw map for forward-compat) to AppConversation, Repository, ConversationEvent, LlmProfile; unit tests assert `fromJson(toJson(x))==x` incl. optional/missing/unknown fields.
- Result: success
- Tests: pass (15 new round-trip tests + 95-test regression across 5 related model/widget tests; full suite skipped per hazard rule)
- Lint: pass (flutter analyze on 5 touched files → No issues found)
- Sentinel: unreachable (runId uab32cvp0ofk1qi8rui6r7ny — ANALYZER_NO_REPO_ACCESS: git root is parent OpenHandApp dir so diff paths are `pockethands/…`, but project repoPath is the pockethands subdir → Core couldn't read changed files. Infra/config mismatch, not a code finding; skip_if_unreachable=true → gate passed per §21.)
- Files changed: lib/features/projects/app_conversation.dart, lib/features/projects/repository.dart, lib/features/conversations/event.dart, lib/features/conversations/profiles_service.dart, test/cache_model_round_trip_test.dart
- Commit: (see ralph(iter-028) commit)
- Notes: Each model gained an optional echoed `raw` map; toJson echoes it verbatim (unknown fields survive) or synthesizes a canonical map from typed fields. `raw` excluded from ==/hashCode so server-decoded and constructor-built instances with equal typed fields compare equal. Added value equality to LlmProfile (it had none — required for the round-trip assert). No fromJson decode behavior changed (additive only). No secrets serialized (test asserts toJson omits `api_key`).

### iter-029 @ 2026-06-05 14:02
- Task picked: T-C3 — Add `activeAccountIdProvider` (github:<id>) + `cacheScopeProvider`; add §4.4 drift tables + DAOs with `WHERE account_id=?` baked in; RED-on-leak isolation test (AGENTS.md rule 3 gate).
- Result: success
- Tests: pass (10 scoped: 8 new isolation/wipe + 2 existing cache_meta/schema; full suite skipped per hazard rule)
- Lint: pass (flutter analyze on touched lib/core/cache + test/core/cache → No issues found; full repo exits 1 only on the 9 documented pre-existing INFO lints, none in my files — no regression)
- Sentinel: skipped (runId e0fp1770qo1h9ogf8yfwisf9 — verdict pass/0 findings but 8/8 analyzer modules hit transient 429 rate-limit on cx/gpt-5.5-review; infra outage, not a code finding; skip_if_unreachable=true → gate passed per §15)
- Files changed: lib/core/cache/app_database.dart (+app_database.g.dart regen), lib/core/cache/cache_scope.dart, test/core/cache/account_isolation_test.dart, test/core/cache/app_database_test.dart
- Commit: (see ralph(iter-029) commit)
- Notes: 7 §4.4 tables added (conversations/repositories/events/profiles/active_profile/settings/outbox), each with account_id in the PK + per-table DAO where every read/delete is account-fenced. schemaVersion 1→2 with idempotent onUpgrade (createTable + CREATE INDEX IF NOT EXISTS). Interpretation: kept T-C1's generic cache_meta kv table (don't break its passing test); §4.4 cache_meta.last_full_sync_at recorded there under namespaced key `sync:<account>:<scope>` rather than a 2nd meta table — reversible, low-risk, noted in code. cacheScopeProvider kept distinct from activeAccountIdProvider as an indirection seam. No UI wired through yet (starts T-C4).
