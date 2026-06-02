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
