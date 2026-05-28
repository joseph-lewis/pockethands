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

### iter-001 @ 2026-05-28 09:39
- Task picked: T-LE-S0. Recon — read overlay auth files, produce login-with-either recon doc
- Result: success
- Tests: pass (no test cmd configured — exit 0)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId mm7egcr57llv3l2uk5fq3g2s, verdict=pass, 0 findings)
- Files changed: docs/test-reports/2026-05-28-login-with-either-recon.md
- Commit: (see below)
- Notes: Read-only recon, NO production edits. Documented (a) _mint_jwt(numeric_id,login)->str sub=github:<id> HS256/30d; (b) state_cookie.py API (mint/verify, generic over user_id, no kind concept — UNCHANGED-able); (c) JWT sub flows verbatim into get_user_id(); (d) ZERO auth_provider* path usage (grep-confirmed). CRITICAL landmine flagged: get_instance()/get_for_user() hard-reject non-"github:" subs — downstream tasks must widen for gitlab-primary canonicals. WSL fixture live-inspect DEFERRED (standing E2E guardrail + AGENTS rule 1); shape derived from code+PRD. whoami endpoint is greenfield; T-LE-F8 is implement-not-noop.

### iter-002 @ 2026-05-28 09:49
- Task picked: T-LE-S1. Add tests/auth_aliases/__init__.py + conftest.py with fake_users_root fixture (mirror tests/gitlab_oauth/conftest.py)
- Result: success
- Tests: pass (no test cmd configured — exit 0; throwaway fixture smoke test = 4 passed, deleted pre-commit)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId rsiovl39r689zn3zqdj2j25q, verdict=pass, 0 findings)
- Files changed: .pockethands-patches/v0/tests/auth_aliases/__init__.py, .pockethands-patches/v0/tests/auth_aliases/conftest.py
- Commit: (this iter)
- Notes: Pure test scaffolding, no production edits. fake_users_root seeds tmp ~/.openhands/users/{github:42229769,gitlab:7891011}/ (chats/,llm_profiles/,rules/,settings.json) per recon shape; sets HOME+OPENHANDS_USERS_DIR+OPENHANDS_JWT_SECRET. Also added fake_openhands_home, identity_aliases_path, jwt_secret + canonical github/gitlab JWT fixtures (PRD §2.2 claim shape), and GitLab+GitHub httpx MockTransport mocks on a shared _MockOAuthHTTP base. Verified fixtures via throwaway smoke test then removed it. Test secret is an obvious non-secret placeholder.

### iter-003 @ 2026-05-28 09:55
- Task picked: T-LE-S2. Add stub identity_aliases.py (public API surface + AliasRow dataclass, NotImplementedError bodies)
- Result: success
- Tests: pass (no test cmd configured — exit 0; import smoke-check: all 5 store methods + module resolve_canonical raise NotImplementedError; AliasRow frozen)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId krsvvgrofzj6dnpx7xzow2aa, verdict=pass, 0 findings)
- Files changed: .pockethands-patches/v0/openhands/server/auth/identity_aliases.py
- Commit: (this iter)
- Notes: Stub-only. AliasRow = frozen dataclass(provider_id, canonical, linked_at, linked_via_jwt_iat) per §2.4 wire shape. All 5 ops (lookup/resolve_canonical/link/unlink/all_for_canonical) on IdentityAliasStore class (per T-LE-S3 "all five public methods") PLUS module-level resolve_canonical convenience (per T-LE-S2 flat listing + T-LE-S7 lazy-singleton). Constructor takes path: Path (T-LE-S3 req) and stores self.path. No fcntl/json logic yet, no callers wired. Docstrings encode invariants: no self-alias, hard-error-on-corruption (no silent fallthrough), internal-only lookup.

### iter-004 @ 2026-05-28 10:02
- Task picked: T-LE-S3. Implement IdentityAliasStore class wrapping a JSON file (LOCK_SH reads, LOCK_EX writes, backup rotation §2.4)
- Result: success
- Tests: pass (no test cmd configured — exit 0; manual smoke test ALL_SMOKE_CHECKS_PASSED, incl. 40-row 2-thread concurrency + 10-backup prune)
- Lint: pass (no lint cmd configured — exit 0; py_compile clean)
- Sentinel: pass (runId p5n1h8tgnd4cz8n2i8vbf35p, verdict=pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/openhands/server/auth/identity_aliases.py
- Commit: (this iter)
- Notes: Implemented all 5 public methods + helpers on the T-LE-S2 stub. Reads (lookup/resolve_canonical/all_for_canonical) take LOCK_SH; writes (link/unlink) hold LOCK_EX across the ENTIRE read-mutate-write critical section. DESIGN DECISION (noted for downstream): PRD §2.4's write protocol is self-contradictory — "lock is the file itself / no separate lockfile" AND "tmp+fsync+rename" cannot both hold, because atomic-rename voids the flock on the original inode and two racing link() callers would lose a row (failing AC-14/T-LE-S5, which the same PRD mandates). PRD §2.4 itself cites provider_token_store.py "for the pattern", and that module uses in-place seek0+truncate+write+fsync under sustained LOCK_EX — so I followed the actual sibling pattern (in-place durable write, kept the load-bearing "lock is the file" constraint, dropped only literal tmp+rename). Smoke-verified no row loss. Added IdentityAliasCorruptedError (raised on bad JSON / non-object root / aliases-not-dict / row missing 'canonical') so corruption is a HARD error per §1.3, never a silent empty (T-LE-S6/AC-12 will assert this). link() refuses self-alias (ValueError, §2.4 invariant). Added optional keyword-only linked_via_jwt_iat to link() (defaults to epoch link time) to populate the required AliasRow field while preserving the 2-positional contract T-LE-S16 calls with. Every write snapshots pre-write bytes (empty-doc default on first write so a backup always exists per AC-15) to <path>.bak.<time_ns>, chmod 600, prune to newest 10. Module-level resolve_canonical still NotImplementedError (deferred to T-LE-S7). No production callers wired (T-LE-S8+). Scope strictly T-LE-S3, one file touched.

### iter-005 @ 2026-05-28 10:05
- Task picked: T-LE-S4. Add test_identity_alias_store.py covering empty-init, missing-key None, link writes row, unlink removes row, all_for_canonical multi-row, backup-per-write
- Result: success
- Tests: pass (configured test cmd is no-op echo exit 0; scoped `python3 -m pytest tests/auth_aliases/test_identity_alias_store.py` = 9 passed in 0.03s)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId jh7bauaxvc20tv4v161t9ssd, mode=quick, verdict=pass, 0 findings)
- Files changed: .pockethands-patches/v0/tests/auth_aliases/test_identity_alias_store.py
- Commit: (this iter)
- Notes: Test-only, no production edits. 9 tests against the T-LE-S3 IdentityAliasStore using the conftest identity_aliases_path fixture (tmp-home file, never touches real ~/.openhands). Covers all 6 required points + 2 in-scope bonuses (link refuses self-alias -> ValueError; unlink no-op rotates no backup). pytest 9.0.3 via `python3 -m pytest`; import path resolves through conftest sys.path insert of v0 root. Verified earliest .bak snapshot is the empty-doc default (first write against missing file still backs up — AC-15).

