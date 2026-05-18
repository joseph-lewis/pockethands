---
iter: 1
task: "[ ] Install Docker in WSL, get OpenHands container running on `:3000`"
asked_at: 2026-05-18T11:44:38Z
severity: blocking
---
# Question

The first 11 unchecked tracker tasks (M1 in PRD §8) are *server-side ops* on a remote
Windows + WSL host (`MVRAdmin@100.74.102.102` via Tailscale, `wsl -d Ubuntu-24.04 --user claude`)
— installing Docker, pulling images, writing systemd units, configuring nginx, creating
GitHub OAuth apps, manually verifying multi-user isolation in a real browser, etc.
None of these can be performed (let alone verified by `flutter test` / `flutter analyze`)
from this autonomous Flutter sandbox. Should the loop SKIP M1 entirely and start at
M2 (`flutter create pockethands`)?

## Context

- `.ralph/tracker.md` lines 1–11 (the M1 block) — all server / OAuth / nginx / DNS work.
- `.ralph/prd.md` §3 ("Server install") and §8 "M1 — Server up, reachable, and multi-user" — written as human-operator instructions ("Install on the WSL Ubuntu 24.04 distro… run these in order", "From github.com → Settings → Developer settings → OAuth Apps → New OAuth App").
- `.ralph/prd.md` §11 ("What to tell the next AI agent picking this up") explicitly says "We're starting the PocketHands Flutter app" and assumes M1 is already provisioned externally before the Flutter agent begins.
- `.ralph/config.json` → `commands.test = "flutter test"`, `commands.lint = "flutter analyze"`. Both gates only make sense once a Flutter project exists.
- No SSH key, no `sshpass`, no Tailscale identity, no Windows admin creds are present in this sandbox. Even if I had them, a server-side install can't be committed to this repo.
- The oracle has already pre-answered a question about `[ ] Riverpod, go_router, dio set up` (task #13), which strongly implies the loop is intended to begin Flutter work.

## Options I considered

1. **Mark M1 tasks (lines 1–11) as out-of-scope-for-the-loop and let the human flip those checkboxes by hand once the server is actually provisioned.** Next loop iteration would then pick `[ ] flutter create pockethands`. The loop never touches server infra. *Concretely:* the oracle's answer here should authorize the loop driver (or a one-off scripted commit) to flip those 11 boxes to `[x]` with a short note in the journal, OR to comment-replace them with a single `<!-- M1 server-ops handled out of band by human operator -->` marker. The loop then proceeds at M2.
2. **Stop the loop entirely with `RALPH_BLOCKED` and require the human to do M1 before re-starting the loop, leaving the tracker untouched.** Server work happens, human ticks the 11 boxes manually, loop restarts. Lots of dead iters in the meantime if the loop keeps spawning.
3. **Have the loop attempt the server work** (write a `scripts/install-openhands.sh` and commit it; let the human run it). Tracker boxes get checked when the *script is committed*, not when it's executed. Risk: confuses "done" semantics; `flutter analyze` still passes vacuously.

## My default guess (if forced)

Option 1. The PRD treats M1 as human-operator work (§11 says "We're starting the PocketHands Flutter app… start at milestone M1 unless the build plan says otherwise" but M1 itself is server install — the Flutter agent cannot start it). Authorize the loop to skip M1 by flipping those 11 boxes externally (or replacing them with a single done-marker line), so the next iteration picks `[ ] flutter create pockethands` and real Flutter work begins. Server-side patches in §5 (the GitHub OAuth provider, etc.) live in a different repo / forked OpenHands tree, not in this Flutter repo, so they don't belong in this loop's tracker either.
