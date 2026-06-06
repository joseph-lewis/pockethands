---
tags: [project-doc, pockethands, gocode, autopilot, ralph, ide, mcp, notify, remote-launch, summary, shipped]
date: 2026-06-06
status: shipped
purpose: "Shipped-pipeline summary for Remote Autopilot Launch — fire a server-side Autopilot loop from your desktop IDE. Covers the end-to-end flow (CLI/MCP → server bridge → app monitoring) and the npm auto-publish pipeline. Companion to the PRD (POCKETHANDS_REMOTE_AUTOPILOT_LAUNCH_PRD_2026-06-05.md)."
---

# Remote Autopilot Launch — Shipped Summary

> **What shipped.** From your desktop IDE (Cursor / Claude Code / OpenCode) you can
> now hand a big multi-step build off to **your own GoCode server**, close your
> laptop, and let the Autopilot (Ralph) loop run server-side in your isolated
> sandbox — it shows up in the phone app's Active Runs and pings you when it's done
> or needs you. Ships in **`@trygocode/notify` ≥ 0.2.0**.
>
> This is the engineering summary of what landed. The design rationale lives in
> `POCKETHANDS_REMOTE_AUTOPILOT_LAUNCH_PRD_2026-06-05.md`; the marketing framing is
> feature-catalog item #12 (`GOCODE_FEATURE_CATALOG.md` §12).

---

## 1. The one-line story

You're mid-flow in Cursor/Claude. The next task is a big build you don't want to
babysit. You type one thing in your IDE — GoCode spins the Autopilot loop up on
**your** server, you shut your laptop, and your phone buzzes when it's done. Exactly
like firing Autopilot from the app, except kicked off from your desktop IDE.

## 2. End-to-end pipeline (desktop → server → phone)

```
┌─────────────────────┐   gck_ key      ┌──────────────────────────┐   spawns    ┌──────────────────┐
│  Desktop IDE agent  │ ───────────────▶│  GoCode server            │ ──────────▶ │  Per-user sandbox │
│  (Cursor/Claude/    │  POST /api/v1/  │  /notify/launch bridge    │  _spawn_    │  Autopilot (Ralph)│
│   OpenCode)         │  notify/launch  │  • resolve key → user     │  loop()     │  loop runs        │
│                     │                 │  • mint short-TTL OH-JWT  │             │                  │
│  • gocode-notify    │                 │  • synthesize / decode PRD│             └────────┬─────────┘
│    launch / autopilot│                │  • stamp origin: ide-launch│                     │
│  • gocode_launch_    │◀────────────── │  202 {loop_id, project_id, │                     │ push events
│    autopilot (MCP)   │  loop_id +     │   conversation_id, deep_link}                     ▼
└─────────────────────┘  deep_link     └──────────────────────────┘            ┌──────────────────┐
                                                  ▲   GET /api/v1/ralph/active  │  Phone app        │
                                                  └─────────────────────────────│  Active Runs +    │
                                                       discovery + monitoring   │  "Launched from   │
                                                                                │   <IDE>" badge +  │
                                                                                │  deep-linked push │
                                                                                └──────────────────┘
```

**Auth seam (the missing piece this PRD added):** the desktop is headless — it has a
scoped `gck_` notify key, NOT a 30-day browser OAuth JWT. The server bridges that
trusted key to a per-user, short-TTL OpenHands loop credential. No OH JWT ever lands
on the desktop; the loop reads **no chat content** — only the explicit task you hand
it — so the whole capability ships in the **base** `@trygocode/notify` package.

## 3. What landed, by surface

### Server (`.pockethands-patches/v0/openhands/server/...`)
- **`POST /api/v1/notify/launch`** — `gck_`-authed via the same `_require_api_key_user`
  path as `/notify/send`; `extra="forbid"` schema accepting exactly-one-of
  `message` / `prd_markdown` (+ optional repo / branch / model / runner_kind / ide);
  422 on neither/both, 401 on revoked/unknown key. *(T1)*
- **OH-JWT mint bridge** — mints a short-TTL `sub: github:<id>` loop token for the
  bound user (capped ≤ 24h), never returned / logged / persisted; `503 mint_unavailable`
  when machinery is absent. *(T2)*
- **Launch → `_spawn_loop` wiring** — synthesize path (reuse `synthesize_prd_markdown`
  + deterministic fallback PRD, never 5xx) AND direct `prd_markdown` path (decode +
  `_require_checkboxes`); server-side conversation id as `project_id`; runner-kind
  (default `openhands-conversation`) + model resolution; owner registered to the bound
  user. Returns `202 {loop_id, project_id, conversation_id, prd_title, origin,
  deep_link}`. *(T3)*
- **Origin labelling** — stamps `origin: "ide-launch"` + sanitized `ide` label into
  loop state / owner metadata (additive) and threads origin into the
  `send_ralph_event` push payload. *(T4)*
- **Rate-limit + permission gate** — max 10 launches / 10 min / key → 429;
  `require_ralph_permission(user, 'ralph:start')` → 403. *(T5)*
- **`GET /api/v1/ralph/active`** — JWT-authed, per-user read-only projection of the
  supervisor / `state.json` listing the caller's running loops (id, origin, ide,
  prd_title, status, started_at); cross-user isolation enforced. *(T6)*

