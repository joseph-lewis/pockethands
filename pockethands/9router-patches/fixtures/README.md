# 9Router reconnaissance fixtures (2026-06-22)

Snapshots pulled from the LIVE 9Router install on the Windows host
(`MVRAdmin@100.74.102.102`, package `C:\Users\Administrator\AppData\Roaming\npm\node_modules\9router`, **version 0.5.2**).

These are **minified Next.js production chunks** + the updater. They are the
ground-truth fixtures for the patch-overlay work described in
`docs/9ROUTER_CLAUDE_EFFORT_VARIANTS_PRD_2026-06-22.md`.

| File | Source path on box | Why it matters |
|---|---|---|
| `chunk-7234.js` | `app/.next-cli-build/server/chunks/7234.js` | Contains the `cc` (Claude Code) provider catalog + `claudeOverlay` hook ref + `models:[...]` array. **Part A patch target.** |
| `chunk-9022.js` | `…/chunks/9022.js` | Apparent DUPLICATE of the `cc` catalog + `claudeOverlay`. Determine which is live; may need to patch both. |
| `chunk-8202.js` | `…/chunks/8202.js` | Contains the **Codex effort-suffix transform** (`for(let a of ["none","low","medium","high","xhigh"])…b.model.replace`) AND the `claudeOverlay` hook implementation. **Part B reference + patch target.** |
| `chunk-5607.js` | `…/chunks/5607.js` | The **universal effort→thinking normalizer** (`thinking:{type:"enabled",budget_tokens:N}`, `thinkingRange`, effort string normalisation incl. `xhigh`/`max`). Part C — reuse, don't reinvent. |
| `chunk-1892.js` / `chunk-8613.js` | `…/chunks/1892.js`, `8613.js` | Codex model **pricing/catalog** with `-xhigh/-high/-low/-none/-spark` entries — the template for how variant entries are listed. |
| `chunk-6379.js` | `…/chunks/6379.js` | Provider-level thinking on/off override + `reasoning_effort` injection. |
| `updater.js` | `app/src/lib/updater/updater.js` | The update flow: `npm i -g 9router --prefer-online` wipes the package; relaunch via `UPDATER_RELAUNCH_CMD`. Explains why the patch must be re-applied on start. |
| `Caddyfile.snapshot` | `C:\Caddy\Caddyfile` | Proves `ai.jeltechsolutions.com → :20128 → 9Router` (the correct target) vs `ai2 → :20130` (the failed PTY bridge — do NOT touch). |

**These are minified build artifacts of someone else's package, kept only as
fixtures for anchored-patch development + idempotency tests. Do not hand-edit.**