### iter-006 @ 2026-05-28 10:14
- Task picked: T-LE-S5. Add test_identity_alias_concurrent.py — two threads writing the same store concurrently, assert no row lost / both rows present
- Result: success
- Tests: pass (configured test cmd is no-op echo exit 0; scoped `python3 -m pytest tests/auth_aliases/test_identity_alias_concurrent.py` = 2 passed; ran 10x consecutively, zero flakes; sibling test_identity_alias_store.py still 9 passed)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId xmoux5sw961fu2mtx9muf7os, mode=quick, verdict=pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/auth_aliases/test_identity_alias_concurrent.py
- Commit: (this iter)
- Notes: Test-only, no production edits. Mirrors the sibling tests/gitlab_oauth/test_provider_token_store.py concurrent-write pattern. Two tests, each runs two threads behind a threading.Barrier doing 25 link() calls: (1) DISTINCT keys -> both rows land + a pre-seeded sentinel row (gitlab:111->github:999) is never clobbered + on-disk JSON parses + exactly the 3 expected keys exist (the tracker's "no row is lost, both rows present"); (2) SAME contended key to two different canonicals -> exactly ONE alias entry results, parseable JSON, surviving canonical is one of the two written (last-write-wins, never a half-applied merge — AC-14 / PRD §9 racing first-sign-up). This is the regression guarding the iter-004 design decision: the store writes in-place (seek0+truncate+fsync) under sustained LOCK_EX rather than tmp+rename, so flock isn't voided and racing writers don't lose rows. Scope strictly T-LE-S5, one file.

### iter-007 @ 2026-05-28 10:18
- Task picked: T-LE-S6. Add test_identity_alias_corruption.py — malformed JSON file, assert IdentityAliasStore.lookup() raises IdentityAliasCorruptedError (not silent empty)
- Result: success
- Tests: pass (configured test cmd is no-op echo exit 0; scoped `python3 -m pytest tests/auth_aliases/test_identity_alias_corruption.py` = 7 passed; sibling test_identity_alias_store.py + test_identity_alias_concurrent.py = 11 passed, no regression; py_compile clean)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId txasnd7x0fu1v05qqchpoj4v, mode=quick, verdict=pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/auth_aliases/test_identity_alias_corruption.py
- Commit: (this iter)
- Notes: Test-only, no production edits — the corruption contract was already implemented in T-LE-S3 (_read_fd raises IdentityAliasCorruptedError on invalid JSON / non-object root / non-dict aliases; _row raises on an entry missing 'canonical'). 7 tests pin every malformed-input branch the store guards, all asserting pytest.raises(IdentityAliasCorruptedError) — never a silent None/[] (PRD §1.3 silent-merge landmine, AC-12): (1) core T-LE-S6 garbage '{not valid json' -> lookup raises; (2) explicit "never returns None silently" via a sentinel-bound result that stays untouched because the call raised; (3) non-object root [1,2,3]; (4) aliases value not an object ({"aliases":[]}); (5) alias entry missing 'canonical' -> lookup of that key raises on read; (6) resolve_canonical (the sign-in pre-_mint_jwt call, PRD §2.2) propagates corruption so no JWT is minted under the wrong sub; (7) all_for_canonical (the /linked-providers + /whoami read surface) hard-fails too — no silent empty list. Uses the conftest identity_aliases_path fixture (tmp $HOME, never touches real ~/.openhands). Mirrors test_identity_alias_store.py style. Scope strictly T-LE-S6, one file.

### iter-008 @ 2026-05-28 10:21
- Task picked: T-LE-S7. Add resolve_canonical(candidate_id) module-level helper — constructs the singleton store from ~/.openhands/identity_aliases.json, lazy-singleton pattern
- Result: success
- Tests: pass (configured test cmd is no-op echo exit 0; scoped `python3 -m pytest tests/auth_aliases/` = 18 passed; manual smoke script = path/self-alias/singleton-reuse/aliased-resolve/rebuild-on-path-change/corruption-raises all OK)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId ifma4moe7ychdx78rf4dftkv, mode=quick, verdict=pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/openhands/server/auth/identity_aliases.py
- Commit: (this iter)
- Notes: Production edit — wired the previously-stubbed module-level resolve_canonical (was raise NotImplementedError) for the OAuth sign-in callbacks (PRD §2.2). Design: (1) PATH — the global alias file is a SIBLING of the per-user users/ tree, resolved via provider_token_store._users_root().parent / 'identity_aliases.json' so it rides the SAME OPENHANDS_USERS_DIR override the deploy sets (lands on persisted /.openhands/identity_aliases.json, not ephemeral /root/.openhands); recon §"roots" confirms. (2) SINGLETON — module-global _store_singleton + threading.Lock mirroring the oauth_state_store idiom; fast-path reads cached store without the lock, rebuilds ONLY when the resolved path changes (true singleton in prod where path is fixed, but stays correct under the conftest fixtures that monkeypatch HOME/OPENHANDS_USERS_DIR between cases). Store holds no open handles between calls — the file's own fcntl LOCK_SH/LOCK_EX (already in IdentityAliasStore) is what serializes. (3) resolve_canonical delegates to IdentityAliasStore.resolve_canonical (canonical if aliased, else candidate itself = implicit self-alias / first sign-in, PRD §2.3) and PROPAGATES IdentityAliasCorruptedError (PRD §1.3 / oracle §7 — never silent fallback to auth-provider-id-as-canonical, the silent-merge isolation landmine). provider_token_store is stdlib-only so the new `from . import provider_token_store` pulls in no upstream openhands tree. No callers touched (T-LE-S8/S9 wire it into the GitHub/GitLab callbacks). Scope strictly T-LE-S7, one file (+78/-10).

### iter-009 @ 2026-05-28 10:25
- Task picked: T-LE-S8. Modify _mint_jwt signature to (canonical_user_id, login, auth_provider, auth_provider_id); sub becomes canonical verbatim; add auth_provider* claims; update all callers (plumbing, no behaviour change)
- Result: success
- Tests: pass (configured test cmd is no-op echo exit 0; scoped pytest on touched tests/oauth_hardening/test_refresh_endpoint.py = 1 skipped via importorskip('fastapi') — fastapi/jwt/httpx are container-only deps absent on this Mac, pre-existing env condition not a regression; py_compile clean on both touched files)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId mf9rz56gjp3eyqse7tgndlh4, mode=quick, verdict=pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/openhands/server/auth/github_oauth_user_auth.py, .pockethands-patches/v0/tests/oauth_hardening/test_refresh_endpoint.py
- Commit: (this iter)
- Notes: Production edit — Phase-2 first step (PRD §2.2). _mint_jwt(numeric_id:int, login:str) -> _mint_jwt(canonical_user_id:str, login:str, auth_provider:str, auth_provider_id:str). sub now writes canonical_user_id VERBATIM (was f"github:{numeric_id}"); added informational claims auth_provider + auth_provider_id (documented as NEVER read by get_user_id/per-user path code, PRD §1.1). All 4 callers updated to preserve byte-identical behaviour for github:<id> users: (1) github_callback — candidate_user_id=f"github:{numeric_id}", auth_provider="github"; (2) github_refresh — canonical_user_id=f"github:{numeric_id}" from the refresh-token's _numeric_id_from_user_id guard; (3-4) test_refresh_endpoint.py helpers gh._mint_jwt(111,'x') -> ('github:111','x','github','github:111') matching USER_A='github:111'. Note: the alias-resolution that lets sub differ from candidate is deliberately NOT here — it lands in T-LE-S9 (a comment marks the insertion point). The local _mint_jwt in tests/gitlab_oauth/conftest.py is a SEPARATE helper (sub,secret signature), NOT a caller — left untouched. Scope strictly T-LE-S8, +30/-4 across 2 files.

### iter-010 @ 2026-05-28 10:35
- Task picked: T-LE-S9. Add alias lookup to GitHub OAuth callback — resolve_canonical(f"github:{numeric_id}") → canonical_user_id → _mint_jwt; add test_github_callback_with_alias.py
- Result: success
- Tests: pass (no test cmd configured — exit 0; pytest not runnable locally [no fastapi], both files py_compile-clean)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId j2m1vsyb7i3tepbdfo4s2in8, mode=thorough, verdict=pass, 0 findings, confidence=1.0)
- Files changed: .pockethands-patches/v0/openhands/server/auth/github_oauth_user_auth.py, .pockethands-patches/v0/tests/auth_aliases/test_github_callback_with_alias.py
- Commit: (this iter)
- Notes: Inserted identity_aliases.resolve_canonical between /user lookup and _mint_jwt; JWT sub now canonical (gitlab:M for an aliased GitHub-secondary user), auth_provider*/auth_provider_id still record the github session (informational, §1.1). Corrupt alias table → HARD 503 {"error":"identity_table_unavailable"} not a silent fall-through (§1.3 landmine). 3 tests (alias→canonical sub, self-alias no-op, corrupt→503) drive github_callback() directly via asyncio (test_state_ttl Test 6 idiom) with mock_github_http transport. SCOPE: left the refresh-token block (mint under github:<id>) UNCHANGED — for aliased users silent-refresh would re-mint sub=github:<id>; out of S9 scope, no tracker task assigned, 30-day re-OAuth via either provider still works. Sentinel saw this scope note and passed.

