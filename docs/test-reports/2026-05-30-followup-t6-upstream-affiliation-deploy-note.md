# FOLLOW-UP (T-6) — Upstream repo-search affiliation widening (deploy note)

**Date:** 2026-05-30
**Status:** `[DEFERRED — upstream/WSL-deploy]` — closed in the Ralph loop by oracle-approved Option 1 (question `Q-20260529T150205Z-iter66-T6-followup-upstream-affiliation`).
**Owner of the remaining action:** Joseph, at the next WSL deploy.
**Mac-side engineering:** none remaining (the Flutter side of T-6 shipped in iter-056; this is the upstream param-only piece).

---

## Why this is a deploy note, not an overlay edit

The repo-enumeration route `/git/repositories/search` — and the GitHub/GitLab services that back it — live ENTIRELY in **upstream OpenHands** (`openhands.app_server.integrations.{github,gitlab}`). They materialize only at WSL build time inside the container image; on the Mac, `importlib.util.find_spec('openhands')` returns `None` (confirmed iter-061 via a full-filesystem `find /`), and there is NO overlay shadow file under `.pockethands-patches/v0/openhands/...`.

PRD §0.1 rule 1 forbids editing live upstream paths — backend changes go ONLY into the overlay. With the upstream source absent from disk, authoring a faithful overlay "modified-copy" is impossible and a from-scratch route re-implementation would be unbounded invention. So the bounded, correct close-out is: record the exact param change here and apply it at deploy time on the build image.

**Not a security/isolation concern:** widening affiliation only surfaces repos the **caller's own** OAuth token already grants. No cross-user leak; no change to `OPENHANDS_ALLOWED_GITHUB_LOGINS` (stays `joseph-lewis`).

---

## The exact bounded change (apply on the WSL build image, NOT on the Mac)

### GitHub
In the GitHub repo-search service backing `/git/repositories/search`, set the GitHub REST `affiliation` query param to:

```
affiliation=owner,collaborator,organization_member
```

so collaborator repos and org-member repos are returned, not just owned repos. (GitHub's default when `affiliation` is omitted is already `owner,collaborator,organization_member`, so the practical fix is to ensure the call does NOT narrow it to `owner` — i.e. either omit the param or pass the full triple explicitly.)

### GitLab
In the GitLab projects-listing call backing the same route, set:

```
membership=true
min_access_level=10
```

- `membership=true` → return projects the user is a member of (shared / group / org projects), not just owned.
- `min_access_level=10` → Guest and above. Raise to `20` (Reporter) if Joseph wants to exclude guest-only projects.

### Location & apply steps
- **File area:** upstream `openhands.app_server.integrations.github` and `...integrations.gitlab` services on the WSL build image (NOT present on the Mac).
- **Diff size:** ~3–10 lines total across the two service calls (param additions/normalisations).
- **Apply per the v22 runbook** (`docs/POCKETHANDS_WSL_DEPLOY_2026-05-28.md`): edit on the build image, rebuild the image, then `systemctl --user restart openhands-app`. Snapshot env files first per the standard runbook caution.

---

## Verification after deploy

1. Sign in as a user who is a **collaborator** (not owner) on at least one GitHub repo and a **member** (not owner) of at least one GitLab group/project.
2. Open Projects → "All" provider filter.
3. Confirm shared/org/collaborator repos now appear in the repo-search results (previously only owned repos showed → the "No repositories found" symptom from screenshot #12).

---

## Future option (out of scope for this loop)

If Joseph later wants this overlay-managed instead of a deploy-time param: the prerequisite is making the upstream `app_server.integrations` source reachable on the Mac (pip-install / checkout) so a faithful ≤3-file overlay modified-copy can be authored per NOTICE.md. That is a future PRD item, not this loop's scope.
