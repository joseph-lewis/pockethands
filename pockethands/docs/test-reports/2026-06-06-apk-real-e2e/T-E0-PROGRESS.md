---
tags: [project-doc, pockethands, apk, e2e, signing, deploy, gocode, ralph]
date: 2026-06-07
status: blocked-on-oauth
iter: 50
---
# T-E0 — APK release signing inside the apk-builder container (progress)

## What T-E0 asks
Run keystore creation (`keytool -genkeypair`) + release signing (`apksigner`)
**inside** the `apk-builder:v1` container (where `flutter build apk` already runs),
because the openhands-app host container ships no JDK/keytool/apksigner. Ship as
`Dockerfile.v57`. **Verify:** a real `POST /api/v1/apk/build` for
`mvr-assist/mvrassist-flutter` reaches `status:success` with a fetchable signed APK.

## State at start of iter-50 (inherited, uncommitted)
A prior iter authored the full v57 fix but left it **uncommitted** in the working
tree and the box was already running it:
- `.pockethands-patches/v0/openhands/server/routes/apk_build.py` — `_default_build_deps`
  now wires `_builder_run` (keytool) and `_sign` (apksigner) as one-shot `apk-builder`
  containers, bind-mounting the keystore secret dir; `BuildDeps.run` → `_builder_run`.
- `.pockethands-patches/v0/Dockerfile.v57` — overlay `FROM …-patches-v56`, smoke-asserts
  the in-container signing markers.
- Live image on the box: **`pockethands-openhands:e3d9abf-patches-v57`** (already deployed).

## Root cause found + fixed THIS iter (deploy-config, on the box)
The v57 **code** was deployed, but signing was still wired wrong at the **deploy** layer:

1. **The effective `ExecStart` is a systemd drop-in, not the run-script.**
   `/home/claude/.config/systemd/user/openhands-app.service.d/v22-env-passthrough.conf`
   redefines `ExecStart=` with an inline `docker run …`. A prior edit had added the apk
   volume mounts + `POCKETHANDS_APK_KEYSTORE` to the **dead** `/home/claude/bin/openhands-app-run.sh`
   (the base-unit ExecStart that the drop-in overrides) — so they never took effect.
   The live container had **no** `/tmp/apk` or `/home/claude/apk-secrets` mount and **no**
   `POCKETHANDS_APK_KEYSTORE` env.
   **Fix (this iter):** added to the drop-in's inline ExecStart, then `daemon-reload` + restart:
   ```
   -v /tmp/apk:/tmp/apk \
   -v /home/claude/apk-secrets:/home/claude/apk-secrets \
   -e POCKETHANDS_APK_KEYSTORE=${POCKETHANDS_APK_KEYSTORE} \
   ```
   Backup: `…/v22-env-passthrough.conf.bak-pre-apk-mounts-iter050`.
   **Verified live:** the running container now shows both mounts + the keystore env
   (`POCKETHANDS_APK_KEYSTORE=/home/claude/apk-secrets/gocode-installer.keystore`).

## The hard blocker that stops verification: expired GitLab OAuth token
A real `POST /api/v1/apk/build` for `mvr-assist/mvrassist-flutter` (gitlab) now fails at
the **`cloning`** stage — **before** signing is ever exercised:
```
remote: HTTP Basic: Access denied. … the password was incorrect or you're required to use
a token instead of a password. If a token was provided, it was either incorrect, expired,
or improperly scoped.
fatal: Authentication failed for 'https://gitlab.com/mvr-assist/mvrassist-flutter.git/'
```
`/api/v1/apk/detect` on the same repo also now returns `installable:false` (empty tree),
consistent with the GitLab API rejecting the token. The v56 `oauth2:TOKEN@` URL form is
correct and deployed; the **token itself is expired/under-scoped**. The build clones with
the operator's own GitLab token from the server `provider_token_store`, refreshed only by a
real **GitLab OAuth sign-in** — a human-only step (guardrails SEED: "the ONLY thing that is
ever human-only is entering credentials / pressing Authorize on a real OAuth provider page").

**This is the same transitive blocker recorded for the whole PRD at iter-48** (the JWT/detect
seam): every remaining task (T-E0…T-E6) needs an authed clone/build, and none is independently
runnable while the GitLab token is dead.

## Open RISK to verify once OAuth is restored (do NOT assume signing works yet)
Signing has **not** been proven end-to-end (the build dies at clone first). One concrete risk:
the daemon is **Docker Desktop** (daemon in its own VM; `docker info` → "Docker Desktop").
The inner `docker run -v {secrets_dir}:{secrets_dir}` for keystore-gen needs a **daemon-visible**
bind source. `/tmp/apk` is proven daemon-visible (real clones land in
`/tmp/apk/github_<id>/<build_id>`), but `/home/claude/apk-secrets`'s visibility to the inner
builder is **unverified** (standalone `docker run` probes from the WSL shell were inconclusive —
that shell's docker client has a broken credential context, so it is not a faithful proxy for
the openhands-app socket path). **Recommendation for the next iter (post-OAuth):** trigger a
real build; if signing fails with `keystore_error`, point `POCKETHANDS_APK_KEYSTORE` at a path
under the proven-shared `/tmp/apk` (e.g. `/tmp/apk/.gocode-secrets/gocode-installer.keystore`)
or otherwise confirm the apk-secrets mount is daemon-visible, then re-verify.

## What to run to close T-E0 (after the operator refreshes the GitLab OAuth token)
```bash
JWT="$(cat ~/.config/openhandapp/e2e_jwt)"
curl -s -X POST -H "Authorization: Bearer $JWT" -H 'Content-Type: application/json' \
  -d '{"repo":"mvr-assist/mvrassist-flutter","gitProvider":"gitlab"}' \
  https://oh.jeltechsolutions.com/api/v1/apk/build         # -> {"buildId":...}
# poll GET …/build/<id>/result until status:success (watch the `signing` stage),
# then GET …/build/<id>/apk and validate (aapt dump badging + sha256).
```

## Honest status
- v57 in-container-signing **code**: shipped + committed + deployed.
- Deploy-config (apk mounts + keystore env in the live drop-in): **fixed + verified live** this iter.
- End-to-end signing **success**: **NOT verified** — blocked at `cloning` by an expired GitLab
  OAuth token (human-only refresh). T-E0 box stays **unchecked**.