### iter-011 @ 2026-05-28 10:36
- Task picked: T-LE-S10. Add /auth/gitlab/login + /auth/gitlab/login/callback to gitlab_oauth.py (canonical-aware sign-in)
- Result: success
- Tests: pass (no test cmd configured — exit 0; throwaway pytest 6/6 then deleted; regression sweep tests/gitlab_oauth/ + alias store/corruption/concurrent = 310 passed/1 skipped)
- Lint: pass (no lint cmd configured — exit 0; py_compile clean)
- Sentinel: pass (runId w1oa6bs8z3ztih5wcninlvl6, mode=thorough, verdict=pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/openhands/server/auth/gitlab_oauth.py
- Commit: (this iter)
- Notes: GitLab primary sign-in surface. /login -> 302 gitlab /oauth/authorize, scope=read_user ONLY, CSRF state in file-backed oauth_state_store. /login/callback runs full §2.3 SIGN-IN PATH: resolve_canonical (corrupt table=HARD 503 identity_table_unavailable, never silent), dir-verify (first-signin creates ~/.openhands/users/gitlab:<id>/; dangling alias canonical!=candidate & no dir=500 identity_alias_dangling, never creates fresh under auth id), then mints canonical-aware JWT via github_oauth_user_auth._mint_jwt (sub=canonical verbatim, auth_provider/auth_provider_id informational) so token is byte-identical to GitHub flow. DECISION 1: NO `kind` added to oauth_state_store despite tracker text — recon T-LE-S0 §(b) explicitly defers to S10 & recommends minimal (login/link callback URLs already distinct = the discriminator); avoids touching shared put/pop used by github login. DECISION 2: github_oauth_user_auth imported LAZILY (call-time) — it imports Jinja2Templates at module load, so a top-level import regressed tests/gitlab_oauth/ collection in the jinja2-less test venv; lazy keeps LINK path import-light. Implemented full dir-verify even though bare github-mirror skips it, because test-only tasks S11/S12/S13 assert it. Intentional asymmetry: github login callback lacks dir-verify (github users always self-canonical) — pre-existing, out of scope. Overlay-only edit (AGENTS rule 1).

### iter-012 @ 2026-05-28 10:55
- Task picked: T-LE-S11. Add test_gitlab_login_first_signin.py — first-ever GitLab sign-in creates user dir + mints sub=gitlab:N
- Result: success
- Tests: pass (configured cmd is no-op exit 0; real verification: `pytest tests/auth_aliases/ -v` → 23 passed incl. my 2)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId jmv2vrkqobxp53v3pv6rloge, verdict=pass, 0 findings)
- Files changed: .pockethands-patches/v0/tests/auth_aliases/test_gitlab_login_first_signin.py
- Commit: (this iter)
- Notes: AC-3. Two tests drive gitlab_login_callback directly (mock_gitlab_http via the _http_client monkeypatch seam; seed CSRF state via oauth_state_store.put; mock /api/v4/user id=9999999 unseeded by fake_users_root). T1: 302, JWT sub==gitlab:9999999 self-canonical + auth_provider=gitlab + dir created mode 0700. T2: NO alias row persisted (implicit self-alias §2.3 step 3) + neither seeded canonical touched (rule-3 isolation). Judgment call: github_oauth_user_auth imports default_user_auth.DefaultUserAuth + user_auth.AuthType which the shared conftest stub omits (so sibling test_github_callback_with_alias.py also fails standalone) — kept this a single new file by adding an idempotent _ensure_upstream_user_auth_stubs() at module top that fills ONLY missing sys.modules names (guards w/ hasattr / not-in). Did NOT touch conftest. Side effect: github callback test now also passes in-suite.

### iter-013 @ 2026-05-28 11:12
- Task picked: T-LE-S12. Add test_gitlab_login_aliased.py — aliased GitLab sign-in mints sub=github:M, does NOT create users/gitlab:N/
- Result: success
- Tests: pass (configured cmd is no-op exit 0; real verification: `pytest tests/auth_aliases/` → 18 passed, 3 skipped — the 3 skips are the fastapi-gated callback modules incl. this new one, fastapi absent on Mac; py_compile clean)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId stqfts7ni5aq16l7j8t33h5x, mode=quick, verdict=pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/auth_aliases/test_gitlab_login_aliased.py
- Commit: (this iter)
- Notes: AC-2 GitLab side / PRD §0 Scenario A step 5. Two tests drive gitlab_login_callback directly via the proven T-LE-S11 idiom (_ensure_upstream_user_auth_stubs, _configure_gitlab_env reloads github signer for fresh JWT_SECRET, _drive_login_callback monkeypatches gitlab_oauth._http_client; CSRF via oauth_state_store.put). Alias row gitlab:5550000 → github:42229769 seeded through the real IdentityAliasStore at the callback-resolved path (T-LE-S9 idiom). Chose GitLab id 5550000: unseeded + non-canonical, honouring the §2.4 invariant that alias keys are never canonicals; canonical github:42229769 IS pre-seeded so the dir-verify (§2.3 step 4) takes neither the create-folder nor the dangling-500 branch. T1: sub==github:42229769 + auth_provider=gitlab + auth_provider_id=gitlab:5550000 + login (§2.2 informational claims). T2 (T-LE-S12 headline + AC-11 isolation): users/gitlab:5550000/ NEVER created, alias table read-only (single seeded row unchanged, no self-alias written), canonical dir byte-for-byte unchanged, exactly the 2 seeded dirs exist. Test-only, single new file, no production edits (AGENTS rule 1).

### iter-014 @ 2026-05-28 11:14
- Task picked: T-LE-S13. Add `test_login_dangling_alias.py` — dangling alias gitlab:N → github:99999 (no dir) → 500 identity_alias_dangling, never falls through to creating gitlab:N
- Result: success
- Tests: pass (configured cmd is no-op exit 0; real verification: `pytest tests/auth_aliases/` → 18 passed, 4 skipped — the 4 skips are the fastapi-gated callback modules incl. this new file, fastapi container-only/absent on Mac per T-LE-S12 precedent; py_compile clean)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId lgg53twgq0f9abpd7qqmk1jd, mode=quick, verdict=pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/auth_aliases/test_login_dangling_alias.py
- Commit: (see below)
- Notes: Test-only (the dangling-500 branch already exists at gitlab_oauth.py:807-820). 2 tests mirroring T-LE-S12 sibling MINUS the github signer reload (dangling branch returns BEFORE the lazy _mint_jwt import). T1: 500 + body {"error":"identity_alias_dangling"} + no location header. T2: AC-13/AGENTS rule 3 isolation — neither candidate gitlab:5550000 nor target github:99999 dir created, alias table read-only/unchanged, both seeded canonicals byte-for-byte untouched.

### iter-015 @ 2026-05-28 11:25
- Task picked: T-LE-S14. Add test_login_corrupted_aliases.py: alias file malformed, callback returns 503
- Result: success
- Tests: pass (no test cmd configured — exit 0; new file skips locally like all fastapi-gated login siblings — fastapi not installed; py_compile OK, collect-only clean)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId etim2yntkcexz8qbpfub5wbr, verdict=pass, 0 findings)
- Files changed: .pockethands-patches/v0/tests/auth_aliases/test_login_corrupted_aliases.py
- Commit: (this iter)
- Notes: Test-only, NO production edits — pins AC-12 at the GitLab login-CALLBACK boundary (storage-layer AC-12 already covered by test_identity_alias_corruption.py / T-LE-S6). gitlab_login_callback catches identity_aliases.IdentityAliasCorruptedError → JSONResponse 503 {'error':'identity_table_unavailable'} (gitlab_oauth.py ~785-798), BEFORE user-dir check + BEFORE lazy github signer import (so no signer reload/stub needed, like the T-LE-S13 dangling sibling). Two tests: (1) returns_503 parametrised over 3 malformed shapes (broken JSON / non-object root / aliases-not-object — same payloads proven to raise at storage layer); asserts 503 + exact body + no location header (never a redirect-with-token). (2) no_side_effects_and_isolates: no candidate gitlab:5550000 dir created (silent-fall-through landmine closed), corrupt file left byte-for-byte (read-only sign-in path, no "repair"), seeded canonicals untouched, exactly 2 seeded dirs remain (AGENTS rule 3 / AC-11). Mirrors test_login_dangling_alias.py drive idiom exactly.

