# 9Router — Claude Effort-Level Variants Patch (`apply-claude-effort.js`)

> Update-surviving, idempotent patch overlay that adds per-effort-level **Claude**
> (`cc`) model variants to the self-hosted 9Router install.
> Authored on the Mac in this repo (source of truth) — deployed to the Windows host.
> See the PRD: `docs/9ROUTER_CLAUDE_EFFORT_VARIANTS_PRD_2026-06-22.md` (mirrored in `.homer/prd.md`).

## What it does

9Router already ships the full effort→thinking-budget engine (chunk `5607.js`:
`{none:0, low:1024, medium:8192, high:24576, xhigh:32768, max:128000}`), and the
Codex (`cx`) provider already exposes effort-suffixed variants. The **only** thing
missing for Claude is:

- **Part A — catalog:** the `cc` provider's `models:[...]` array (chunks `7234.js`
  and `9022.js`) doesn't *list* the suffixed variant ids, so they never show up in
  `GET /v1/models`.
- **Part B — transform:** the `cc` provider's Anthropic request-body builder
  (`function C(a,b,c)` in `5607.js`) emits `{model:a,...}` with the raw suffixed
  model id. Part B re-anchors there (NOT in `execute()`/`buildUrl`, which run too
  late — the body is already built upstream): it strips the effort suffix off the
  model id AND sets the Anthropic-native thinking block
  `e.thinking={type:"enabled",budget_tokens:N}` on the SAME body object that is
  POSTed upstream. (We do NOT emit `reasoning_effort` — Anthropic's cc path 400s
  on it: `reasoning_effort: Extra inputs are not permitted`.)

This patch adds both, mirroring the existing Codex mechanism, **without touching any
other provider** (`cx/kr/kc/cl/gh` untouched) and **without changing base-model
behavior** (un-suffixed `cc/claude-opus-4-8` stays pass-through — no forced
thinking, exactly as before).

### Variants added

Base models (data-driven — add more in one line each in `CC_BASE_MODELS`):
`claude-opus-4-8`, `claude-opus-4-7`, `claude-sonnet-4-6`, `claude-haiku-4-5-20251001`.

Effort suffixes: `-none`, `-low`, `-medium`, `-high`, `-xhigh`, `-max`
(e.g. `cc/claude-opus-4-8-xhigh`). The existing normalizer maps each to a
`thinking.budget_tokens`. We do **not** fabricate an `-ultracode` level: Anthropic's
effort beta (`effort-2025-11-24`) exposes none/low/medium/high (+ an xhigh alias);
if a real ultracode level is confirmed later, add it to `EFFORT_SUFFIXES` in one
line and re-run.

## Safety properties

- **Anchored replacement** on stable, unique minified substrings. If an anchor is
  missing (upstream bundle changed shape), the script **aborts without writing** —
  the stock bundle keeps working un-patched rather than being corrupted.
- **Idempotent:** a sentinel marker (`/*__CLAUDE_EFFORT_PATCH__*/A` / `…B`) makes a
  second run a clean no-op.
