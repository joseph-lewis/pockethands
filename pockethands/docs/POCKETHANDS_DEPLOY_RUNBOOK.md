# PocketHands Deploy Runbook

Operator-facing deployment notes for the PocketHands OpenHands overlay
server. Add a section here whenever a deploy introduces a new env var, a
key-distribution step, or an admin endpoint that the operator must know
about.

---

## Sentinel multi-tenant review sync

This feature lets each PocketHands user pick a **"Default Sentinel Review
Model"** in the Flutter app. The overlay server pushes that pick to the
shared Sentinel service so per-user `sentinel_review` calls bill against
the user's own API key. See the PRD
`POCKETHANDS_SENTINEL_MULTI_TENANT` (`.ralph/prd.md`) for the full
design.

### Environment variables (OH overlay server)

| Env var | Required? | What it is | Where it's used |
| --- | --- | --- | --- |
| `SENTINEL_BASE_URL` | Optional (multi-tenant only) | Base URL of the shared Sentinel server, e.g. `https://sentinel.jeltechsolutions.com`. **One global value** for the whole overlay. | When **set**, the overlay syncs each user's pick to `<SENTINEL_BASE_URL>/v1/me/providers` + `/v1/me/settings`, and injects `SENTINEL_BASE_URL` + a fresh per-user `SENTINEL_JWT` into every user sandbox at start. When **unset** (the Mac / dev single-tenant install), sync is a no-op (a warning is logged) and sandboxes fall back to the legacy `SENTINEL_API_TOKEN` bearer. |
| `SENTINEL_JWT_PUBLIC_KEY` | Required on the **Sentinel** side (multi-tenant only) | The RS256 **public** key matching the overlay's JWT signing key. | Distributed to the Sentinel server at deploy time so Sentinel can verify the per-user `SENTINEL_JWT`s the overlay mints (`aud="sentinel"`, `token_use="sentinel_mcp"`). See distribution step below. The overlay holds the matching **private** key (app-config JWT key, or the `SENTINEL_JWT_PRIVATE_KEY` env escape hatch). |

> The feature is gated behind the server-side flag
> `kPocketHandsSentinelSyncEnabled` (default `false`). The settings
> field can be saved while the flag is off, but no sync fires until it
> is flipped on. The Flutter tile is independently gated behind
> `feature.sentinel_review_profile_picker` (default `false`).

### `SENTINEL_JWT_PUBLIC_KEY` distribution step

The overlay signs per-user Sentinel JWTs with its RS256 **private** key
(the same key the OH auth flow uses, or `SENTINEL_JWT_PRIVATE_KEY` if you
override it at deploy). Sentinel verifies those tokens with the matching
**public** key. To wire it up at deploy time:

1. **Export the public key from the overlay's signing key.** If the
   overlay uses its app-config JWT key, derive the public half:
   ```sh
   # from the overlay's RS256 private key PEM
   openssl rsa -in oh_jwt_private.pem -pubout -out sentinel_jwt_public.pem
   ```
   If you set `SENTINEL_JWT_PRIVATE_KEY` explicitly, derive the public
   key from that same PEM instead.