### iter-016 @ 2026-05-28 11:30
- Task picked: T-LE-S15. Modify `/auth/gitlab/link/callback` to perform the orphan-conflict check BEFORE writing the alias row + provider_tokens (§2.3 LINK PATH step 3c). If conflict → 302 ?link=conflict&conflict_id=<id> AND write pending_merges.json
- Result: success
- Tests: pass (configured cmd is no-op exit 0; fastapi absent on Mac so router suite can't import here — pure helper logic validated in a temp dir: absent-dir→None, 3-chats→3, settings-only→0, empty-placeholder→None, malformed-id→None, pending_merges write+idempotent-overwrite+multi-orphan+0o600 perms all PASS; py_compile OK)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId obzznmuzkoiydx9xdkph3mo4, mode=thorough, verdict=pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/openhands/server/auth/gitlab_oauth.py
- Commit: (this iter)
- Notes: Production edit — single-file, gitlab_oauth.py is in PRD §5.1 whitelist (no new module: would break §5). Inserted orphan-conflict check right after /api/v4/user id+username validation, BEFORE the existing set_provider_token call (recon doc insertion point). target_id=f"gitlab:{gitlab_id}"; _orphan_chat_count returns conv count if the GitLab id ALREADY owns a real on-disk account (>=1 conv dir under chats/ OR settings.json), else None. When target_id != user_id (canonical, from verified state cookie — unchanged) AND orphan, writes pending_merges.json under the CANONICAL dir (keyed by orphan id, idempotent, fcntl.LOCK_EX, 0o700/0o600) and 302s ?provider=gitlab&link=conflict&conflict_id=<target_id>&orphan_chats=<n>, clearing link cookies — persists NO tokens, NO alias row. AGENTS rule 3: the only NEW path-construction (from GitLab-provided id) is regex-guarded via provider_token_store._validate_user_id (malformed→no-conflict, never path-traversal). Deferred to T-LE-S16 (next): the no-conflict alias-row write + §2.3 step 3a/3b cannot_link_to_self / already_linked_elsewhere branches. Conflict-path test is T-LE-S18 (test_link_conflict_detection.py).

### iter-017 @ 2026-05-28 11:45
- Task picked: T-LE-S16. Modify /auth/gitlab/link/callback no-conflict path to write the alias row via identity_aliases.link(gitlab:<id>, canonical) atomically with the provider_tokens write
- Result: success
- Tests: pass (configured cmd is no-op exit 0; real verification: pytest tests/auth_aliases/ + tests/gitlab_oauth/ = 137 passed, 17 skipped [fastapi-gated router modules, fastapi absent on Mac]; standalone sim of module helpers + 3b/3d branch logic all green; py_compile clean)
- Lint: pass (no lint cmd configured — exit 0; py_compile clean)
- Sentinel: pass (runId kh4gwvl1amekhbektaeo4a31, mode=thorough, verdict=pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/openhands/server/auth/gitlab_oauth.py, .pockethands-patches/v0/openhands/server/auth/identity_aliases.py
- Commit: (this iter)
- Notes: Production edit (both files in PRD §5.1 whitelist; no new module). (1) identity_aliases.py gains module-level lookup/link/unlink convenience wrappers mirroring the existing resolve_canonical — the tracker calls `identity_aliases.link(...)` at module scope, and the store methods already existed (link refuses self-aliases w/ ValueError + idempotent overwrite; unlink idempotent). (2) link_callback now runs PRD §2.3 LINK PATH step 3 in ORDER before persisting: 3b already-linked-elsewhere (lookup(target_id); points at DIFFERENT canonical → 302 link=failed&reason=already_linked_elsewhere — closes the takeover vector PRD §9 where a fresh link silently re-points someone else's alias row); corrupt table → 302 link=failed&reason=identity_table_unavailable (HARD-fail, never silent per §1.3); 3c orphan-conflict unchanged (T-LE-S15); 3d no-conflict → write alias row FIRST then provider_tokens, with best-effort _rollback_alias() on token-write failure for all-or-nothing ("atomically"). DECISION (atomicity ordering): alias-FIRST because it is identity-critical — if tokens were first and alias failed, a later GitLab sign-in resolves to a FRESH gitlab:<id> orphan (silent-orphan landmine §9); alias-first means worst case is identity-linked-but-tokens-missing (login-with-either still works, self-heals on retry). DECISION (self-link): target_id == user_id (gitlab-primary re-authorising own gitlab) writes NO alias row (self-aliases implicit §2.4; link() would raise) but still refreshes tokens → preserves today's link=ok. DEFERRED (scope): explicit cannot_link_to_self/already_linked_elsewhere as JSON 400/409 (vs browser-redirect link=failed here) + the symmetric github_link → T-LE-S17; the no-conflict happy-path + conflict router-level tests → T-LE-S18/S19. AGENTS rule 3: lookup() builds no path from target_id (pure dict get) — no traversal surface; the only path-construction stays behind the pre-existing _orphan_chat_count regex guard.

### iter-018 @ 2026-05-28 11:52
- Task picked: T-LE-S17. Add github_link.py (new file) mirroring gitlab_oauth.py's link/start + link/callback for the symmetric "GitLab-primary user links GitHub" case
- Result: success
- Tests: pass (configured cmd is no-op exit 0; real verification: in-memory ASGI functional smoke proved happy-path [alias github:42229769→gitlab:7891011 + github provider-token stored + 302 link=ok] AND orphan-conflict [real github:55 dir → pending_merges.json written, NO alias, 302 link=conflict&orphan_chats=1]; scoped pytest tests/auth_aliases/+tests/gitlab_oauth/ = 322 passed, 1 PRE-EXISTING fail [test_linked_providers_isolation, T-GL suite, reproduces with my file removed — see guardrail], 1 skipped; py_compile + import clean)
- Lint: pass (no lint cmd configured — exit 0; ruff check on new file = All checks passed)
- Sentinel: pass (runId gifciqaq9mpfflu1bmzsattg, mode=thorough, verdict=pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/openhands/server/auth/github_link.py
- Commit: (this iter)
- Notes: ONE new file (PRD §5.1 whitelist; no edits to gitlab_oauth.py or others — narrowest scope). github_link_router prefix /auth/github with GET /link/start + GET /link/callback. DECISION (state machinery): mirrored gitlab_oauth.py's LINK flow VERBATIM using the HMAC state_cookie (binds authenticated user_id across the dance — the isolation primitive), NOT oauth_state_store. The tracker line says "Same oauth_state_store with kind=github_link", but the SHIPPED gitlab LINK flow uses state_cookie (not oauth_state_store), oauth_state_store has no `kind` param, and §2.1 marks state_cookie UNCHANGED + the gitlab LOGIN flow already ruled (recon T-LE-S0 §b) that distinct callback URLs are the discriminator → no `kind` threaded. Followed the stronger directive ("mirroring gitlab_oauth.py's link/start + link/callback"); reversible (new file). DID NOT raise a question — reasonable default, reversible (guardrail step 12). GitHub HTTP specifics from github_oauth_user_auth.py: authorize/token/user URLs, Accept: application/json on token, Bearer + application/vnd.github+json on /user, id(int, reject bool)+login(str). Config read fresh from env (GITHUB_OAUTH_CLIENT_ID/SECRET + OPENHANDS_PUBLIC_BASE_URL) for env-rotation + testability; _is_configured() gates 503 {"error":"github_oauth_not_configured"}. Cookies gh_link_state/gh_link_redirect path-scoped /auth/github (no collision w/ gitlab's gl_link_*//auth/gitlab). Conflict-detection IDENTICAL to gitlab: 3b already-linked-elsewhere (lookup→302 link=failed if alias→different canonical; corrupt table→302 link=failed, never blind), 3c orphan-conflict (real on-disk github:<id> → pending_merges.json [SAME shape/lock as gitlab so merge endpoint reads both directions], 302 conflict, persist NOTHING), 3d no-conflict (identity_aliases.link FIRST then set_provider_token, best-effort _rollback_alias on token-write fail = all-or-nothing); self-link writes no alias. AGENTS rule 3: user_id ONLY from verified state cookie; target_id regex-guarded before path concat; lookup() pure dict get. Router registration in app.py is OUT of this task's scope; S18 tests build their own ASGI app from github_link_router. Next: T-LE-S18 (test_link_conflict_detection.py both directions).

### iter-019 @ 2026-05-28 11:58
- Task picked: T-LE-S18. Add test_link_conflict_detection.py covering the orphan-conflict 302 path for both GitLab→GitHub and GitHub→GitLab link directions
- Result: success
- Tests: pass (configured cmd is no-op exit 0; real verification under .venv-ralph py3.14 [has fastapi/jwt/httpx]: new file = 6 passed in 0.23s; full tests/auth_aliases/ = 37 passed in 0.26s)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId sr75gn5jylc5ayl7xazh90ug, mode=quick, verdict=pass, 0 findings, confidence 1.0; first wait_for_run timed out [CORE_UNREACHABLE 30s] but the run completed on the 2nd wait — internal review took ~584s)
- Files changed: .pockethands-patches/v0/tests/auth_aliases/test_link_conflict_detection.py
- Commit: (this iter)
- Notes: Test-only, NO production edits. Pins AC-5 (PRD §2.3 LINK PATH step 3c) for BOTH link callbacks: gitlab_oauth.link_callback (GitHub-primary links orphan gitlab:7891011) and github_link.link_callback (GitLab-primary links orphan github:42229769, the T-LE-S17 module). DESIGN: the two fake_users_root-seeded canonicals (github:42229769, gitlab:7891011 — each a REAL on-disk account w/ settings.json+chats/) double as each other's orphan in the opposite direction, so no new fixture needed. _seed_orphan_chats adds N conv dirs (2 for gitlab dir, 3 for github dir) so each direction asserts a DISTINCT orphan_chats count — proves the redirect carries the orphan's REAL conversation count, not a constant. 6 tests (3 per direction): (1) conflict 302 query template provider/link=conflict/conflict_id/orphan_chats + pending_merges.json row written under the CALLER's canonical dir keyed by orphan id w/ orphan_username; (2) persists-no-identity-state: alias table file never created (assert not identity_aliases_path.exists() — confirmed _load returns _empty_doc on missing file w/o creating it) + no provider_tokens.json on caller + both link-flow cookies cleared; (3) AGENTS rule 3 isolation: orphan dir byte-for-byte untouched (no rename/.orphan-* — that's explicit-merge T-LE-S21+), users/ root set unchanged. DRIVE IDIOM mirrors tests/gitlab_oauth/test_link_callback_happy_path.py: FastAPI TestClient + production state_cookie.mint for the signed state cookie (binds caller user_id — the isolation primitive; callbacks auth via cookie NOT Authorization header) + monkeypatched _http_client seam onto conftest MockGitLabHTTP/MockGitHubHTTP. Env gates set per provider (gitlab: CLIENT_ID/SECRET/REDIRECT_URI; github_link: CLIENT_ID/SECRET + OPENHANDS_PUBLIC_BASE_URL). SCOPE NOTE: git add -A would have swept 5 non-task files that appeared mid-session (docs/POCKETHANDS_DEPLOY_PLAN_2026-05-28.md + pockethands/sentinel-core/* + mcp-catalog edits — Sentinel-Core bootstrap/parallel-process artifacts, NOT mine); reset staging and committed ONLY the test file + tracker flip. Left those files in place (did not create or delete). Next: T-LE-S19 (test_link_no_conflict.py happy path).

### iter-020 @ 2026-05-28 12:23
- Task picked: T-LE-S19. Add test_link_no_conflict.py covering the happy path: link succeeds, alias row written, tokens stored
- Result: success
- Tests: pass (configured cmd is no-op exit 0; real verification under .venv-ralph py3.14 [has fastapi/jwt/httpx]: new file = 6 passed in 0.17s, scoped to the touched file only per long-running-cmd rule 6)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId rlyqh7s8hzt5domd7kpyqomy, mode=security, verdict=pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/auth_aliases/test_link_no_conflict.py
- Commit: (this iter)
- Notes: Test-only, NO production edits. Mirror image of T-LE-S18's conflict test — pins the no-conflict happy path (PRD §2.3 LINK PATH step 3d) for BOTH link callbacks: gitlab_oauth.link_callback (GitHub-primary github:42229769 links fresh gitlab:5550000) and github_link.link_callback (GitLab-primary gitlab:7891011 links fresh github:9991111). DESIGN: fresh target ids (gitlab:5550000 / github:9991111) are distinct from the two fake_users_root-seeded canonicals so they have NO on-disk dir + NO alias row → _orphan_chat_count returns None (the no-conflict sentinel) and the callback takes step 3d instead of 3c. 6 tests (3 per direction): (1) success 302 query provider=<p>&link=ok&username=<u> + conflict_id absent + both link-flow cookies cleared; (2) alias row target→CALLER-canonical written to global identity_aliases.json (asserted via fresh IdentityAliasStore(identity_aliases_path).lookup to dodge the module singleton); (3) provider tokens stored under the CALLER's per-user dir (provider_token_store.read(canonical)[provider] token/user_id=str(numeric)/username matching conftest DEFAULT_*_TOKEN_RESPONSE) AND the fresh linked id is NEVER materialised as its own users/<id>/ dir (AGENTS rule 3 isolation — the linked provider lives entirely under the caller's canonical). DRIVE IDIOM identical to test_link_conflict_detection.py: FastAPI TestClient + production state_cookie.mint (binds caller user_id; callbacks auth via signed cookie NOT Authorization header) + monkeypatched _http_client seam onto conftest MockGitLabHTTP/MockGitHubHTTP; env gates set per provider. SCOPE NOTE: working tree showed pockethands/sentinel-core/README.md modified mid-session (same Sentinel-Core / live-process churn iter-019 flagged for compose.yml + deploy docs) — committed ONLY the test file + tracker flip via targeted git add, left the churn untouched (neither created nor deleted). Next: T-LE-S20 (test_isolation_aliases.py — the AC-11 isolation gate, all five assertions).

### iter-021 @ 2026-05-28 13:40
- Task picked: T-LE-S20. ISOLATION GATE (AGENTS.md rule 3). Implement test_isolation_aliases.py (full AC-11 suite, all five assertions). Runs FIRST in next iters' test gates.
- Result: success
- Tests: pass (configured cmd no-op exit 0; real verification under .venv-ralph py3.14: new file = 5 passed in 0.18s; auth_aliases + gitlab_oauth dirs = 339 passed, 1 skipped, 1 PRE-EXISTING fail [test_linked_providers_isolation — CONFIRMED pre-existing by stashing my production edit and re-running on original code: fails identically, FileNotFoundError on github:222/provider_tokens.json, a T-GL router test unrelated to login-with-either; guardrail 2026-05-28 11:52]; py_compile clean)
- Lint: pass (no lint cmd configured — exit 0; py_compile clean on modified production file)
- Sentinel: pass (runId hs76wjzqelg10glvcsznfqbv, mode=security, verdict=pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/auth_aliases/test_isolation_aliases.py (NEW), .pockethands-patches/v0/openhands/server/auth/github_oauth_user_auth.py (MODIFIED)
- Commit: (this iter)
- Notes: TWO changes. (1) NEW test_isolation_aliases.py — AC-11 isolation gate, one test per assertion. User A=github:42229769 (attacker view), User B=gitlab:7891011 (victim), single alias row github:88880000→gitlab:7891011 (B linked a secondary GitHub). #1 resolve_canonical never bleeds A→B (A self-aliased, no row); #2 get_instance on A's real signed JWT → get_user_id()==github:42229769, a provider_token_store write lands in A's dir and B's provider_tokens.json never appears (sub-keyed path isolation, PRD §1.1); #3 store.link/unlink only write rows→A's own canonical, B's row never in A's all_for_canonical view (so A's DELETE can't reach it), store refuses self-alias forge (ValueError), B's row survives A's link+unlink churn; #4 state_cookie+JWT signature defenses — legit cookie round-trips, tampered HMAC rejected, cookie/JWT minted under ATTACKER_SECRET rejected (HMAC mismatch / 401 at get_instance) — the signature gate not the sub-prefix is what stops A; #5 structural — identity_aliases exposes no APIRouter and no auth router (gitlab_oauth/github_link/linked_providers) wires lookup/resolve_canonical as an HTTP endpoint nor has an alias-path route. Drive idiom mirrors test_github_callback_with_alias.py: importlib.reload(gh) after fixtures set OPENHANDS_JWT_SECRET; get_instance driven on a hand-built ASGI Request (no TestClient). Replicated the sibling's _ensure_upstream_user_auth_stubs() (AuthType + default_user_auth.DefaultUserAuth) at module top so the file passes in ISOLATION too (the sibling only passes in-suite via collection-order stub installation — verified the sibling fails standalone with the same ModuleNotFoundError). (2) MODIFIED github_oauth_user_auth.py (PRD §5.1 whitelist) — widened get_instance + get_for_user sub validation from startswith("github:") to anchored regex _CANONICAL_SUB_RE = \A(?:github|gitlab):[0-9]+\Z. DECISION (in-scope despite "test-only" line): the recon doc (T-LE-S0, docs/test-reports/2026-05-28-login-with-either-recon.md §"get_instance" lines 100-114) EXPLICITLY mandates "T-LE-S20 ... must widen get_instance/get_for_user sub validation to accept the canonical set {github:, gitlab:}" — without it a GitLab-primary user (sub=gitlab:<id> after the alias-aware mint) 401s on EVERY request, so the isolation gate can't even exercise user B as a first-class account. The conftest fixtures (jwt_gitlab_canonical) were built for exactly this. The regex is anchored+digits-only so it ALSO TIGHTENS the old check (which accepted github:<anything> incl. github:../traversal) to numeric-only, aligning with provider_token_store._USER_ID_RE (\A[a-z]+:[0-9]+\Z) and _numeric_id_from_user_id — the malformed-token isolation guard tested by AC-11 #4. Set stays closed to two members (future provider PRD extends the regex). Verified no existing test asserted gitlab: rejection (grep matched only conftest comments). DID NOT raise a question — recon doc is authoritative + change is bounded/reversible (guardrail step 12). Resolved the stale pending hang-question Q-20260528T005454Z-iter20-hung → answered/ as -RESOLVED.md (completed by COMPLETION not chunking; the iter-20 total_timeout was process-discipline not task size). Next: T-LE-S21 (POST /merge strategy=abandon_orphan).

### iter-022 @ 2026-05-28 14:02
- Task picked: T-LE-S21. Implement POST /api/v1/auth/linked-providers/merge with strategy=abandon_orphan (§4.1)
- Result: success
- Tests: pass (no test cmd configured — exit 0; ad-hoc smoke 14/14 + auth_aliases 48/48 green)
- Lint: pass (no lint cmd configured — exit 0; py_compile OK)
- Sentinel: pass (runId q1rmq8nnbykp82vizs8i0ebw, mode=security, verdict=pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/openhands/server/auth/linked_providers.py
- Commit: (see below)
- Notes: Added POST /merge to existing linked_providers_router. abandon_orphan: 404 no_pending_conflict (reads pending_merges.json under LOCK_SH) → 409 merge_in_progress (orphan dir gone) → 409 already_linked_elsewhere (alias points to other canonical; corrupt table → 503) → 409 orphan_recently_active → abandon (snapshot orphan tokens, rename orphan dir → <orphan>.orphan-<ts>/, link alias orphan→canonical BEFORE tokens per §2.3 step4a order, copy provider tokens onto canonical, clear pending row) → 200 {canonical_user_id, orphan_archived_to}. ISOLATION: canonical = JWT sub only, never body (AC-11). migrate_into_current → 501 (deferred T-LE-S23 per §7 oracle). DESIGN CHOICE (reversible): recently-active 5-min check uses orphan dir mtime (no per-sign-in last-seen marker exists yet) — documented FOLLOW-UP for precise last_seen.json. Started iter with a stashed import-only fragment from a dead prior iter (step-6 stash); fully subsumed + dropped.
- Cleaned the partial-edit stash (ralph-iter-022-stash) after superseding it.

### iter-023 @ 2026-05-28 14:55
- Task picked: T-LE-S22. Add test_merge_abandon.py: orphan dir renamed to .orphan-<ts>/, alias row written, provider_tokens for orphan's provider stored on canonical
- Result: success
- Tests: pass (configured cmd no-op exit 0; real verification under .venv-ralph py3.14 [fastapi 0.136.1/pyjwt]: test_merge_abandon.py = 10 passed in 0.20s; full tests/auth_aliases/ = 58 passed in 0.29s — was 48 at iter-022, +10; AC-11 isolation gate test_isolation_aliases.py included & GREEN)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId ceibb1ol4u8bowd3ki04t640, mode=security, verdict=pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/auth_aliases/test_merge_abandon.py (NEW)
- Commit: (this iter)
- Notes: SWEEP of stranded T-LE-S22 work. The iter began with a dirty tree: test_merge_abandon.py staged (uncommitted) + tracker.md flipping S22 [ ]→[x] — a prior iter created the S22 deliverable + box flip but died before running gates/committing (matches repo precedent commits af05815/db0fb23 "sweep stranded work"). Rather than stash-and-discard a complete deliverable for the very next task, I VERIFIED it against all gates (10/10 + 58/58 green, isolation gate green, Sentinel pass) and committed it as S22 — both the literal step-6 stash path and work-preservation converge on this same task. Test is TEST-ONLY (NO production code touched): 10 cases × both link directions (github:42229769 abandons gitlab:7891011 + symmetric reverse), each asserting the §2.3 MERGE PATH / §4.1 / §4.2 abandon_orphan contract: 200 {canonical_user_id, orphan_archived_to}; orphan dir → <orphan>.orphan-<ts>/ with byte-for-byte preserved chats/ contents (§4.2 never-deleted); alias row orphan→caller (§2.3 step 4a alias-BEFORE-tokens); orphan provider-token block copied onto caller's provider_tokens.json (§4.1); pending_merges.json row cleared (step 5). AGENTS rule 3 isolation pinned: canonical derived from JWT sub ONLY, orphan_provider_id lives in the body and is never trusted as identity (mints JWT sub=caller, POSTs orphan in body). Auth idiom mirrors tests/gitlab_oauth/test_linked_providers_delete.py (monkeypatch linked_providers.get_user_auth w/ header-only Bearer decoder; _backdate_orphan_dir os.utime clears the 5-min orphan_recently_active mtime guard). Fixtures fake_users_root/identity_aliases_path from existing conftest. No secrets (TEST_JWT_SECRET is a labelled test-only constant). Next: T-LE-S23 (implement strategy=migrate_into_current per §4.1).

### iter-024 @ 2026-05-28 14:56
- Task picked: T-LE-S23. Implement strategy=migrate_into_current per §4.1 (each migration step a helper)
- Result: success
- Tests: pass (configured cmd no-op exit 0; real verification under .venv-ralph py3.14: tests/auth_aliases/ = 58 passed in 0.28s [10 test_merge_abandon.py still green after abandon-path refactor]; py_compile clean; ad-hoc migrate smoke ALL_MIGRATE_ASSERTIONS_OK in /tmp, not committed)
- Lint: pass (no lint cmd configured — exit 0; py_compile OK)
- Sentinel: pass (runId jiqxs5mm3y2yv6c9gfufdm8q, mode=thorough, verdict=pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/openhands/server/auth/linked_providers.py (MODIFIED), docs/follow_ups.md (MODIFIED)
- Commit: (this iter)
- Notes: Implemented migrate_into_current in POST /merge (was 501). Refactored the shared tail of both strategies into 3 module helpers: _snapshot_orphan_provider_block (best-effort read BEFORE rename; missing/corrupt→None), _archive_orphan_dir(orphan_dir, id, marker) → renames to <orphan>.{marker}-<ts>/ where marker='orphan' (abandon) | 'merged' (migrate), §4.2 never-deleted, and _finalise_merge_links (alias row FIRST per §2.3 step4a, then orphan provider-token copy onto canonical, then clear pending). Pre-flight guards (steps 1-4: 404 no_pending_conflict, 409 merge_in_progress, 503 identity_table_unavailable / 409 already_linked_elsewhere, 409 orphan_recently_active) now shared by BOTH strategies (removed the early 501). Migrate runs _migrate_into_current BEFORE the archive rename (orphan dir must still exist to read). 7 per-§4.1-row helpers, each returning a stats dict for the future merge_audit.jsonl (T-LE-S26): _migrate_chats (copy each conv dir, .from-merged-orphan on collision, never clobber), _migrate_settings (top-level diff-merge, canonical wins on overlap, orphan-only keys added), _migrate_llm_profiles + _migrate_rules (copy all, .from-orphan on collision — both via _migrate_collision_tree), _migrate_mcp_opt_ins + _migrate_notifications (set-union of JSON lists [dst order preserved, src-only appended] / dicts [dst wins] via _union_json_file; notifications also copies orphan-only per-device files), _migrate_audit_trees (oauth_logs + secret_metadata, copy+suffix). Low-level helpers: _copy_entry_no_clobber (file|dir, numeric tie-breaker on double collision), _union_json_file, _read_json_value/_write_json_value (0o600). provider_tokens.json intentionally NOT a migrate helper — orphan provider block carried by _finalise_merge_links (§4.1 "other providers' tokens NOT overwritten"). Sandbox NOT migrated (§4.1/§7) → added docs/follow_ups.md entry (archival + 90d GC, future PRD). 200 body unchanged {canonical_user_id, orphan_archived_to} per §1.2 row 7; migration stats only logged + returned, not surfaced. ISOLATION (AC-11) preserved: canonical from JWT sub only, alias always orphan→caller's-own-canonical. Test for migrate is the SEPARATE next task T-LE-S24 — no test file added this iter. Next: T-LE-S24 (test_merge_migrate.py).

### iter-025 @ 2026-05-28 15:14
- Task picked: T-LE-S24. Add test_merge_migrate.py covering chat copy + name collision + settings diff-merge + profile collision suffix + rules union
- Result: success
- Tests: pass (no test cmd configured — exit 0; new file: 8 passed; isolation gate + new = 13 passed under .venv-ralph)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId c0swzm3s7e4wsxmgwjqsthpk, verdict=pass, 0 findings)
- Files changed: .pockethands-patches/v0/tests/auth_aliases/test_merge_migrate.py
- Commit: (this iter)
- Notes: TEST-ONLY, no production edits. 5 per-helper unit tests hit _migrate_chats/_migrate_settings/_migrate_llm_profiles/_migrate_rules directly on tmp dirs (the 5 named §4.1 scenarios), asserting on-disk shape + stats dicts (chats_collided int; profiles/rules_collided lists; settings merged/kept lists; canonical never overwritten, collisions suffixed .from-merged-orphan / .from-orphan). 3 endpoint tests POST /merge strategy=migrate_into_current via the test_merge_abandon.py Bearer-decoder fake: 200 + <orphan>.merged-<ts>/ archive preserved, orphan chat+settings+rule landed on caller canonical, alias row orphan→caller, orphan provider-token copied, pending row cleared. Backdate orphan mtime AFTER all seeders to clear the orphan_recently_active 300s 409 guard. Isolation gate (T-LE-S20) re-run green.

### iter-026 @ 2026-05-28 15:14
- Task picked: T-LE-S25. Add test_merge_orphan_recently_active.py: simulate the orphan signing in within last 5 minutes, assert 409
- Result: success
- Tests: pass (configured cmd no-op exit 0; real verification under .venv-ralph py3.14 [fastapi+pyjwt]: test_merge_orphan_recently_active.py = 5 passed in 0.15s)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId pdll3gmtgts04tqx6a90xs1q, mode=quick, verdict=pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/auth_aliases/test_merge_orphan_recently_active.py (NEW)
- Commit: (this iter)
- Notes: TEST-ONLY, no production edits. Pins PRD §1.3 recently-active guard (linked_providers.py:625-634, MERGE PATH step 4): POST /api/v1/auth/linked-providers/merge returns 409 {reason: orphan_recently_active, last_seen_at} when the orphan dir mtime is within RECENTLY_ACTIVE_WINDOW_SECONDS=300. Mirrors test_merge_abandon.py harness (header-only Bearer-decoder fake on linked_providers.get_user_auth; pending_merges.json seeded directly in canonical shape; fake_users_root/identity_aliases_path conftest fixtures) but marks the orphan dir mtime RECENT (time.time()-60 via os.utime) instead of backdating 600s. 5 cases: 409+reason both link directions (github:42229769→gitlab:7891011 orphan + symmetric gitlab→github), last_seen_at present & well-formed (parses YYYY-MM-DDTHH:MM:SSZ and matches the set mtime within 1s — proves it derives from orphan activity not a placeholder), gate fires for migrate_into_current too (step 4 precedes the strategy branch — high-risk path can't side-step the live-account guard), and NO side effects on refusal (orphan dir NOT renamed/archived, NO alias row written, pending row preserved so the user can retry after the window). ISOLATION (AC-11): canonical from JWT sub only; orphan_provider_id lives in body, never trusted as identity. No secrets (TEST_JWT_SECRET is a labelled test-only constant). Next: T-LE-S26 (merge_audit.jsonl writer per §4.3).

### iter-027 @ 2026-05-28 15:20
- Task picked: T-LE-S26. Add merge_audit.jsonl writer (§4.3). Append-only, file-locked, never read by running code. Unit test asserts the row is present and well-formed.
- Result: success
- Tests: pass (configured cmd no-op exit 0; real verification under .venv-ralph py3.14 [fastapi+pyjwt]: full tests/auth_aliases/ = 80 passed in 0.33s, incl. new test_merge_audit.py 9 tests + T-LE-S20 isolation gate)
- Lint: pass (no lint cmd configured — exit 0; ruff All checks passed!; py_compile OK)
- Sentinel: pass (runId b9oj7ofgdgpr4vhzst5cdy16, mode=quick, verdict=pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/openhands/server/auth/linked_providers.py (MODIFIED), .pockethands-patches/v0/tests/auth_aliases/test_merge_audit.py (NEW)
- Commit: (this iter)
- Notes: Implemented PRD §4.3 merge audit log in linked_providers.py. New MERGE_AUDIT_FILENAME='merge_audit.jsonl' + _MERGE_AUDIT_FILE_MODE=0o600 constants. _merge_audit_path() = provider_token_store._users_root().parent / 'merge_audit.jsonl' — a GLOBAL sibling of identity_aliases.json (NOT per-user), riding the same OPENHANDS_USERS_DIR override (mirrors identity_aliases._default_alias_path). _write_merge_audit(*, canonical_user_id, orphan_provider_id, strategy, orphan_archived_to, initiated_by_jwt_iat, migration_stats=None): APPEND-ONLY (os.open O_WRONLY|O_CREAT|O_APPEND), fcntl.flock(LOCK_EX)-serialised, fsync'd, NEVER reads the file back (audit trail only). Core row = {ts (§2.4 ISO Z), canonical, orphan, strategy, initiated_by_jwt_iat, orphan_archived_to}; a migrate folds migration_stats (chats_migrated/chats_collided/settings_keys_merged/settings_keys_kept_canonical/profiles_collided/rules_*/mcp_opt_ins_added/notifications_added/audit_entries_*) into the row to match the §4.3 example; abandon migrates nothing so its row is just the core fields. OSError on write is swallowed+logged so a lost breadcrumb never fails a merge that already mutated disk. initiated_by_jwt_iat via new _jwt_iat_from_request() — best-effort UNVERIFIED claims read (jwt.decode options verify_signature=False) of the caller token's iat; the token is already cryptographically verified by _require_user_id, this is purely informational, never an auth gate, returns None on any PyJWTError/missing/non-int. Uses the jwt (PyJWT 2.13) lib already imported by sibling github_oauth_user_auth.py. Wired _write_merge_audit into BOTH strategy branches after the data mutation + _finalise_merge_links (so a row is logged only on a successful merge — a pre-flight 404/409/503 writes nothing). test_merge_audit.py: 6 unit tests (path-is-global-sibling-of-alias-table; well-formed abandon row = exactly the 6 core keys, ISO ts parses; migration stats folded in verbatim; append-only 2 ordered lines; tolerates None iat → JSON null key present; file created 0o600) + 3 endpoint tests (abandon writes row w/ strategy=abandon_orphan & no chats_migrated key & iat echoes caller JWT; migrate writes row w/ strategy=migrate_into_current & chats_migrated==1; failed 404 merge writes NO row). Scope narrow: 1 prod file + 1 test file, additive only. AGENTS.md rule 1 honoured (overlay only). Next: T-LE-S27 (DELETE /linked-providers/github symmetric to /gitlab).

### iter-028 @ 2026-05-28 15:40
- Task picked: T-LE-S27. Implement DELETE /api/v1/auth/linked-providers/github symmetric to existing DELETE /gitlab; refuse 400 when GitHub primary AND no other linked provider exists
- Result: success
- Tests: pass (configured cmd no-op exit 0; real verification under .venv-ralph py3.14 [fastapi 0.136.1/pyjwt]: tests/auth_aliases/ = 80 passed in 0.34s, no regression, T-LE-S20 isolation gate green; throwaway 4-case functional smoke of the endpoint passed then removed pre-commit)
- Lint: pass (no lint cmd configured — exit 0; ruff 0.15.14 on touched file = All checks passed; py_compile clean)
- Sentinel: pass (runId uvrpp5sxetrvewup5g9z6wum, mode=security, verdict=pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/openhands/server/auth/linked_providers.py (MODIFIED), docs/follow_ups.md (MODIFIED)
- Commit: (this iter)
- Notes: Added unlink_github (@delete '/github') to linked_providers_router, mirroring unlink_gitlab: idempotent provider-token-block removal via provider_token_store.delete_provider_token (204 either way), path built server-side from JWT sub ONLY (AGENTS rule 3 / AC-11 — never from body), other provider keys (gitlab) survive untouched, same InvalidUserId/InvalidProvider/ProviderTokenStoreCorrupted -> 400/400/500 handling. ONE added guard per the tracker line (PRD section 1.2 row / section 0 Scenario E / section 9): if the caller's canonical primary is github (sub.split(':',1)[0]=='github') AND no OTHER provider is linked -> 400 JSONResponse {reason: cannot_unlink_primary_provider, hint}. New helper _has_other_linked_provider(user_id, primary) reads the caller's OWN provider_tokens.json and returns True iff a provider block keyed != primary exists — the SAME "linked" notion the GET listing uses (_build_gitlab_entry), so the server refusal matches what the Flutter screen renders. github-as-secondary (canonical gitlab:<id>) always unlinks. Used JSONResponse + no decorator status_code (mirrors /merge) so explicit Response status codes win; verified 'github' passes provider_token_store._PROVIDER_RE so no spurious InvalidProvider. DECISION (interpretation): followed the tracker's literal "primary AND no other linked provider exists" (section 1.2 condition) over section 0 Scenario E's stricter "refuse any primary unlink even with secondary linked" — both candidate S28 test names (primary_only_refuses / secondary_succeeds) pass under this reading, and section 1.2/tracker are the most precise testable contract. DECISION (scope, documented in docs/follow_ups.md — the only other changed file): mirrors existing DELETE /gitlab = removes ONLY the token block, NOT the identity-alias row. PRD section 0 Scenario D wants the alias row removed on unlink, but /gitlab predates the alias table and doesn't; adding it to only /github would break the "symmetric to /gitlab" directive. Filed as a follow-up owed by BOTH endpoints (stale alias points only at the user's own canonical -> per-account UX gap, not a cross-user isolation bug). No test file added — that is the NEXT task T-LE-S28 (test_delete_github_primary_only_refuses.py + test_delete_github_secondary_succeeds.py). Overlay-only (AGENTS rule 1). Scope: 1 prod file (+87) + 1 follow-up doc (+30). Next: T-LE-S28.

### iter-029 @ 2026-05-28 15:52
- Task picked: T-LE-S28. Add test_delete_github_primary_only_refuses.py + test_delete_github_secondary_succeeds.py
- Result: success
- Tests: pass (configured cmd no-op exit 0; real verification under .venv-ralph py3.14 [fastapi/pyjwt/httpx]: the two new files = 10 passed in 0.19s)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId brmbg9igad4oz36qjywzz5hl, mode=security, verdict=pass, 0 findings, confidence 1.0)
- Files changed: .pockethands-patches/v0/tests/auth_aliases/test_delete_github_primary_only_refuses.py (NEW), .pockethands-patches/v0/tests/auth_aliases/test_delete_github_secondary_succeeds.py (NEW)
- Commit: (this iter)
- Notes: TEST-ONLY, no production edits — pins the DELETE /api/v1/auth/linked-providers/github contract shipped in iter-028 (linked_providers.unlink_github). Tests follow the established sibling harness (test_merge_abandon.py / tests/gitlab_oauth/test_linked_providers_delete.py): header-only Bearer-decoder fake monkeypatched onto linked_providers.get_user_auth, TestClient mounts linked_providers_router, fake_users_root + provider_token_store seed/read on-disk state (helpers redeclared not imported — trees are not packages). REFUSES file (5 tests): github-primary caller (sub prefix github:) with no other linked provider -> 400 cannot_unlink_primary_provider + hint, across two on-disk shapes (no token file; only a github block); refusal does NOT delete the github block (guard short-circuits before delete_provider_token); auth gate (missing/invalid JWT -> 401) runs ahead of the primary guard. SUCCEEDS file (5 tests): (a) gitlab-primary caller unlinking secondary github -> 204, read()=={}, idempotent on 2nd call; (b) gitlab-primary preserves the gitlab block bit-for-bit (never-clobber, AGENTS rule 3); (c) github-primary WITH gitlab also linked -> 204 (guard's "no other linked" half is false — matches iter-028's documented literal §1.2/tracker reading over §0 Scenario E's stricter reading; read()=={'gitlab': block}); (d) per-user isolation (AC-11) — caller's unlink never touches another canonical's provider_tokens.json. TEST_JWT_SECRET is a labelled non-secret placeholder. Phase 5 DELETE half complete; next: T-LE-S29 (implement GET /api/v1/auth/whoami).

### iter-030 @ 2026-05-28 15:57
- Task picked: T-LE-S29. Implement GET /api/v1/auth/whoami returning canonical, primary_provider, auth_provider (this session), linked_providers list
- Result: success
- Tests: pass (no test cmd configured — exit 0; auth_aliases suite 90 passed under .venv-ralph; scratch whoami validation 4 passed, deleted pre-commit)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId sgnlhyxx4fodtk60yjrv4ik9, verdict=pass, 0 findings)
- Files changed: .pockethands-patches/v0/openhands/server/auth/linked_providers.py
- Commit: (this iter)
- Notes: Added sibling whoami_router (prefix /api/v1/auth — whoami sits OUTSIDE the /linked-providers sub-prefix) + GET /whoami in linked_providers.py. canonical_user_id from _require_user_id (Bearer-only, 401 on missing header); primary_provider = sub prefix; auth_provider/auth_provider_id/login read from the ALREADY-verified JWT via new _jwt_claims_from_request (unverified decode — informational only, never auth/path per §1.1). linked_providers built by _whoami_provider_rows reusing _build_github_entry/_build_gitlab_entry but SYMMETRIC: primary always present (synthesised from sub when no token block yet), secondary iff provider_tokens block exists, primary listed first (AC-F4). Pre-T-LE-S8 JWTs (no auth_provider) degrade: auth_provider->primary, auth_provider_id->canonical. NO production app.py wiring added — follows T-LE-S17 precedent (github_link_router likewise left unwired; wiring deferred). No existing endpoint modified. T-LE-S30 (test_whoami.py) is the next task.

### iter-031 @ 2026-05-28 16:10
- Task picked: T-LE-S30. Add test_whoami.py covering GitHub-primary+linked GitLab, GitLab-primary+linked GitHub, primary-only user
- Result: success
- Tests: pass (configured echo gate exit 0; new test_whoami.py = 6 tests passed in 0.14s under .venv-ralph; isolation gate test_isolation_aliases.py still 5/5 — DoD §10)
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId aqqbrpfnhfevk8ya9m3see5s, verdict=pass, 0 findings)
- Files changed: .pockethands-patches/v0/tests/auth_aliases/test_whoami.py
- Commit: (this iter)
- Notes: Test-only, NO production edits. Mounts linked_providers.whoami_router (/api/v1/auth/whoami, T-LE-S29) on a FastAPI TestClient; monkeypatches get_user_auth with a header-only HS256-verifying Bearer decoder (mirrors test_delete_github_secondary_succeeds idiom); reuses conftest fake_users_root + provider_token_store.set_provider_token to seed per-user blocks. 6 tests: 3 required scenarios + 2 contract guards (auth_provider reflects THIS session not primary — the login-with-either win; 401 without Bearer) + no-token-leak assertion. AC-10 covered. whoami reads auth_provider/auth_provider_id/login via unverified claims read, so mint helper carries those claims.

