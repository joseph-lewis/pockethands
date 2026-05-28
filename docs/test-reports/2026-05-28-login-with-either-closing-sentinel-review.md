# Closing Sentinel Review — Login With Either (GitHub OR GitLab)

**Task:** T-LE-X1 (PRD `docs/POCKETHANDS_AUTH_LOGIN_WITH_EITHER.md` §8 DoD item 5).
**Date:** 2026-05-28
**Reviewer:** Sentinel MCP (project `OpenHandApp`, id `h3yq8ppkvheqk7o2dt3unn9c`).
**Scope:** The §5 file whitelist of the Login-With-Either PRD, committed across
`1f4edc0^..HEAD` (44 iterations). Test files are excluded from the review scope
(verification artifacts, separately green); each task also passed its own
per-iter Sentinel review during implementation.

## Verdicts

| runId | mode | scope | verdict | confidence | findings |
|---|---|---|---|---|---|
| `ar4rm44fiepi1uijrrpue0di` | release_gate | All 19 T-LE production files (Python overlay + Flutter lib) via repoPath + changedFiles | **pass** | 1.0 | 0 |
| `sjygu2fbj56jbo2zkwcyq14e` | security | `identity_aliases.py` (P0 alias table) with inline diff content | **pass** | 1.0 | 0 (triage risk=high, escalate=true) |

**Aggregate verdict: PASS.** Zero Critical/Warning/Info findings across both
runs. No false-positives to dismiss; no `sentinel_record_feedback` required
(nothing to confirm or wave off).

## Files in review scope (production only)

Server overlay (`.pockethands-patches/v0/openhands/server/auth/`):
`identity_aliases.py`, `github_link.py`, `github_oauth_user_auth.py`,
`gitlab_oauth.py`, `linked_providers.py`, `README.md`,
`templates/oauth_success.html`.

Flutter (`pockethands/lib/`): `core/auth/auth_controller.dart`,
`core/auth/gitlab_oauth_service.dart`, `core/auth/jwt_bootstrap_validator.dart`,
`features/onboarding/onboarding_controller.dart`,
`features/onboarding/steps/github_signin_step.dart`,
`features/settings/linked_providers/{gitlab_link_service,linked_providers_controller,linked_providers_screen,linked_providers_service}.dart`,
`features/settings/linked_providers/widgets/merge_dialog.dart`,
`services/auth/whoami_service.dart`, `services/web_client_config_service.dart`.

Excluded from scope (cross-PRD drift on the shared branch, not T-LE):
`pockethands/lib/main.dart`, `settings_hub/settings_hub_screen.dart` (both from
the licensing-attribution chore commit `18ed6b5`).

## Isolation invariants confirmed (AGENTS.md rule 3 / PRD §1.1, §1.3)

The security-mode run inspected the actual `identity_aliases.py` diff and the
release-gate run had full file access via `repoPath`. The P0 invariants hold:

1. `resolve_canonical()` returns the aliased canonical or the candidate itself —
   never a third account on a missing row.
2. Corrupt/unparseable alias file raises `IdentityAliasCorruptedError` (hard
   error → callers map to 503); never a silent empty/`None` fallback.
3. `link()` refuses self-aliases (`provider_id == canonical`) — no circular alias.
4. Reads take `fcntl.LOCK_SH`, writes take `LOCK_EX` across the whole
   read-mutate-write; durable write is in-place `seek/truncate/write/fsync`
   (NOT `tmp+rename`, which would void the `flock` and lose a concurrent row).
5. Backups are `0o600`, rotated to keep the newest 10.
6. The lookup/resolve helpers are plain internal module functions — never
   registered as an HTTP route.

## DoD §8.5 status

Satisfied: the closing Sentinel review verdict is **pass**. No critical findings
to document/dismiss.