### CLI + MCP (`tools/gocode-notify/`)
- **`launch.ts`** shared internal — reads `~/.gocode/credentials`, `resolveServerUrl`,
  POSTs `/api/v1/notify/launch`, best-effort IDE-label auto-detect. *(T7)*
- **`gocode-notify launch`** (alias **`autopilot`**) — task positional → `message`,
  `--prd-file` → base64 `prd_markdown` (mutually exclusive); prints loop id + deep
  link + "close your laptop" line on success; no offline-outbox queueing. *(T8)*
- **`gocode_launch_autopilot`** MCP tool — third tool on the stdio server
  (`{task(req), repo?, branch?}`), funnels through the shared `launch()`. *(T9)*
- **Setup install** — `setup.ts` per-runtime writers install the launch skill/rule
  (Cursor rule, Claude skill, OpenCode) from `rule-content.ts`; idempotent;
  uninstall removes only our snippet. *(T10)*

### App (`pockethands/lib/...`)
- **Active Runs discovery + origin badge** — calls `GET /api/v1/ralph/active`, merges
  IDE-launched loops into the Active Runs screen, badges "Launched from <IDE>" on the
  tile + stream/progress headers; tapping opens the existing stream / progress / stop
  / answer screens unchanged. *(T11)*
- **Completion/halt deep-link** — push routes into the launched loop's
  conversation / Autopilot view; banner reads "Autopilot (from <IDE>) — done/needs
  you"; no-origin pushes still route correctly (back-compat). *(T12)*

## 4. The npm auto-publish flow (the `npx` deploy)

The launch capability lives in the already-published `@trygocode/notify` package.
This run also made the publish **automatic** so finishing the build ships the version
without a human npm step.

- **`.github/workflows/notify-publish.yml`** *(T13)* — triggered on push of a
  `notify-v*.*.*` tag:
  1. Checkout, Node 18+, `cd tools/gocode-notify && npm ci`.
  2. `npm run build` + `npm test` + `npm run typecheck` — **publish only if green**.
  3. **Tag-version guard** — assert git tag version == `package.json` `version`.
  4. **Version single-source guard** — `src/version.ts` kept in lockstep with
     `package.json` (fixes the real drift bug where `0.1.6` reported `--version` as
     `0.1.3`).
  5. **Idempotence guard** — `npm view @trygocode/notify@<v>`; skip if already
     published (re-pushed tag is a no-op, not an error).
  6. `npm publish --access public --provenance` via the `NPM_TOKEN` repo secret.
- **End-of-PRD tag step** *(T14)* — bumped `package.json` (+ lockstep `version.ts`) to
  **0.2.0** (minor — `launch` is a new feature), updated README/changelog, and pushed
  the **`notify-v0.2.0`** tag that fires the workflow. `npm pack` verified the tarball
  contains `dist/src/launch.js` + the new MCP tool.

Net effect: **loop finishes → tag pushed → CI publishes → `npx @trygocode/notify@latest`
serves the version with `launch` within minutes.** Users just re-run
`npx @trygocode/notify@latest setup`.

## 5. The only remaining human step (deploy asterisk)

The auto-publish workflow fails **closed** until the operator does a one-time setup:

- Create an **npm granular access token** (Read+Write, scoped to `@trygocode/notify`)
  and add it as the **`NPM_TOKEN`** repo secret in GitHub. Documented in
  `GOCODE_NOTIFY_MANUAL_STEPS.md` **§5b**.
- This is genuinely human-only: npm gates token creation behind account password + 2FA,
  and npmjs.com sits behind a Cloudflare Turnstile that blocks automated browsers — an
  agent cannot mint the token. Without the secret the workflow never publishes
  unauthenticated; it simply fails closed.

## 6. Security & isolation invariants (preserved)

- `user_id` resolved from the `gck_` key binding ONLY; `extra="forbid"` on the launch
  schema — no smuggled `user_id`.
- Minted OH JWT: bound user only, short TTL, never returned / logged / persisted.
- Rate-limit per key (10/10 min) → 429; `ralph:start` permission gate enforced.
- `runner_kind` validated; default `openhands-conversation`; per-user sandbox.
- No conversation transcript read or uploaded anywhere on this path.
- Deep links sanitized (no injection via `ide` / `prd_title` into the banner).
- Per-user isolation: cross-user launch + cross-user active-list both RED-on-leak and
  currently green.

## 7. Tests

Server `pytest` under `.pockethands-patches/v0/tests/` (push + ralph suites:
`test_notify_launch_*`, `test_loop_oh_jwt_mint`, `test_ralph_active`, …) cover auth
resolution, forbid-extra, exactly-one validation, cross-user smuggle rejection, mint
TTL/secrecy, origin sanitization, rate-limit, permission gate, and active-list
isolation. CLI `npm test` + `tsc` cover `launch()` and the new command/MCP tool. App
widget tests cover the badge, discovery merge, and deep-link routing.

---

## Cross-references

- **PRD:** `POCKETHANDS_REMOTE_AUTOPILOT_LAUNCH_PRD_2026-06-05.md`
- **Feature catalog:** `GOCODE_FEATURE_CATALOG.md` §12 (item #12, now ✅ SHIPPED)
- **Operator npm setup:** `GOCODE_NOTIFY_MANUAL_STEPS.md` §5b
- **Deploy runbook:** `pockethands/docs/POCKETHANDS_DEPLOY_RUNBOOK.md` §2
- **Package:** `@trygocode/notify` ≥ 0.2.0 (`tools/gocode-notify/`)