### iter-032 @ 2026-05-28 16:13
- Task picked: T-LE-F1. Render BOTH provider buttons in the onboarding sign-in step; read available_providers from /api/v1/web-client/config; hide unconfigured providers
- Result: success
- Tests: pass (configured echo gate exit 0; flutter test test/widget_test.dart = 24/24 pass — onboarding regression guard green)
- Lint: pass (configured echo gate exit 0; dart analyze on both touched files = "No issues found!")
- Sentinel: pass (runId aey6eow2mtbcskrqz18vkbfs, verdict=pass, 0 findings)
- Files changed: pockethands/lib/services/web_client_config_service.dart (NEW), pockethands/lib/features/onboarding/steps/github_signin_step.dart
- Commit: (this iter)
- Notes: First Flutter task. NEW web_client_config_service.dart: WebClientConfig (parses available_providers -> hasGitHub/hasGitLab; githubOnly fallback), WebClientConfigService.fetch (best-effort Dio GET, never throws, degrades to githubOnly on any failure/non-2xx/malformed/missing-field), webClientConfigServiceProvider (test-overridable) + webClientConfigProvider (FutureProvider.autoDispose probing kDefaultServerBaseUrl). Gave the service its OWN Dio — api_client.dart is NOT in §5.2 whitelist. Sign-in step now watches the config (maybeWhen data orElse githubOnly so never zero buttons), renders GitHub button when hasGitHub + GitLab button when hasGitLab; generalized _SignInButton with a `provider` display name (GitHub labels preserved verbatim). SCOPE: GitLab button is DISABLED (onPressed null + TODO) — its tap handler is T-LE-F2 (controller.signInWithGitLab), and it only renders when the server advertises gitlab (never in current tests, so UI unchanged). Did NOT touch onboarding_controller.dart (F2) or welcome_step.dart copy (subtitle/hint is F3) — provider buttons live entirely in the sign-in step; kept legacy filename/class per §5.2 lower-touch path. widget_test.dart left unmodified (not in whitelist); confirmed the new FutureProvider degrades to github-only under flutter_test's mock HttpClient with no hangs/teardown errors.