2. **Install the public key on the Sentinel server** as
   `SENTINEL_JWT_PUBLIC_KEY` (env var or mounted secret, per the Sentinel
   side's `SENTINEL_CORE_MULTI_TENANT` runbook). Sentinel rejects any
   `aud="sentinel"` token that doesn't verify against this key.
3. **Rotation:** rotating the overlay's signing key requires
   re-exporting and re-installing `SENTINEL_JWT_PUBLIC_KEY` on Sentinel.
   Per-user JWTs have a 30-day TTL and are re-minted on sandbox restart,
   so a rotation propagates as sandboxes cycle.

### Admin endpoints (operator escape hatches)

Both routes are mounted under the prefix `/api/v1/admin/sentinel-sync`
and require admin auth (same admin allowlist as the sibling
`billing` / `mcp_community` admin routers — `401` without it):

- **`POST /api/v1/admin/sentinel-sync/run-for/{user_id}`** — triggers an
  on-demand sync for one user (without the user touching the app). Useful
  when a user reports "Sentinel is still using the wrong model" and the
  chip is stuck. Returns `{"user_id": ..., "status": ...}`.
- **`GET /api/v1/admin/sentinel-sync/status`** — returns aggregate sync
  state across all users for the diagnostics screen, e.g.
  `{"counts": {"ok": 12, "pending": 1, "error": 2}}`.

### Observability

- Per-user sync history (last 20 attempts) is written to
  `~/.openhands-state/users/<id>/sentinel_sync_history.json`.
- Every sync attempt logs at info level (`user_id`, `profile_name`,
  `outcome`, `duration_ms`); failures log at warning.

### Rollback

- **Sync misbehaves:** set `kPocketHandsSentinelSyncEnabled=false`. The
  field still saves; the hook is a no-op; existing Sentinel state stays.
- **Sentinel side breaks:** roll back the Sentinel-side PRD; PocketHands
  syncs go 🔴, then flip the overlay flag off to stop bothering Sentinel.
- **Flutter tile crashes:** set `feature.sentinel_review_profile_picker=false`.

---

## GoCode Notify — settings store + auto-push (overlay)

The **GoCode Notify enhancement** (`GOCODE_NOTIFY_ENHANCEMENT_PRD_2026-06-02`)
adds a per-user **Notify settings store** on the overlay server plus a
**server-side sandbox auto-push** path (P2). The dev-machine push (P1) is the
zero-dependency TypeScript CLI in `tools/gocode-notify/` and needs no server
deploy — see that package's
[`README.md`](../../tools/gocode-notify/README.md) and the architecture summary
[`docs/GOCODE_NOTIFY_AUTO_PUSH_AND_SYNC.md`](../../docs/GOCODE_NOTIFY_AUTO_PUSH_AND_SYNC.md).
This section covers only the **server overlay** an operator must redeploy.

### New endpoints

All mount under the existing `notify_router`
(`APIRouter(prefix="/api/v1/notify")`) on the **live `app_server` app factory**
(`openhands/app_server/app.py`, alongside the existing pairing/send/keys routes).
Each accepts **either** a `gck_` push key **or** a JWT (dual-auth
`_require_notify_user`), and every request body is `extra="forbid"` — a client
can never smuggle a `user_id`. All queries are scoped to the auth-resolved user
(per-user isolation, non-negotiable).

| Method + path | Auth | Purpose |
|---|---|---|
| `GET /api/v1/notify/settings?repo_key=…&repo_label=…` | gck OR JWT | Return the user's **merged** settings (global ← per-repo override). Upserts the repo label if `repo_key` is new. |
| `PUT /api/v1/notify/settings` | gck OR JWT | Partial deep-merge into the user's **global** settings blob. Stamps `updated_by`. |
| `GET /api/v1/notify/settings/projects` | gck OR JWT | List the user's per-repo overrides. |
| `PUT /api/v1/notify/settings/projects/{repo_key}` | gck OR JWT | Upsert a per-repo override blob. |
| `DELETE /api/v1/notify/settings/projects/{repo_key}` | gck OR JWT | Remove a per-repo override (revert to global). |
| `PATCH /api/v1/notify/keys/{id}` | JWT | Rename a connected machine's `label`; `404` if not owned by the caller. |

### New DB tables (no migration tool needed)

Two tables are added to the existing push DB (`~/.openhands/push.db`,
SQLAlchemy `Base`), created by the existing `init_db()` `create_all` on boot —
**no Alembic/migration step**, no data backfill:

- `notify_settings` — one row per user (`user_id` PK), the global settings blob.
- `notify_project_settings` — `(user_id, repo_key)` PK, per-repo override blobs.

`create_all` is additive (it only creates missing tables), so a redeploy onto an
existing `push.db` is safe and idempotent. **Rollback note:** rolling the image
back to a pre-Notify-settings tag leaves these two tables in `push.db` unused and
harmless — no down-migration is required.

### Environment variables

**None.** Auto-push is gated entirely by the per-user `auto_push.enabled`
setting (default **false** — OFF), not by a server-side flag or env var. The
sandbox-push (P2) turn-completion hook no-ops for any user who hasn't enabled
auto-push for that repo, so a redeploy is behaviourally inert until a user opts
in from the app or CLI. There is no kill-switch env var to set or document.

### Overlay files in this batch

Purely additive / overlay-replacement files under `patches/v0/openhands/`:

- `server/push/models.py` — adds `NotifySettings` + `NotifyProjectSettings`.
- `server/push/notify_routes.py` — adds the six endpoints above + dual-auth dep.
- `server/push/notify_settings_schema.py` — canonical schema validator + merge.
- `server/push/sandbox_push.py` (NEW) — P2 sandbox turn-completion git flow.
- `server/push/sandbox_commit_message.py` (NEW) — P2 commit message via the
  user's active LLM profile + deterministic fallback.
- `app_server/app.py` — `notify_router` is already mounted here (gap-#1 close);
  no change is needed beyond confirming the include is present.

### Rebuild flow (WSL host, per AGENTS.md — overlay only, never the live tree)

Follow the same layered-image pattern as every prior batch (e.g. `Dockerfile.v41`
builds `FROM …-v40`). Bump to the **next** version tag (latest checked-in is
`e3d9abf-patches-v41`; this batch is the next free integer, e.g.
`e3d9abf-patches-v42` — confirm the highest existing tag first).

1. **Author `Dockerfile.v<N>`** in `.pockethands-patches/v0/`, `FROM` the current
   live tag, `COPY`-ing only this batch's changed files into both `/app/openhands/…`
   and the in-image `/app/.pockethands-patches/v0/openhands/…` mirror, then
   `LABEL pockethands.deploy.version="e3d9abf-patches-v<N>"`.
2. **Build the new tag** on the WSL host (preserving prior tags as rollback). Use
   the `DOCKER_CONFIG={}` guard so `docker-credential-desktop.exe` isn't invoked
   over non-interactive SSH:
   ```sh
   cd /home/claude/openhands-build/current
   TMPDC=$(mktemp -d); echo '{}' > "$TMPDC/config.json"
   DOCKER_CONFIG="$TMPDC" docker build -f Dockerfile.v<N> \
     -t pockethands-openhands:e3d9abf-patches-v<N> .
   ```
3. **In-container import smoke (mandatory).** A bad overlay must fail here, not on
   the live server:
   ```sh
   docker run --rm --entrypoint python pockethands-openhands:e3d9abf-patches-v<N> \
     -c 'from openhands.app_server.app import app; print("IMPORTS_OK")'
   ```
4. **Flip the running image** and restart. The image tag lives in
   `/home/claude/openhands-app.env` as `POCKETHANDS_IMAGE=`; back it up first
   (rollback source), `sed` it to the new tag, then:
   ```sh
   systemctl --user restart openhands-app
   ```
5. **Verify boot health:** `systemctl --user is-active openhands-app` is `active`,
   the running image matches the new tag, and `journalctl --user -u openhands-app
   --since "2 minutes ago"` shows `Application startup complete` with zero
   `Traceback`/`ImportError`. Then probe a new route, e.g.
   `GET /api/v1/notify/settings` with a valid `gck_` key, returns the merged blob.

> **No Dockerfile base bump beyond the standard +1 layer** is required: this batch
> adds Python overlay files only (no new system packages, no new pip deps — the
> CLI's zero-dep rule has no server analogue here). If a future Notify batch needs
> a new pip dependency, add it in that batch's `Dockerfile.v<N>` `RUN pip install`
> layer and note it here.

### Rollback

- **Bad boot / route regression:** set `POCKETHANDS_IMAGE=` back to the previous
  tag in `/home/claude/openhands-app.env` (from the `.bak-*` backup) and
  `systemctl --user restart openhands-app`. The two new `push.db` tables are
  left in place and ignored by the older image (see the DB note above).
- **Auto-push misbehaving for a user:** no rollback needed — the user (or you,
  via their CLI/app) sets `auto_push.enabled false`; the sandbox hook no-ops.

---

## GoCode Notify — cross-source dedup + sync surfacing + true project count (overlay + CLI, 2026-06-05)

The **notify dedup / sync-surfacing / true-count** batch
(`.ralph/prd.md` — *Notify Dedup + Sync Surfacing + True Project Count PRD*,
2026-06-05) lands in three places. Two of them require an **operator deploy
step** before users see the fix; the Flutter changes ship with the normal app
release (TestFlight / Play) and need no server action.

### 1. Server overlay — **rebuild + redeploy required**

The authoritative cross-source dedup coalescer (T-N1, PRD §2.1–§2.3) is a
**single overlay-replacement file**:

- `.pockethands-patches/v0/openhands/server/push/dispatcher.py` — adds a
  per-process TTL-keyed coalescer keyed by `(user_id, repo_key, kind)`. When two
  stop hooks fire for the **same** run within the window (e.g. Claude Code
  running *inside* Cursor → Cursor `stop` + Claude `Stop`), the duplicate is
  **suppressed** (first arrival wins, Cursor-preferred source). Genuinely
  different runs (different repo / kind / user, or outside the window) are
  **never** coalesced. Scoped to the `/notify/send` path only — single-source
  chat / conflict / ralph pushes are untouched.

**Env var (optional):** `GOCODE_NOTIFY_DEDUP_WINDOW_S` — dedup window in seconds,
**default `8`**. A value `<= 0` disables dedup entirely. No env var is required
for the default behavior; document it here only as a tuning knob.

**Operator rebuild step (same flow as the settings-store batch above):** this is
a pure Python overlay edit (no new pip deps), so it follows the standard
[Rebuild flow](#rebuild-flow-wsl-host-per-agentsmd--overlay-only-never-the-live-tree)
verbatim — author `Dockerfile.v<N>` `FROM` the current live tag, `COPY` the
changed `dispatcher.py` into both `/app/openhands/server/push/` and the in-image
`.pockethands-patches/…` mirror, build the next free `e3d9abf-patches-v<N>` tag
(confirm the highest existing tag first), run the in-container import smoke,
flip `POCKETHANDS_IMAGE=` in `/home/claude/openhands-app.env`, and
`systemctl --user restart openhands-app`. **Verify:** boot health green, then a
Claude-in-Cursor run fires exactly **one** push (source = Cursor). **Rollback:**
revert `POCKETHANDS_IMAGE=` to the prior `.bak-*` tag and restart — the dedup is
in-memory only, so the older image simply resumes sending both pushes (no DB or
on-disk state to undo).

### 2. CLI — **publish on the next `@trygocode/notify` release**

The client-side fast-path dedup lock (T-N2, PRD §2.2 "client fast-path",
best-effort / fail-open defence in depth) lives in the zero-dep TypeScript CLI
and ships when the npm package is next published:

- `tools/gocode-notify/src/dedup_lock.ts` (NEW) — `checkDedupLock()`: a
  short-TTL lock under `~/.gocode/dedup/<repo_key+kind+minute-bucket>.lock`.
- `tools/gocode-notify/src/on_stop.ts`, `tools/gocode-notify/src/cli.ts` — wire
  the check into the plain-send path only (new `"deduped"` mode). The auto-push
  git flow and `--dry-run` deliberately **never** consult the lock, so git work
  is never skipped and the server (T-N1) stays authoritative.

If a fresh lock from a **different** source exists within the window
(`GOCODE_NOTIFY_DEDUP_WINDOW_S`, default 8s — mirrors the server), the local send
is suppressed; on any fs/IO error, missing repo, stale lock, same-source, or a
disabled window it **fails open** (sends) and the server still dedups.

**Operator publish step:** bump `tools/gocode-notify/package.json`
(current `@trygocode/notify@0.1.6`) and `npm publish`. No server coordination is
needed — the server overlay (above) is authoritative on its own, so the CLI can
publish before or after the image redeploy without a correctness gap.

### 3. Flutter app — **no operator action**

Home synced-chat surfacing + deep-link (T-N4/T-N5) and the true project count
(T-N3) are app-side only; they ship with the normal mobile release and need no
server or npm step.

---

## GoCode "Install" — APK build farm (overlay `v52` + `apk-builder` image, 2026-06-06)

The **Build & Install APK** PRD (`.ralph/prd.md` — *GoCode Replit-style Install*)
adds a server-side APK build farm. It deploys in **two independent pieces**: a
thin Python **overlay** that mounts the routes (cheap, follows the standard
rebuild flow) and a heavyweight **SDK build image** (`apk-builder:v1`) that the
routes shell out to per build. The overlay can ship before the SDK image is
finished — the routes only invoke `apk-builder:v1` at build-request time.

### 1. Overlay image — `e3d9abf-patches-v52`

Pure additive Python overlay on top of `:patches-v51` (no new pip deps, no system
packages). Three files change, COPYed into both the live tree and the in-image
mirror per [the standard rebuild flow](#rebuild-flow-wsl-host-per-agentsmd--overlay-only-never-the-live-tree):

- `openhands/server/routes/apk_build.py` (NEW) — the router: `POST /api/v1/apk/build`
  (JWT-scoped, `extra="forbid"`) → `{buildId}`; SSE `GET …/build/:id/stream`;
  `GET …/build/:id/result`; authed streamed `GET …/build/:id/apk` (sha256 header).
- `openhands/server/routes/apk_build_flow.py` (NEW) — the pure build flow
  (clone → detect → sign → `docker run apk-builder:v1` → stash → `finally` cleanup).
- `openhands/app_server/app.py` — adds the `apk_build_router` include. **Verified
  superset:** every router present in the `:patches-v51` image is preserved; the
  only net change is `+apk_build_router` (confirmed by diffing the v51-image
  `app.py` against the overlay before building).

`Dockerfile.v52` lives at `.pockethands-patches/v0/Dockerfile.v52`. Build +
import-smoke + flip + restart exactly as the standard flow. **Verified
2026-06-06:** import smoke `IMPORTS_OK`; the four `/api/v1/apk/*` routes present
in `app.routes`; live on `https://oh.jeltechsolutions.com` (`POST /apk/build`
→ `422` body-validated, `GET …/result|/stream` → `401` auth-gated — note a
genuinely unknown route returns `200` from the SPA catch-all, so the `422`/`401`
are the positive proof the router is mounted, not a `404`).

### 2. The `apk-builder:v1` SDK build image (the heavyweight piece)

Built **once** on the WSL host from `pockethands/builds/apk-builder/Dockerfile`
(JDK17 + Android SDK cmdline-tools/`platform-34`/`build-tools 34.0.0` + Flutter
`3.44.1` + Gradle `8.7`, all pinned, licenses baked, non-root uid `10001`). It is
deliberately **not** an mcp-catalog entry (the catalog validator forbids the
footprint). The build flow (`apk_build_flow.py`) launches it per build with
`docker run --rm --network none --memory 4g --cpus 2 apk-builder:v1 …`; the tag
is overridable via `POCKETHANDS_APK_BUILDER_IMAGE` (default `apk-builder:v1`).

**Build command (WSL host, with the non-interactive credential guard):**
```sh
mkdir -p /home/claude/apk-builder-build && cd /home/claude/apk-builder-build
# Dockerfile copied from pockethands/builds/apk-builder/Dockerfile
TMPDC=$(mktemp -d); echo '{}' > "$TMPDC/config.json"
DOCKER_CONFIG="$TMPDC" docker build -t apk-builder:v1 -f Dockerfile .
```

**Disk + time cost.** Multi-GB — it clones Flutter stable, downloads the Android
SDK platform/build-tools, and runs `flutter precache --android`. Expect roughly
**~6–9 GB** on disk and **~15–40 min** for the first cold build (network-bound on
the SDK + Flutter artifact downloads). The host has ample room (`df -h /home/claude`
showed **935 GB free of 1 TB** at deploy time, the OpenHands overlay images are
~2.2 GB each). Confirm the final size after the build with:
```sh
docker images apk-builder:v1 --format '{{.Repository}}:{{.Tag}} {{.Size}}'
```
The image is cached on the host; only a tool bump (edit an `ARG`, rebuild a new
`apk-builder:vN`) re-incurs the cost.

### 3. Remaining verification (deferred — needs a real OAuth JWT)

The full T-IA3 acceptance "a build of a GitLab Flutter repo completes
server-side" requires a **real user JWT** (minted only by GitHub OAuth sign-in —
human-only in an unattended run) **and** the `apk-builder:v1` image present. The
deploy + route-reachability is verified above; the authed end-to-end build is
captured as a manual one-liner in
`docs/test-reports/2026-06-06-apk-build-farm-joseph-e2e-script.md`.

### Rollback

Revert `POCKETHANDS_IMAGE=` in `/home/claude/openhands-app.env` to the prior tag
(from the `.bak-*` backup, e.g. `…-v51`) and `systemctl --user restart
openhands-app`. The overlay is additive and stateless — the older image simply
stops exposing the `/api/v1/apk/*` routes. The `apk-builder:v1` image can be left
on disk (unused) or `docker rmi apk-builder:v1` to reclaim space.

---

## Troubleshooting

### Stale paused agent-server sandboxes piling up (host memory exhaustion)

**Symptom.** The WSL host is low on free memory and `docker ps -a` shows a
backlog of **paused** `agent-server` sandbox containers (we observed **40**
paused for 3+ days on 2026-06-01, leaving 557 MiB free of 30 GiB — the
secondary cause of the Ralph/app 502 incident). The count-based pauser
(`pause_old_sandboxes`, default keep-5) only *pauses* extras; it never deletes
them, so paused leftovers accumulate indefinitely until the
[idle-sandbox reaper](IDLE_SANDBOX_REAPER.md) is deployed.

**Immediate manual cleanup** (run on the WSL host as the operator, before the
reaper is deployed, to clear an existing backlog):

```sh
docker ps --filter name=agent-server --filter status=paused -q | xargs -r docker rm -f
```

This stops + removes only the paused sandbox containers. Conversation chat
history is **not** stored in the sandbox container or its workspace volume — it
lives in the per-user conversations dir on the filesystem — so removed
conversations still re-open and resume on a fresh sandbox afterward (see
[`IDLE_SANDBOX_REAPER.md`](IDLE_SANDBOX_REAPER.md) §4.4 and the PocketHands
idle-sandbox reaper PRD for the history-preservation guarantee).

**Why this is read-safe (only removes agent-server containers).** Each clause
narrows, never widens, the target set:

- `--filter name=agent-server` — Docker's name filter is a *substring* match, so
  it selects only containers whose name contains `agent-server` (the per-user
  sandbox containers). Unrelated containers on the same host — e.g.
  `sentinel-core`, `supabase_*`, DBMCP instances — are **never** matched.
- `--filter status=paused` — further restricts to *paused* containers only, so a
  currently-running sandbox (a live agent turn / build) is left alone.
- `-q` — emits only container IDs; nothing is removed by the `ps` itself.
- `xargs -r` — the `-r` (`--no-run-if-empty`) flag means that when the filter
  matches nothing, `docker rm` is **not invoked at all** (no-op), so the command
  is safe to run even when there is no backlog.

To **preview** what it would remove without deleting anything, run the
read-only half first and eyeball the names/status:

```sh
docker ps -a --filter name=agent-server --filter status=paused \
  --format 'table {{.ID}}\t{{.Names}}\t{{.Status}}'
```

**Permanent fix.** Deploy the idle-sandbox reaper (env-gated, default on:
`OPENHANDS_SANDBOX_REAPER_ENABLED=true`, 30-min idle TTL). Once running it
deletes idle sandboxes automatically on a timer, so this manual command should
only ever be needed to clear a pre-existing backlog. See
[`IDLE_SANDBOX_REAPER.md`](IDLE_SANDBOX_REAPER.md) for TTL semantics, idle
determination, per-user isolation, and config env vars.
