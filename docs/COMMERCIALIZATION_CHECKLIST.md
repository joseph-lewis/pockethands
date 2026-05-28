---
tags: [project-doc, pockethands, licensing, commercialization]
date: 2026-05-28
status: complete
---
# PocketHands Commercialization Checklist

This file is the auditable record of the OpenHands-derived-bundling
compliance work done on **2026-05-28** to prepare PocketHands for paid /
commercial release. It captures both **what was done in code** and
**what remains for you to do operationally** (registering a trademark,
incorporating a company, etc.) before you ship a paid build.

It is intended to be re-read on every major version bump so the
attribution stays accurate as the OpenHands upstream pin moves forward.

## Summary

| # | Item | Status | Where |
|---|------|--------|-------|
| 1 | Audit overlay for `enterprise/`-derived code | ✅ done (2026-05-28) | this file, "Audit A" |
| 2 | Verify no `openhands.enterprise` imports anywhere | ✅ done (2026-05-28) | this file, "Audit A" |
| 3 | Verify no stripped upstream copyright headers | ✅ done (2026-05-28) | this file, "Audit B" |
| 4 | Master attribution document | ✅ written | `docs/THIRD_PARTY_LICENSES.md` |
| 5 | Overlay-tree ownership notice | ✅ written | `.pockethands-patches/v0/NOTICE.md` |
| 6 | In-app OpenHands MIT notice via `LicenseRegistry` | ✅ wired | `pockethands/lib/main.dart` |
| 7 | User-visible "Open-source Licenses" entry | ✅ wired | Settings → About in `settings_hub_screen.dart` |
| 8 | Name / branding check ("PocketHands" vs OpenHands) | ✅ reviewed | this file, "Naming and trademarks" |
| 9 | Trademark registration for "PocketHands" | ⬜ TODO (you) | external — USPTO/IPONZ/etc. |
| 10 | Company formation / privacy policy / ToS | ⬜ TODO (you) | external — legal counsel |
| 11 | Sentinel sweep over the post-2026-05-28 diff | ⬜ TODO | after the current Ralph loop finishes |

## Audit A — `enterprise/` tree isolation

OpenHands' repository carries a **dual license**: the root MIT license
covers everything except `enterprise/`, which is governed by the
[PolyForm Free Trial 1.0.0](https://polyformproject.org/licenses/free-trial/1.0.0/)
license that restricts commercial redistribution.

PocketHands ships nothing from `enterprise/`. To verify on any future
release, run these from the repository root:

```bash
# 1. Path-string references to the enterprise tree in overlay code.
grep -ril "enterprise" .pockethands-patches/v0/ \
  | grep -v "__pycache__" \
  | grep -v "mypy_cache"

# 2. Any Python import path starting with openhands.enterprise.
grep -rln "from openhands.enterprise\|import openhands.enterprise" \
  . --include="*.py"

# 3. Any path-string reference to /enterprise/ across the whole repo.
grep -rln "/enterprise/" . \
  --include="*.py" --include="*.dart" --include="*.md"
```

### Run results (2026-05-28)

```
# 1: returned two files
.pockethands-patches/v0/openhands/server/auth/github_link.py
.pockethands-patches/v0/openhands/server/auth/README.md
```

Both hits inspected manually:

- `github_link.py:111` — a docstring comment saying "GitHub Enterprise is
  out of scope per PRD §0". This refers to GitHub Enterprise Server (a
  Microsoft product, no relation to OpenHands `enterprise/`).
- `auth/README.md:50` — documents the `AuthType.ENTERPRISE_SSO` enum
  value, which is an MIT-licensed enum in OpenHands' regular auth
  module, not a reference to the enterprise tree.

Both are false positives. **No enterprise-tree code is bundled.**

```
# 2: zero results
# 3: zero results (after filtering false positives above)
```

### Why this matters

Even a single `from openhands.enterprise.X import Y` would taint the
build with PolyForm Free Trial 1.0.0 terms, which would block paid
distribution and limit use to 30 days/year. Keeping this audit clean
is the single most important commercialization invariant.

### Repeat this audit when