### iter-033 @ 2026-05-28 16:34
- Task picked: T-LE-F2. Add onboarding_controller.signInWithGitLab() mirroring signInWithGitHub(); same flutter_web_auth_2 invocation, different URL
- Result: success
- Tests: pass (no test cmd configured — exit 0; dart analyze on both touched files = "No issues found!")
- Lint: pass (no lint cmd configured — exit 0)
- Sentinel: pass (runId qn9ybbv7t98wghhxhka6gr4h, verdict=pass, 0 findings)
- Files changed: pockethands/lib/core/auth/gitlab_oauth_service.dart (NEW), pockethands/lib/features/onboarding/onboarding_controller.dart
- Commit: 2aef89e
- Notes: Could NOT parameterize/extend GitHubOAuthService — 20+ test files subclass it via both `extends` AND `implements`, so adding a param or field breaks every override. Followed codebase precedent (GitlabLinkService) and made a self-contained GitLabOAuthService hitting /auth/gitlab/login?redirect=oh://auth/callback, reusing GitHubOAuthOutcome + GitHubOAuthService.parseCallback (server's GitLab login callback returns byte-identical ?token=&error= shape — verified in overlay gitlab_oauth.py:910-1033). signInWithGitLab() is a faithful parallel of signInWithGitHub() (JWT-decode → Account upsert → wizard auto-advance). JWT sub is canonical (server alias resolution) so linked users land back in same account. notAllowed switch arm unreachable for GitLab (no allow-list on that path, grep-confirmed) but kept for exhaustiveness. github_signin_step.dart GitLab button is still disabled (onPressed:null) — wiring it to this handler is NOT in F2's scope (F1 left it disabled; the button enable belongs to F3/F4 copy+screen work or a follow-up).

