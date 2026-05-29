---
tags: [project-doc, pockethands, deploy, portable, aws, docker, transcription, whisper, server-agnostic]
date: 2026-05-30
status: reference
companion_of: POCKETHANDS_WSL_DEPLOY_2026-05-28.md
---
# PocketHands — Portable Deploy (host this on ANY server)

> **Purpose.** Stand up the **entire** PocketHands OpenHands server on a fresh
> Linux/Docker host — home box, a rented VPS, or AWS — so the move is *seamless*:
> the voice-input / Whisper transcription feature (and everything else) comes along
> automatically with **zero re-plumbing**. This is the companion to
> `docs/POCKETHANDS_WSL_DEPLOY_2026-05-28.md`: that doc is the canonical **WSL/home-box**
> flow; THIS doc is the **server-agnostic / cloud** flow. AWS is the worked example,
> but every step applies to any Linux host that runs Docker. Where the mechanics are
> identical to the WSL flow, this doc **references** it rather than duplicating it.

> **Implements PRD §9** of `POCKETHANDS_VOICE_INPUT_WHISPER_PLAN.md` (task T11 /
> acceptance criterion: *"Moving to a new server = same overlay + env vars;
> transcription works with no extra code (self-deploy verified)."*).

---

## §0 — Why the move is a no-op (the portability guarantee)

The transcription subsystem — and the PocketHands server patches generally — are
**server-agnostic by construction**. Nothing host-specific is hand-installed; a new
host gets everything from this repo's overlay + an env file.

1. **It ships as an overlay in THIS git repo.**
   `.pockethands-patches/v0/openhands/server/transcription/` (`router.py`,
   `backends.py`, `context.py`, `dictionary.py`) plus the one-line router wiring in
   `.pockethands-patches/v0/openhands/app_server/app.py`. Any host that runs the
   standard rebuild (`FROM` pinned OpenHands → `COPY patches/v0/...` → `docker build`)
   bakes it into the image. There is **nothing** on the home box a new server wouldn't
   get from the repo.

2. **All host-specific behaviour is env-var driven** (see the manifest in §3). Backend
   choice, API keys, post-process toggle, max-seconds, model name, and the per-user
   state root are ALL environment variables. No transcription code references a
   particular host.

3. **Per-user state is path-namespaced** under a single state root
   (`<state_root>/users/<user_safe_id>/transcription_dictionary.json`, default
   `~/.openhands`, overridable via `POCKETHANDS_TRANSCRIPTION_STATE_DIR`). Mount a
   persistent volume at the state root on the new host and every per-user artifact —
   chats, settings, MCP config, **and transcription dictionaries** — travels together.

### Self-deploy verification (how this AC was proven, no live host needed)

The "works with no extra code on a new server" claim is verified statically in-repo —
no real phone, no live box, sandbox-runnable:

```bash
# 1. No host name / IP / home-box path is baked into the transcription overlay:
grep -rnE "100\.74\.102\.102|oh\.jeltechsolutions|/home/claude|jeltechsolutions|localhost|127\.0\.0\.1|wsl|WSL" \
  .pockethands-patches/v0/openhands/server/transcription/        # → no matches

# 2. Backend, keys, paths, toggles are ALL env-driven (no hardcoded secrets/hosts):
grep -nE "os\.environ\.get" \
  .pockethands-patches/v0/openhands/server/transcription/*.py     # backend, keys, state dir, toggles

# 3. The runtime backend swap is zero-code-change (env flip only) and secrets are
#    env-only — guarded by the committed regression test:
python3 -m pytest .pockethands-patches/v0/tests/transcription/test_no_secrets_committed.py -q
```

All three pass today. Because the only host-capability-dependent path is the opt-in
`local` faster-whisper backend (§5), the **default `groq` path is a pure HTTP call —
byte-identical on a `t3.micro` and on the home box.**

---

## §1 — Prereqs on the new host

| Need | Notes |
|---|---|
| **Docker** (+ Compose or a process supervisor) | Engine ≥ 24. On AWS: ECS/Fargate, or a single EC2 + systemd. |
| **A domain + TLS** | Caddy (auto-HTTPS) on a single box, or an ALB/CloudFront cert on AWS. The app itself serves plain HTTP; TLS terminates at the proxy/LB. |
| **GitHub OAuth app callback pointed at the new host** | Update the OAuth app's callback URL to `https://<new-host>/...` (the same path the WSL flow uses). OAuth login breaks until this points at the new origin. |
| **JWT signing secret** | The same secret the existing server uses for session JWTs, carried over as an env var (so existing sessions/tokens validate). New deployment = generate one and keep it stable. |
| **Persistent volume for per-user state** | Mounted at the OpenHands state root (§4). EBS on AWS, a docker named volume / host bind-mount elsewhere. |
| **(Optional, `local` backend only)** ffmpeg + `faster-whisper` + CPU/GPU | Only if you flip `POCKETHANDS_TRANSCRIPTION_BACKEND=local`. The default `groq` needs none of this. |

---

## §2 — Bring the image to the new host

Two supported paths — pick one. Both yield the same running image.

### (a) Rebuild from this repo's overlay on the new host (no registry needed)

Mirror the WSL flow (`POCKETHANDS_WSL_DEPLOY_2026-05-28.md §4–5`), just on Linux/AWS
instead of WSL:

1. Get this repo onto the host (git clone or rsync the `.pockethands-patches/v0/` tree).
2. New `Dockerfile.v<N>`:
   ```dockerfile
   FROM <pinned-openhands-base-or-prior-pockethands-tag>
   # PocketHands voice-input transcription overlay (server-agnostic):
   COPY patches/v0/openhands/server/transcription/ /app/openhands/server/transcription/
   COPY patches/v0/openhands/app_server/app.py     /app/openhands/app_server/app.py
   # (every other PocketHands overlay COPY line, same as the WSL Dockerfile)
   # For the LOCAL whisper backend ONLY (skip for groq/openai):
   #   RUN apt-get update && apt-get install -y ffmpeg && pip install faster-whisper
   RUN find /app/openhands/server/transcription -name '__pycache__' -type d -prune -exec rm -rf {} +
   ```
3. `docker build -t pockethands-openhands:<sha>-patches-v<N> .`

### (b) Push a built image to a registry, pull on the new host

1. On any builder, build the image as in (a).
2. `docker tag ... <ecr-or-ghcr>/pockethands-openhands:<sha>-patches-v<N>` and push.
3. On the new host, `docker pull <...>` — no source checkout needed there.

> AWS note: ECR for the image; ECS/Fargate task def or `docker pull` on EC2 to run it.

---

## §3 — The full env-var manifest

Inject every **secret** at `docker run` / task-launch time (SSM Parameter Store /
Secrets Manager on AWS; a `chmod 600` env file on a single box). **NEVER bake a secret
into the image or commit one** (AGENTS.md rule 2). The same image runs on home + AWS
with different keys.

### Transcription feature (this PRD)

| Env var | Default | Secret? | Purpose |
|---|---|---|---|
| `POCKETHANDS_TRANSCRIPTION_BACKEND` | `groq` | no | Which Whisper backend: `groq` / `openai` / `local`. |
| `GROQ_API_KEY` | — | **YES** | Required when backend = `groq`. |
| `OPENAI_API_KEY` | — | **YES** (opt) | Required when backend = `openai`. |
| `POCKETHANDS_WHISPER_MODEL` | `base` | no | Model name for the `local` faster-whisper backend only. |
| `POCKETHANDS_TRANSCRIPTION_POSTPROCESS` | `true` | no | LLM cleanup of the raw transcript (`0`/`false`/`no` to disable). |
| `POCKETHANDS_TRANSCRIPTION_MAX_SECONDS` | `60` | no | Reject longer clips (cost guard). |
| `POCKETHANDS_TRANSCRIPTION_STATE_DIR` | `~/.openhands` | no | Per-user state root for dictionaries (point at the mounted volume — §4). |

### Server-wide (carried over from the existing deploy — see the WSL doc for full list)

| Env var | Secret? | Purpose |
|---|---|---|
| JWT signing secret (per the existing deploy's var name) | **YES** | Session-token signing; keep stable across moves. |
| GitHub OAuth client id / client secret | client secret **YES** | OAuth login; callback must point at the new origin (§1). |
| Allowed-logins / allowlist var (per existing deploy) | no | Who may sign in. |
| OpenHands state dir / data path | no | Must match the mounted persistent volume (§4). |
| Any other `POCKETHANDS_*` / `OPENHANDS_*` already in `server/secrets/openhands-app.env.example` | mixed | Carry the existing template over; fill secrets at runtime. |

> Single-box shortcut: keep these in a `chmod 600` env file (e.g.
> `/home/<user>/openhands-app.env`, modeled on the committed
> `server/secrets/openhands-app.env.example` template — which holds **no** real
> secrets) and `--env-file` it into `docker run`. On AWS, prefer SSM/Secrets Manager
> over a file so `GROQ_API_KEY` never lands on disk or in the image.

---

## §4 — Per-user state volume (so dictionaries survive)

Per-user transcription dictionaries live at:

```
<state_root>/users/<user_safe_id>/transcription_dictionary.json
```

where `<state_root>` = `POCKETHANDS_TRANSCRIPTION_STATE_DIR` (default `~/.openhands`)
and `<user_safe_id>` is the sanitised JWT `sub` (e.g. `github:12345` → `github-12345`).
Files are written `0600` inside `0700` per-user dirs; **no code path lists, merges, or
seeds across users** (AGENTS.md rule 3 — verified by
`tests/transcription/test_dictionary_isolation.py`).

Mount a persistent disk at the OpenHands state dir and set
`POCKETHANDS_TRANSCRIPTION_STATE_DIR` to (or under) it. This is the **same** volume
that backs chats, settings, and MCP config — so a single mounted volume carries all
per-user state across restarts and redeploys.

- **Single box:** `-v /srv/openhands-state:/home/<user>/.openhands` and set the env to match.
- **AWS:** EBS volume (EC2) or an EFS access point (Fargate) mounted at the state dir.

---

## §5 — The transcription feature specifically

- **Default (`groq`)** — recommended for v1 and for any tiny/cheap instance. A pure
  HTTPS call to `https://api.groq.com/openai/v1/audio/transcriptions` with the context
  prompt for code-symbol biasing. Needs only `GROQ_API_KEY`. **No image bloat, no GPU,
  no host capability** — identical everywhere.
- **`openai`** — fallback cloud backend (`whisper-1`). Needs `OPENAI_API_KEY`. Same
  "pure HTTP, host-agnostic" property as `groq`.
- **`local`** — true offline, zero-per-call-cost, but host-capability-dependent. Turn
  on ONLY once the host has the muscle:
  1. Add to the new host's `Dockerfile.v<N>`:
     `RUN apt-get update && apt-get install -y ffmpeg && pip install faster-whisper`
  2. Set `POCKETHANDS_TRANSCRIPTION_BACKEND=local` and optionally
     `POCKETHANDS_WHISPER_MODEL=<base|small|medium|large-v3>`.
  3. A GPU instance is strongly preferred for `large-v3`; `base`/`small` run on CPU.

> Moving hosts with the cloud backends = **flip nothing in code**: carry the env file,
> point the OAuth callback, mount the volume. Switching to `local` later = one
> Dockerfile `RUN` line + one env flip. That is the whole "self-deploy" story.

---

## §6 — Smoke checklist (post-deploy on the new host)

Run these against the new origin once it's up. (Live HTTP checks are operator-run on
the host — Ralph performs them as part of an attended deploy, not in the unattended loop.)

- [ ] `GET https://<new-host>/api/v1/web-client/config` → `200`.
- [ ] GitHub OAuth round-trip completes (callback resolves to the new origin).
- [ ] Transcription POST returns text:
      ```bash
      curl -F audio=@sample.m4a \
           -H "Authorization: Bearer <jwt>" \
           https://<new-host>/api/v1/transcription          # → {"text": ..., "detectedLanguage": ..., "durationMs": ...}
      ```
- [ ] Empty audio → `400`; over-length clip (> `POCKETHANDS_TRANSCRIPTION_MAX_SECONDS`) → `413/400`.
- [ ] Missing/invalid JWT → `401`.
- [ ] **Two-user isolation spot-check:** user A adds a dictionary term; user B's
      transcription prompt NEVER contains it (separate `<state_root>/users/<sub>/` files).
- [ ] On a phone: hold the mic, speak a code-heavy sentence (`handleUserAuthCallback`,
      `git diff`, `pubspec.yaml`) → symbols transcribe accurately and land at the cursor.

---

## §7 — AWS-flavoured notes

- **Compute:** ECS/Fargate task def (no host to manage) **or** a single EC2 + systemd
  unit (closest to the WSL `systemctl --user` flow — the unit body is the same
  `docker run` line, just system-mode instead of `--user`).
- **Secrets:** SSM Parameter Store (SecureString) or Secrets Manager. The task def /
  systemd unit reads them at launch and injects as env (`GROQ_API_KEY`, OAuth secret,
  JWT secret) — never in the image, never in the repo.
- **State:** EBS (EC2) or EFS access point (Fargate) mounted at the OpenHands state
  dir; set `POCKETHANDS_TRANSCRIPTION_STATE_DIR` to match (§4).
- **TLS / routing:** ALB + ACM cert in front of the container, or CloudFront → ALB.
  Point the GitHub OAuth callback at the ALB/CloudFront origin.
- **Image:** ECR for `pockethands-openhands:<sha>-patches-v<N>`; the same tag the WSL
  flow builds, pushed instead of run locally.

> The deploy *mechanism* differs (ECS task vs systemd unit vs WSL `--user` unit), but
> the **overlay code and env contract are identical** on every host. That is the
> property §0 guarantees and §6 verifies.

---

## §8 — Reference, don't duplicate

- **Canonical home-box / WSL flow:** `docs/POCKETHANDS_WSL_DEPLOY_2026-05-28.md`
  (rsync → `Dockerfile.v<N>` → `docker build` → env-tag-swap → restart).
- **Feature plan + architecture:** `docs/POCKETHANDS_VOICE_INPUT_WHISPER_PLAN.md`
  (esp. §1.2 backends, §2.3 env vars, §9 portability).
- **Hard rules:** `AGENTS.md` (rule 1 overlay-not-live-edit, rule 2 no secrets,
  rule 3 per-user isolation).
- **Master runbook (Mac-side, read-only):** `/Users/bigsms/notes/openhandapp/POCKETHANDS_DEPLOY_RUNBOOK.md`.