- Pinning a new upstream OpenHands commit.
- Accepting a Ralph-generated overlay patch that touches imports.
- Any time someone says "let me just borrow this one function from
  enterprise" — the answer is always no, and this audit is how you
  prove it.

## Audit B — Upstream copyright headers preserved

MIT requires that the original copyright notice and the license text be
included in "all copies or substantial portions of the Software."

OpenHands' upstream Python files **do not** carry per-file copyright
headers; the project relies on the single repo-root `LICENSE` file to
convey the MIT terms (verified against
[`openhands/server/app.py`](https://raw.githubusercontent.com/All-Hands-AI/OpenHands/main/openhands/server/app.py)
on 2026-05-28). There is therefore no per-file header for PocketHands
to "preserve" — but PocketHands satisfies the MIT attribution obligation
at the bundle level via:

- `docs/THIRD_PARTY_LICENSES.md` §1 (the master document).
- `.pockethands-patches/v0/NOTICE.md` (the overlay-tree ownership notice).
- In-app `LicenseRegistry` entry registered in `main.dart` so users see
  the notice in Settings → About → Open-source Licenses.

### What to do if upstream adds per-file copyright headers later

If a future OpenHands upstream commit introduces per-file copyright lines
(e.g. for SPDX compliance), PocketHands MUST preserve them when copying
those files into the overlay. The rebuild script should be updated to
detect missing headers in copied files; until then, this is a manual
check on the upstream `git diff` between the previously-pinned commit
and the new one.

## Audit C — In-app license surface works

To verify the in-app surface after any `flutter clean` / dependency
change, on a running app:

1. Open the PocketHands app.
2. Tap the gear / Settings icon → **About** section.
3. Tap **Open-source Licenses**.
4. Confirm that **OpenHands (server runtime, MIT)** appears as one of
   the listed packages alongside the auto-discovered Dart packages.
5. Tap into it and verify the MIT text matches `docs/THIRD_PARTY_LICENSES.md`
   §1.2 verbatim.

If the OpenHands entry is missing, `_registerThirdPartyLicenses()` in
`pockethands/lib/main.dart` is not being called — most likely because
the app is being launched through a test harness that doesn't call
`main()`. The user-facing release build always calls `main()`, so this
should never affect production.

## Naming and trademarks

### "PocketHands" — is the name a problem?

**Short answer: low risk, with a couple of caveats.**

| Risk vector | Assessment |
|---|---|
| Trademark collision with OpenHands | LOW. "OpenHands" and "PocketHands" share the suffix "Hands" but the prefix is distinctive and the visual gestalt is different. Trademark law looks at the mark as a whole, not isolated syllables; "Pocket" + "Hands" is descriptive of "the AI agent in your pocket" and doesn't trade on OpenHands' goodwill. |
| Trademark collision with other parties | LOW–MODERATE. A UK-incorporated company "Pocket Sized Hands Limited" (SC557798) exists but operates in video-game publishing, not developer tooling. They are unlikely to challenge a developer-tools mark in a different class. There is no registered USPTO mark for "PocketHands" as of 2026-05-28 (verify before filing). |
| Trademark dilution / passing off | LOW. PocketHands does not use the 👐 logo, OpenHands' purple/teal color scheme, or any tagline derived from theirs. Our wordmark is two-word compound styled "PocketHands". |
| Confusing similarity (consumer confusion) | LOW. Users searching for OpenHands are looking for the OSS server; PocketHands is a mobile client that sits on top of it. The "PocketHands is built on OpenHands" framing makes the relationship clear and accurate. |

### What is not an issue

- Using the name "OpenHands" descriptively in marketing copy
  ("PocketHands works with self-hosted OpenHands", "Powered by OpenHands",
  "Built on OpenHands") is **nominative fair use** — explicitly permitted
  under US trademark law for accurately naming someone else's product.
- Linking to OpenHands docs (`docs.all-hands.dev` / `openhands.dev`) is
  fine and is what the in-app About → OpenHands Docs row already does.

### What you SHOULD avoid

- Don't use the **👐 emoji or logo** as part of PocketHands branding.
- Don't use **"OpenHands Mobile"**, **"OpenHands for Phone"**, or any
  framing that implies PocketHands is an official OpenHands product.
- Don't copy OpenHands' marketing typography or color palette wholesale.

### Recommendation

The name "PocketHands" is fine to ship under. Before you start paid
distribution, file a **standard-character word-mark trademark
application** for "PocketHands" in your home jurisdiction's class for
"downloadable mobile application software" (USPTO class 9, or your
local equivalent). This protects you from a later third-party showing
up to claim the name and is a one-time cost (~USD 300-400 for the USPTO
filing fee itself).

## Operational TODO — your homework before launch

These are not code changes; they need you, a lawyer, and/or your
accountant. Listed in suggested order:

1. **Decide on the legal entity.** "JelTech Solutions" is the assumed
   entity throughout `THIRD_PARTY_LICENSES.md` / `NOTICE.md` / the
   in-app About text. If the actual selling entity will be something
   else (a new LLC, a sole-trader trading name, etc.), update those
   three places before the first paid build.
2. **File the "PocketHands" word mark** in your primary market's
   trademark office. USPTO class 9 ("downloadable mobile application
   software") covers a Flutter app. NZ users would file with IPONZ
   under class 9 as well; AU users with IP Australia.
3. **Write the EULA / Terms of Service.** Customers paying for
   PocketHands need a contract — at minimum: licensing scope ("one
   account per person"), data ownership ("your code stays yours"),
   limitation of liability, governing law. Get a lawyer to draft a
   template you can reuse per release.
4. **Write the privacy policy.** PocketHands handles GitHub / GitLab
   OAuth tokens and JWTs — that triggers privacy-policy obligations in
   most jurisdictions (GDPR if any EU user; NZ Privacy Act 2020 in NZ;
   CCPA if any California user). Cover: what you collect, why, where
   it's stored (your WSL box, Tailscale, Caddy), who has access,
   retention period, how to delete.
5. **Decide what's free vs paid.** If PocketHands is a one-time
   purchase, MIT is no obstacle. If it's SaaS, MIT still allows it. If
   you offer a free tier + paid tier, MIT still allows it. The only
   licensing question is the one we already answered: don't bundle
   `enterprise/`.
6. **Set up an attribution page on your marketing site.** Mirror the
   text of `docs/THIRD_PARTY_LICENSES.md` on
   `https://jeltechsolutions.com/pockethands/attribution` or similar.
   This is belt-and-braces — the in-app `LicensePage` is the primary
   surface — but having the same text on the public web is a nice
   accountability signal to anyone (including All Hands AI) verifying
   you're complying.
7. **Run a Sentinel sweep over the post-2026-05-28 diff.** Once the
   current Ralph loop finishes the linked-identities epic, run:
   ```
   sentinel_review --gitDiff db0fb23..HEAD \
                   --taskPrompt "LINKED_IDENTITIES_GITLAB_LOGIN PRD" \
                   --agentSummary "Auth/identity epic 32+ commits; need second-opinion before commercial release"
   ```
   Auth code is the highest-risk path for commercialization — a JWT
   leak or per-user isolation break in a paid product is a much worse
   incident than in a hobby project.

## Re-audit cadence

| Trigger | Re-run |
|---|---|
| Bumping the pinned OpenHands upstream commit | Audits A + B |
| Adding new Dart packages to `pubspec.yaml` | Audit C (the auto-discovery picks them up — just verify) |
| Adding new Python packages to the overlay (avoid this — overlay should reuse upstream's deps) | Audit A + extend `THIRD_PARTY_LICENSES.md` §3 |
| Forking PocketHands UI to a new platform (iOS app, desktop) | Verify `_registerThirdPartyLicenses()` still runs in `main()` for that platform |
| Major release / paid GA launch | All three audits + Sentinel sweep + operational TODO review |

## Why this document exists

Because in two years, when PocketHands has paying customers and someone
asks "are you sure you can sell this — it's built on an open-source
project?", you can hand them this document, walk them through the
audits with `grep` in real time, and say "yes, here's the proof".

That confidence — backed by code, not vibes — is what commercialization
actually requires.
