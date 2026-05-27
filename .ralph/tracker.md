# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] T-LE-S0. Recon: read the live overlay files (`linked_providers.py`, `gitlab_oauth.py`, `github_oauth_user_auth.py`, `provider_token_store.py`, `oauth_state_store.py`) end-to-end. Read `~/.openhands/users/joseph-lewis-fixture/` shape on WSL via host-diagnostics. Produce `docs/test-reports/<date>-login-with-either-recon.md` summarizing: (a) exact `_mint_jwt` signature today, (b) the `state_cookie.py` API surface, (c) the upstream `get_user_id()` resolution path, (d) any path-construction code that uses `auth_provider*` claims (there should be ZERO — confirm). NO production edits this iter.
- [x] T-LE-S1. Add `.pockethands-patches/v0/tests/auth_aliases/__init__.py` + `conftest.py` with a `fake_users_root` fixture (tmpdir of `~/.openhands/users/` shape). Pattern-mirror the existing `tests/gitlab_oauth/conftest.py`. ONE commit.
- [x] T-LE-S2. Add a stub `identity_aliases.py` (just the public API surface — `resolve_canonical(candidate_id) -> str`, `lookup(id) -> Optional[AliasRow]`, `link(provider_id, canonical) -> None`, `unlink(provider_id) -> None`, `all_for_canonical(canonical) -> list[AliasRow]`) with `raise NotImplementedError` bodies. Plus the dataclass `AliasRow`. ONE commit.
- [x] T-LE-S3. Implement `IdentityAliasStore` class wrapping a JSON file. Constructor takes `path: Path` (so tests can pass a tmpdir). `_load()` reads with `LOCK_SH`. `_save()` writes with `LOCK_EX`, including the backup rotation (§2.4). All five public methods backed by the in-memory dict + persistence. ONE commit.
- [x] T-LE-S4. Add `test_identity_alias_store.py` covering: empty-file initialization, lookup of missing key returns None, link writes the row, unlink removes the row, all_for_canonical returns multiple rows, backup file is created on each write. ONE commit.
- [x] T-LE-S5. Add `test_identity_alias_concurrent.py` using two threads to write to the same store concurrently — assert no row is lost, both rows present. ONE commit.
- [x] T-LE-S6. Add `test_identity_alias_corruption.py`: write a malformed JSON file, assert `IdentityAliasStore.lookup()` raises `IdentityAliasCorruptedError` (not silent empty). ONE commit.
- [x] T-LE-S7. Add `resolve_canonical(candidate_id)` module-level helper that constructs the singleton store from `~/.openhands/identity_aliases.json` and calls `store.lookup(candidate_id)` returning canonical (or candidate itself if not aliased). Lazy-singleton pattern. ONE commit.
- [x] T-LE-S8. Modify `_mint_jwt(numeric_id, login)` in `github_oauth_user_auth.py` to `_mint_jwt(canonical_user_id: str, login: str, auth_provider: str, auth_provider_id: str)`. The `sub` claim becomes `canonical_user_id` (verbatim, not `f"github:{}"`). Add `auth_provider` + `auth_provider_id` claims to the payload. Update ALL existing callers to pass the new signature with `canonical_user_id = f"github:{numeric_id}"` and `auth_provider="github"`, `auth_provider_id=f"github:{numeric_id}"` (i.e. no behaviour change yet — just plumbing). ONE commit.
- [x] T-LE-S9. Add the alias lookup step to the GitHub OAuth callback: after resolving numeric_id, call `identity_aliases.resolve_canonical(f"github:{numeric_id}")`, pass the result as `canonical_user_id` to `_mint_jwt`. Add unit test `test_github_callback_with_alias.py`: stub the store with alias `github:N → gitlab:M`, hit the callback, assert minted JWT `sub == "gitlab:M"`. ONE commit.
- [x] T-LE-S10. Add `/auth/gitlab/login` + `/auth/gitlab/login/callback` to `gitlab_oauth.py`, mirroring the GitHub login/callback structure. Re-use `oauth_state_store` with `kind="gitlab_login"`. Scope: `read_user` only. Mint JWT identically (canonical-aware). ONE commit.
- [x] T-LE-S11. Add `test_gitlab_login_first_signin.py`: with NO alias row and NO existing `~/.openhands/users/gitlab:N/`, callback creates the user dir and mints JWT `sub: "gitlab:N"`. ONE commit.
- [x] T-LE-S12. Add `test_gitlab_login_aliased.py`: with alias `gitlab:N → github:M`, callback mints JWT `sub: "github:M"`, does NOT create `~/.openhands/users/gitlab:N/`. ONE commit.
- [x] T-LE-S13. Add `test_login_dangling_alias.py`: with alias `gitlab:N → github:99999` but NO `~/.openhands/users/github:99999/`, callback returns 500 with `error: identity_alias_dangling`. NEVER falls through to creating a new user as `gitlab:N`. ONE commit.
- [x] T-LE-S14. Add `test_login_corrupted_aliases.py`: alias file is malformed, callback returns 503. ONE commit.
- [x] T-LE-S15. Modify `/auth/gitlab/link/callback` to perform the orphan-conflict check BEFORE writing the alias row + provider_tokens (§2.3 LINK PATH step 3c). If conflict → 302 with `?link=conflict&conflict_id=<id>` AND write `~/.openhands/users/<canonical>/pending_merges.json`. ONE commit.
- [x] T-LE-S16. Modify the same callback's no-conflict path: write the alias row via `identity_aliases.link(gitlab:<id>, canonical)` atomically with the provider_tokens write. ONE commit.
- [x] T-LE-S17. Add `github_link.py` (new file) mirroring `gitlab_oauth.py`'s link/start + link/callback for the symmetric "GitLab-primary user links GitHub" case. Same conflict-detection logic. Same `oauth_state_store` with `kind="github_link"`. ONE commit.
- [ ] T-LE-S18. Add `test_link_conflict_detection.py` covering the orphan-conflict 302 path for both GitLab→GitHub and GitHub→GitLab link directions. ONE commit.
- [ ] T-LE-S19. Add `test_link_no_conflict.py` covering the happy path: link succeeds, alias row written, tokens stored. ONE commit.
- [ ] T-LE-S20. **ISOLATION GATE (AGENTS.md rule 3).** Implement `test_isolation_aliases.py` (the full AC-11 suite, all five assertions). This test runs FIRST in the next 3 iters' test gates so any future change that breaks isolation is caught immediately. ONE commit.
- [ ] T-LE-S21. Implement `POST /api/v1/auth/linked-providers/merge` with `strategy=abandon_orphan` (the simpler of the two strategies). §4.1 rules. ONE commit.
- [ ] T-LE-S22. Add `test_merge_abandon.py`: orphan dir is renamed to `.orphan-<ts>/`, alias row is written, provider_tokens for the orphan's provider are stored on canonical. ONE commit.
- [ ] T-LE-S23. Implement `strategy=migrate_into_current` per §4.1. Each migration step (chats, settings, profiles, rules, mcps, notifications) is a helper function so tests can hit them individually. ONE commit (or 2-3 if size demands).
- [ ] T-LE-S24. Add `test_merge_migrate.py` covering chat copy + name collision + settings diff-merge + profile collision suffix + rules union. ONE commit.
- [ ] T-LE-S25. Add `test_merge_orphan_recently_active.py`: simulate the orphan signing in within last 5 minutes, assert 409. ONE commit.
- [ ] T-LE-S26. Add merge_audit.jsonl writer (§4.3). Append-only, file-locked, never read by running code. Unit test asserts the row is present and well-formed. ONE commit.
- [ ] T-LE-S27. Implement `DELETE /api/v1/auth/linked-providers/github` symmetric to the existing `DELETE /gitlab`. Refuse (400) per §1.3 when GitHub is primary AND no other linked provider exists. ONE commit.
- [ ] T-LE-S28. Add `test_delete_github_primary_only_refuses.py` + `test_delete_github_secondary_succeeds.py`. ONE commit.
- [ ] T-LE-S29. Implement `GET /api/v1/auth/whoami` returning canonical, primary_provider, auth_provider (this session), linked_providers list. Re-uses linked_providers.py's existing list machinery. ONE commit.
- [ ] T-LE-S30. Add `test_whoami.py` covering: GitHub-primary user with linked GitLab, GitLab-primary user with linked GitHub, primary-only user (no linked secondary). ONE commit.
- [ ] T-LE-F1. Modify `welcome_step.dart` + `github_signin_step.dart` (or rename to `provider_signin_step.dart`) to render BOTH provider buttons. Read `available_providers` from `/api/v1/web-client/config`. Hide buttons for unconfigured providers. ONE commit.
- [ ] T-LE-F2. Add `onboarding_controller.signInWithGitLab()` mirroring `signInWithGitHub()`. Same `flutter_web_auth_2` invocation, different URL. ONE commit.
- [ ] T-LE-F3. Update onboarding subtitle + hint copy per §5.4. Widget test asserts both buttons + hint paragraph present. ONE commit.
- [ ] T-LE-F4. Modify `linked_providers_screen.dart` to render BOTH providers symmetrically. Primary marker. Unlink-disabled-with-tooltip when primary AND no other linked. Widget test for each case. ONE commit.
- [ ] T-LE-F5. Add `merge_dialog.dart` widget rendering the three-button conflict UI (Keep current / Migrate / Cancel). Routes each choice to `/merge` with the right strategy. Widget test asserts the API call. ONE commit.
- [ ] T-LE-F6. Wire merge dialog into the post-link-callback flow: after `flutter_web_auth_2` returns the redirect with `link=conflict`, parse `conflict_id` from the URL, show the dialog. ONE commit.
- [ ] T-LE-F7. Add `whoami_service.dart` + provider. Wire `/api/v1/auth/whoami` into a `WhoamiState`. Use it in linked_providers screen to determine primary_provider rather than parsing the JWT client-side. ONE commit.
- [ ] T-LE-F8. Boot-time `whoami` check (combines with `POCKETHANDS_FIRST_RUN_AND_DISCOVERY.md`'s logic if that PRD has shipped — Ralph checks during T-LE-S0 recon; if it has, this task is a no-op verification, otherwise it implements the check). ONE commit.
- [ ] T-LE-P1. Run `flutter analyze` repo-wide. Zero new warnings on touched files. ONE commit.
- [ ] T-LE-P2. Update `.pockethands-patches/v0/openhands/server/auth/README.md` documenting: identity_aliases.json shape, the canonical+auth_provider model, the merge audit log, the isolation invariants. ONE commit.
- [ ] T-LE-P3. Add `## 2026-XX-XX — Login with either GitHub or GitLab` entry to `docs/CHANGELOG.md` with user-facing bullets. ONE commit.
- [ ] T-LE-P4. Write `docs/test-reports/<date>-login-with-either-joseph-smoke-script.md` — Joseph's manual smoke checklist (curl whoami, sign-in via each provider, link the other, merge orphan, unlink secondary). Mark `[DEFERRED — Joseph runs E2E]`. Ralph does NOT execute. ONE commit.
- [ ] T-LE-P5. UX audit pass per §3.UX of `POCKETHANDS_NAV_OVERHAUL.md` on all touched Flutter screens. Cheap fixes inline. Expensive → `docs/follow_ups.md`. ONE commit.
- [ ] T-LE-X1. Closing Sentinel review of the full PRD-scoped diff (`git diff <base>..HEAD` for the NAV-style file whitelist in §5). Address criticals; dismiss FPs with reason; record any record_feedback. Document runId + verdict in the final commit. ONE commit.
- [ ] T-LE-X2. Verify §8 DoD items one-by-one; write `docs/POCKETHANDS_AUTH_LOGIN_WITH_EITHER_DONE.md` citing commit hashes. Final commit message includes `[POCKETHANDS_AUTH_LOGIN_WITH_EITHER] done — N tasks across Phase 0–8`.
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