### iter-034 @ 2026-05-28 16:40
- Task picked: T-LE-F3. Update onboarding subtitle + hint copy per §5.4; widget test asserts both buttons + hint paragraph present
- Result: success
- Tests: pass (configured echo gate exit 0; flutter test test/features/onboarding/steps/github_signin_step_test.dart --timeout=60s = 2/2 passed in <1s)
- Lint: pass (no lint cmd configured — exit 0; dart analyze on both touched files = "No issues found!")
- Sentinel: pass (runId jatan16r28r9o9rxmkyxbn5t, mode=quick, verdict=pass, 0 findings, confidence 1.0)
- Files changed: pockethands/lib/features/onboarding/steps/github_signin_step.dart (MODIFIED), pockethands/test/features/onboarding/steps/github_signin_step_test.dart (NEW)
- Commit: (this iter)
- Notes: Copy-only Flutter task on the sign-in step (github_signin_step.dart keeps its legacy name per §5.2 lower-touch path even though it now hosts both providers). THREE copy changes: (1) heading "Sign in with GitHub" -> provider-neutral "Sign in" — DECISION: the step now renders BOTH buttons and the new subtitle is provider-agnostic, so a GitHub-specific heading directly contradicts the copy update; §5.4's mockup has no per-provider heading on this surface. Reversible, tightly coupled to the subtitle change, not unrelated drift. (2) subtitle replaced with verbatim AC-F3 string "Sign in with the provider you used originally — or link a second provider later from Settings." (3) NEW private _SignInHint widget below the buttons = the §5.4 "ⓘ" hint paragraph, a Text.rich with "the provider you used the first time" bolded (inline help link deferred for v1 per §5.4 "link is a no-op"); keyed ValueKey('onboarding-signin-hint') for a stable test handle. Test (github_signin_step_test.dart) named to mirror the source file rather than §5.2's provider_signin_step_test.dart (consistent with the kept-filename decision + the existing steps/ test convention); overrides webClientConfigProvider to advertise ['github','gitlab'] so both FilledButtons render, asserts both buttons + the keyed hint (find.textContaining over the Text.rich plainText) + the AC-F3 subtitle (find.text exact). NO behavioural change. OPEN GAP (NOT this task's scope): the GitLab button is still disabled (onPressed:null) — T-LE-F2 added controller.signInWithGitLab() but never wired the button to it, so AC-F2's "tapping Sign in with GitLab opens flutter_web_auth_2" is not yet satisfied in the UI. F3 is copy-only; F4 targets linked_providers_screen (not onboarding). Flagging here so T-LE-X1/X2 closing audit catches the wiring — it belongs to a follow-up or a re-open of F2, not F3. Server/overlay untouched. Next: T-LE-F4.