- **Timestamped backup** of every touched chunk into
  `%APPDATA%\9router\patch-backups\<version>-<ts>\` **before** editing. That data
  dir survives `npm i -g`.
- **Never writes to the data dir's existing contents** (logins / tokens / usage DB)
  — only reads its path and writes its own `patch-backups/` subdir.
- **Version-aware:** warns loudly if the installed version differs from the
  validated one (`0.5.2`) but still attempts (anchored matching is the real net).

## Local development / tests

The committed `fixtures/` are real minified chunks pulled from the live `0.5.2`
install. The unit test patches **in-memory copies** of them (it never mutates the
committed fixtures):

```bash
node pockethands/9router-patches/test/patch.test.js   # 42 assertions, exit 0
```

The test covers: anchors present, variant injection, base-model preservation,
idempotency, backup-before-edit, missing-anchor-never-corrupts, and the
suffix-strip runtime semantics (base untouched; suffixed strips + sets effort;
explicit `reasoning_effort` wins).

## CLI reference

```bash
node apply-claude-effort.js                 # apply (idempotent); uses %APPDATA% install
node apply-claude-effort.js --dir <pkgRoot> # override package root (tests / non-default install)
node apply-claude-effort.js --dry-run       # report what WOULD change; writes nothing
node apply-claude-effort.js --verify        # exit 0 if catalog+transform patched, 1 otherwise
node apply-claude-effort.js --backup-dir D  # override backup destination
```

`--verify` is the health-check you wire into monitoring: it does not modify
anything and its exit code tells you whether the running bundle is patched.

## Deploy runbook (Windows host, first-time)

The 9Router install lives on the Windows box at
`C:\Users\Administrator\AppData\Roaming\npm\node_modules\9router` (i.e.
`%APPDATA%\npm\node_modules\9router`). Node is already on the box.

1. **Copy the patch OUTSIDE the package so it survives `npm i -g`.** Put
   `apply-claude-effort.js` at a fixed path, e.g. `C:\9router-patches\`:
   ```powershell
   mkdir C:\9router-patches 2>$null
   copy <repo>\pockethands\9router-patches\apply-claude-effort.js C:\9router-patches\
   ```
2. **Pre-deploy full backup of the package** (belt-and-suspenders; the script also
   backs up the individual chunks it edits):
   ```powershell
   $v = (node -e "console.log(require('%APPDATA%\npm\node_modules\9router\package.json').version)")
   Copy-Item "$env:APPDATA\npm\node_modules\9router" "$env:APPDATA\9router\pkg-backup-$v" -Recurse
   ```
3. **Apply the patch:**
   ```powershell
   node C:\9router-patches\apply-claude-effort.js
   node C:\9router-patches\apply-claude-effort.js --verify   # expect exit 0
   ```
4. **Restart 9Router** (so the patched chunks are re-read) and **verify live:**
   ```powershell
   # restart the service / relaunch app, then:
   curl https://ai.jeltechsolutions.com/v1/models | findstr claude-opus-4-8-xhigh
   ```
   You should see the suffixed variants alongside the unchanged base ids.

## Auto-reapply after update (patch-on-start)

`npm i -g 9router` wipes direct chunk edits, so make the patch run **at every
start** — this covers updates, manual restarts, AND reboots in one hook.

9Router on this host runs as the **NSSM service `9Router`**. The live launch
command (verbatim from `nssm get 9Router`) is:

```
Application:    C:\Program Files\nodejs\node.exe
AppParameters:  C:\Users\Administrator\AppData\Roaming\npm\node_modules\9router\cli.js --port 20128 --host 0.0.0.0 --no-browser --skip-update --tray
```

> Note it is `cli.js` with those exact flags — **not** `app/custom-server.js`. Use
> the verbatim command; mismatching the entrypoint/port/flags will break the start.

**Preferred (non-destructive) wiring — `AppEvents Start/Pre`.** Leave
`Application` + `AppParameters` pointing at `node.exe` + `cli.js` untouched, and
register the patch hook as the service's pre-start action. This is the most
reversible wiring (a wrong `Application` repoint is the single most likely way to
brick the service):

```powershell
copy <repo>\pockethands\9router-patches\launcher.cmd C:\9router-patches\
# Run only the patch step before NSSM launches cli.js itself:
nssm set 9Router AppEvents Start/Pre "cmd /c set LAUNCHER_NO_SERVE=1 && C:\9router-patches\launcher.cmd"
nssm get 9Router "AppEvents Start/Pre"   # verify
```

**Fallback wiring — `Application` -> `launcher.cmd`.** Only if `AppEvents
Start/Pre` proves unreliable: point the service Application at `launcher.cmd`
(which ends by launching the EXACT live `cli.js` command). `launcher.cmd` runs the
patch first, then the server.

Because the patch is idempotent, running it on every start is free when already
applied and self-heals immediately after an update. Keep `apply-claude-effort.js`
and `launcher.cmd` in `C:\9router-patches\` (outside the package) so they survive
updates.

## Manual update runbook

1. Trigger the update: `npm i -g 9router@latest` (or the app's built-in updater).
2. The start-time hook re-runs `apply-claude-effort.js` automatically on relaunch.
   If you updated without a restart, run it manually:
   `node C:\9router-patches\apply-claude-effort.js`.
3. If the script warns about a **new unvalidated version**, it still attempts; if
   an **anchor is missing** it aborts cleanly (stock bundle intact) — re-validate
   the anchors in `apply-claude-effort.js` against the new minified chunks (update
   `CC_CATALOG_ANCHOR` / `CC_TRANSFORM_ANCHOR` + refresh `fixtures/`), then re-run
   the unit test before redeploying.
4. Confirm: `node C:\9router-patches\apply-claude-effort.js --verify` → exit 0, then
   `curl …/v1/models | findstr claude-opus-4-8-xhigh`, then smoke-test one suffixed
   model end-to-end (streamed completion + tool-call).

## Revert procedure

- **Quick / clean:** `npm i -g 9router` reinstalls stock upstream (no variants).
  Remove the start-time patch hook so it doesn't re-apply.
- **Targeted:** restore the touched chunks from the timestamped backup:
  `%APPDATA%\9router\patch-backups\<version>-<ts>\{7234,9022,5607}.js` → copy back
  over `…\9router\app\.next-cli-build\server\chunks\`, then restart. (These are the
  three chunks the patch actually edits — catalog `7234`/`9022` + transform `5607`,
  re-anchored from the old `8202`; the backup dir contains exactly these files.)
- **Full:** restore the whole `pkg-backup-<v>` directory from step 2 of the deploy
  runbook.

After any revert, restart 9Router and confirm `/v1/models` no longer lists the
suffixed ids.

