# PocketHands Server Overlay — NOTICE

This directory (`.pockethands-patches/v0/`) is the **PocketHands server
overlay** — files that are layered on top of a pinned upstream
[OpenHands](https://github.com/OpenHands/OpenHands) checkout during the
PocketHands server build. The rebuild script copies these files over
the upstream tree before the server image is assembled.

## Ownership and licensing

The overlay contains two kinds of file:

1. **PocketHands-authored new files** placed into the `openhands.*` Python
   package namespace so they can be imported alongside upstream OpenHands
   code (e.g. `openhands/server/auth/github_link.py`,
   `openhands/app_server/ralph_runner_profile.py`,
   `openhands/runtime/tools/ralph.py`, etc.). These files are
   **Copyright © 2025–2026 JelTech Solutions** and are part of the
   PocketHands commercial product. They are NOT MIT-licensed and are NOT
   contributed back to upstream OpenHands.

2. **Modified copies of upstream OpenHands files** where a small patch was
   needed to make PocketHands work. These files retain their original
   MIT license (OpenHands, formerly All Hands AI). PocketHands' edits are
   delivered as overlay replacements rather than in-place modifications
   so the licensing boundary stays auditable: any file present here is a
   PocketHands-managed version, but the **license that governs the file
   is determined by whether the same path also exists in the pinned
   upstream OpenHands checkout** at build time.

The full third-party attribution lives in
[`/docs/THIRD_PARTY_LICENSES.md`](../../docs/THIRD_PARTY_LICENSES.md) at
the PocketHands repository root.

## What is explicitly NOT in this overlay

No code from the upstream `OpenHands/enterprise/` directory is bundled,
modified, or otherwise redistributed by PocketHands. The OpenHands
enterprise tree is governed by the
[PolyForm Free Trial 1.0.0 license](https://polyformproject.org/licenses/free-trial/1.0.0/),
which restricts commercial distribution; PocketHands is a commercial
product and therefore deliberately stays clear of that tree.

This invariant is enforced by the rebuild script and verified by:

- A repo-wide grep for `openhands.enterprise` imports (zero hits).
- A manual audit of every overlay subtree
  (`agent_provisioning/`, `app_server/`, `runtime/`, `server/`) confirming
  no enterprise-path imports or copy-paste.
- See `docs/COMMERCIALIZATION_CHECKLIST.md` "Audit A" for the auditable
  commands.

## Trademarks

"OpenHands" and the 👐 logo are trademarks of the OpenHands project /
All Hands AI. PocketHands uses the name "OpenHands" descriptively — to
refer to the upstream project and its documentation — and does not use
the 👐 logo, the OpenHands wordmark, or any branding that would imply
official affiliation or endorsement.

"PocketHands" is a trademark of JelTech Solutions.
