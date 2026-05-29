# PocketHands UX Bug-Fix Batch — Final Verification (T-FINAL)

> **Generated:** 2026-05-30 by Ralph iter-065 (T-FINAL).
> **PRD:** `.ralph/prd.md` — "PocketHands — UX Bug-Fix Batch (2026-05-29 testing pass)".
> **Branch:** `ralph/20260529-213942`.
> **Scope of this iter:** full-suite regression sweep + cross-cutting AC confirmation + per-task journal-verdict roundup. Joseph runs the device/E2E tests in the morning; this report is the precise map of what is code-complete vs. what still needs his hand.

---

## AC-GREEN — build/lint/test gates

| Gate | Command | Result |
|---|---|---|
| Analyze | `cd pockethands && flutter analyze` | **No issues found!** (clean) |
| Test | `cd pockethands && flutter test` | **+1004 — All tests passed!** (82 test files) |

**Note (fixed in this iter):** the first full-suite run surfaced 3 pre-existing problems that prior *scoped* per-task test runs never exercised:

1. **`lib/main.dart:30`** carried a stray `import 'package:flutter/services.dart' show LicenseEntryWithLineBreaks, LicenseRegistry;`. Those symbols are exported by `flutter/foundation.dart` (already fully imported on line 28), **not** by `flutter/services.dart` — so the line was redundant and produced 3 standing analyzer warnings (`unused_import` + 2× `undefined_shown_name`). Removed it; the symbols still resolve via foundation.dart and the protected license-attribution block (lines 125-140) is untouched. `flutter analyze` is now genuinely clean for the first time in this PRD run.
2. **`test/project_list_screen_test.dart`** asserted `queryParameters['provider'] == 'github'` when the caller omits `provider`. The service contract is `String? provider` with no default, using `'provider': ?provider` to **omit** the param when null (server then defaults to GitHub). Stale assertion (predates the optional-provider rework) → updated to assert absence + added a companion test for explicit-provider forwarding.
3. Same file, the **401 widget test** signed the user out at boot: the fake adapter only whitelisted `/api/v1/web-client/config` to 200, but the "Login With Either" PRD added a stronger boot probe `GET /api/v1/auth/whoami`; a blanket 401 hit that probe → durable sign-out → redirect to onboarding → HomeScreen never rendered → the `Projects` button couldn't be tapped. Whitelisted `/api/v1/auth/whoami` to 200 (mirroring the existing config special-case the harness comment already documents as intended). No production code touched for (2)/(3) — pure test-harness drift.

---

## §1 Cross-cutting acceptance criteria (the morning gate)

| AC | Criterion | Status | Evidence / verdict source |
|---|---|---|---|
| **AC-1** | No rendered "self-hosted"/"OpenHands" except `main.dart` license + technical `.openhands/` paths; no billing copy | ✅ **Met (code)** | `rg "self-hosted\|self hosted" lib` = 0 rendered hits; every remaining `OpenHands` hit is the `main.dart` license block, the `settings_hub` attribution lines (legal), `.openhands/` path strings, or code comments. (iter-057 T-1 verdict) |
| **AC-2** | Definitive isolation answer; leaks fixed + isolation pytest; new users start empty | ✅ **Met (verdict + overlay)** | T-2: the 3 test convos are Joseph's own deploy smoke-tests (search route IS user-scoped), so a user-scoped "Delete chat" UI action was added (Active Runs + project detail). T-7v: new users get a fresh empty per-user MemPalace named volume — proven by `test_new_user_isolation.py` (3/3) + `test_per_user_palace_resolution.py` (12). (iter-050/058/059 verdicts) |
| **AC-3** | GitHub row shows login (not number); both rows show real brand logos | ✅ **Met (Flutter + overlay)** | T-3a overlay resolves GitHub login + all-digits Flutter fallback; T-3b `ProviderLogo` widget + `github.svg`/`gitlab.svg` + `flutter_svg`. |
| **AC-4** | Fresh login shows BOTH GitHub + GitLab buttons (when advertised) with real logos; GitLab live | ✅ **Met (Flutter)** | T-5 renders both buttons from `available_providers`, `signInWithGitLab` wired live, `ProviderLogo` on buttons, github-only fallback retained. |
| **AC-5** | Valid login lists owned+shared repos; 403 → "Reconnect <provider>" not "session expired"; "All" merges | ✅ **Met (Mac-side) — affiliation piece DEFERRED to deploy** | Flutter 401/403 split + new `GitRepositoriesProviderNotConnected` state + "All" fan-out: **done** (iter-056). Provider-token persistence: **already-correct**. The upstream `/git/repositories/search` *affiliation*-widening is **closed as `[DEFERRED — upstream/WSL-deploy]`** (oracle-approved Option 1, `Q-20260529T150205Z`, iter-066): it lives ONLY in upstream OpenHands (no overlay file; §0.1 forbids live upstream edits), exact ~3–10 line param change recorded in `docs/test-reports/2026-05-30-followup-t6-upstream-affiliation-deploy-note.md`. No open Mac-side engineering item. |
| **AC-6** | No "Mac"/"launchd"/"Docker" copy; isolated auto-refreshing vault framing | ✅ **Met (Flutter)** | `rg "Mac\|launchd\|Tailscale\|Docker\|OpenHands" lib/features/settings/knowledge_health` = 0 rendered hits (only the `macTailscaleProbe` code identifier + comments remain). (iter-057 T-7 verdict) |
| **AC-7** | Forced non-editable memory rule ON by default; per-user opt-out survives reinstall (server-side) | ✅ **Met (overlay + Flutter)** | T-8: `memory_setting.py` (default-true, never-clobbers siblings, managed system-prompt block) + Flutter Memory toggle. Deploy-time fold documented (multi-user not live yet). |
| **AC-8** | Per-user auto-mine on session end (min.); isolation proven | ✅ **Met (overlay, smallest correct increment)** | T-9: `per_user_mining.py` injective per-user `docker exec` + idle gate; 16 isolation pytests. Full lifecycle wiring is a documented deploy follow-up. |
| **AC-9** | "Default Sentinel Review Model" tile visible + persists | ✅ **Met (Flutter)** | T-10: flipped `featureSentinelReviewProfilePickerProvider` default → true; `default_sentinel_review_profile` round-trips. |
| **AC-10** | GitLab authorize redirects back automatically; timeout on hang | ✅ **Met (overlay already-correct + Flutter)** | T-11: backend 302 mirror already shipped (verified); Flutter added `.timeout(authTimeout)` around `FlutterWebAuth2.authenticate` in both GitLab services. |
| **AC-11** | Friendly Resume prompt, no raw API string | ✅ **Met (Flutter)** | T-12: `isPausedSandboxError` detection → friendly message + "Resume" action; no API paths/verbs in copy. |

---

## Per-task journal verdicts (PRD §4)

| Task | Verdict |
|---|---|
| T-0 | recon baseline recorded |
| T-1 | fixed-flutter (branding) |
| T-2 | isolation-verdict (own data) + fixed-flutter (Delete chat UI) |
| FOLLOW-UP(T-2) | fixed-flutter (Delete chat on project detail) |
| T-3a | fixed-flutter+overlay (GitHub login resolution + all-digits fallback) |
| T-3b | fixed-flutter (real brand logos, `ProviderLogo`) |
| T-4 | fixed-flutter (sync copy + neutral empty-state) |
| T-5 | fixed-flutter (GitLab onboarding button live + logos) |
| T-6 | fixed-flutter (401/403 split) + backend already-correct |
| **FOLLOW-UP(T-6)** | **DEFERRED — upstream/WSL-deploy (closed iter-066, oracle Option 1).** Upstream-only affiliation widening; §0.1 fence; no overlay file. Exact param change → `docs/test-reports/2026-05-30-followup-t6-upstream-affiliation-deploy-note.md`. Applied by Joseph at next WSL deploy; no open Mac-side item. |
| T-7 | fixed-flutter (isolated-vault copy) |
| T-7v | isolation-verdict (new users empty + isolated) |
| FOLLOW-UP(T-7v) | fixed-overlay (per-user palace-path resolution) |
| T-8 | fixed-flutter+overlay (memory rule + `memory_enabled`) |
| T-9 | fixed-overlay (per-user auto-mine increment; lifecycle wiring deferred to deploy) |
| T-10 | fixed-flutter (Sentinel model tile visible) |
| T-11 | backend already-correct + fixed-flutter (auth timeout) |
| T-12 | fixed-flutter (friendly Resume prompt) |
| T-FINAL | **this iter** — analyze clean + 1004 tests green; ACs confirmed above |

Every task carries a verdict. **All tracker boxes are now checked** — FOLLOW-UP(T-6) (upstream repo-search affiliation widening) was closed iter-066 as `[DEFERRED — upstream/WSL-deploy]` per oracle Option 1: it is fenced out of the overlay by PRD §0.1, and the exact deploy-time param change is recorded in `docs/test-reports/2026-05-30-followup-t6-upstream-affiliation-deploy-note.md`. There is no open Mac-side engineering item; the loop completes clean.

---

## Deploy follow-ups (overlay shipped, not yet live — multi-user not enabled; `OPENHANDS_ALLOWED_GITHUB_LOGINS=joseph-lewis` only)

- **T-8** — fold `compose_global_system_prompt(...)` into the conversation-init system-prompt assembly; confirm the reconciler deprovisions the memory MCPs for memory-disabled users.
- **T-9** — call `mine_on_session_end(user_safe_id)` at the conversation terminal/idle transition + a periodic idle job gated by `should_mine_on_idle(...)`.
- **FOLLOW-UP(T-7v)** — set `OH_MEMPALACE_PER_USER_PALACE_TEMPLATE` when multi-user goes live.
- **FOLLOW-UP(T-6)** — widen upstream `/git/repositories/search` affiliation (`affiliation=owner,collaborator,organization_member` / GitLab `membership=true&min_access_level=10`) on the WSL build image at deploy time. Full runbook: `docs/test-reports/2026-05-30-followup-t6-upstream-affiliation-deploy-note.md`.
