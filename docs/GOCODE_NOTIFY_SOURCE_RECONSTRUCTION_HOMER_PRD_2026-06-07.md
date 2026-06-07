---
tags: [project-doc, gocode, notify, npm, source-reconstruction, homer-prd, tech-debt]
date: 2026-06-07
status: planned
---

# `@trygocode/notify` v0.2.0 Source Reconstruction (HOMER PRD)

> **Homer loop task.** Recover the LOST TypeScript source for the published
> `@trygocode/notify` v0.2.0 so the package has a real source of truth again.
> Hard prerequisite for any future edit to the notify package (e.g. the
> notification-differentiation PRD's npm tasks). Runs in
> `/Users/bigsms/src/gocode-notify-public` (its own repo), NOT OpenHandApp.

## 0. Problem

`@trygocode/notify` is **published + globally installed at v0.2.0**
(`/opt/homebrew/lib/node_modules/@trygocode/notify`, `dist/src/*.js`), but the
source repo `/Users/bigsms/src/gocode-notify-public` is stuck at **v0.1.2** and is
MISSING the TypeScript source for the modules added in 0.2.0. Whoever built and
published 0.2.0 never committed the source back — a source-of-truth loss (the same
lost-work class AGENTS.md rule 5 warns about). Until this is fixed, the package
cannot be cleanly edited or rebuilt.

## 1. Exact scope (verified 2026-06-07 by diffing dist/*.js vs src/*.ts)

**Missing source (only published `.js` exists — reconstruct these `.ts`):**
- `dedup_lock` — cross-source per-run dedup lock (short-TTL, repo+kind+minute).
- `launch` — `gocode-notify launch` (alias `autopilot`): hand a task to the server.
- `on_stop` — the end-of-turn dispatcher the stop hooks call.
- `opencode` — an opencode adapter (agent integration).

**Has source already (20 files):** agent, claude, cli, commit_message, config,
creds, cursor, detect, login, mcp, outbox, push, repo_key, rule-content, send,
settings, setup, status, uninstall, version.

**Also drifted:** the 20 source files may lag the published 0.2.0 `.js` — diff each
and update the `.ts` so a rebuild reproduces what's actually shipped.

**Sibling package:** `@trygocode/sync` (published, called from `~/.cursor/hooks.json`)
also has no local source — audit + flag (optional, ask user before reconstructing).

## 2. Tasks

- [ ] **T-SR1** — Inventory: for every `dist/src/*.js`, mark has-source / no-source;
  for has-source, `diff` compiled-from-current-`.ts` vs published `.js` to find
  drift. Write `docs/SOURCE_RECONSTRUCTION_INVENTORY.md`.
- [ ] **T-SR2** — Reconstruct `dedup_lock.ts` from `dedup_lock.js` — match repo
  conventions (JSDoc header, zero runtime deps, injectable deps for tests). Add a
  unit test mirroring the existing `dist/test/**` style.
- [ ] **T-SR3** — Reconstruct `on_stop.ts` (the most important — the dispatcher).
  Preserve EXACT behavior: settings resolve → auto-push branch vs plain `finished`
  send → cross-source dedup. Unit tests.
- [ ] **T-SR4** — Reconstruct `launch.ts` (+ `autopilot` alias) and `opencode.ts`.
  Unit tests for each.
- [ ] **T-SR5** — Reconcile the 20 drifted files so `npm run build` reproduces
  v0.2.0 behavior. Keep changes minimal + behavior-preserving.
- [ ] **T-SR6** — `package.json`: set version ≥ 0.2.0, ADD the missing `repository`
  field (points at this repo) so future publishes are traceable. `npm run build` +
  `npm test` green.
- [ ] **T-SR7** — Verify fidelity: build locally, install into a temp dir, run the
  CLI surface (`--help`, `send --kind finished --dry-run`, `on-stop --dry-run`,
  `send --autopilot --dry-run`, `launch --help`) and confirm parity with the
  published 0.2.0. Document in `docs/SOURCE_RECONSTRUCTION.md`.
- [ ] **T-SR8** — Commit + push all reconstructed source. Do NOT republish to npm
  in this task (that's a human decision); leave the tree build-ready. Note the
  reinstall command for the Mac in the report.

## 3. Acceptance criteria

1. Every v0.2.0 `dist` module has a corresponding `.ts` source in the repo.
2. `npm run build && npm test` pass; the build reproduces v0.2.0 behavior (CLI
   parity proven in T-SR7).
3. `package.json` has version ≥ 0.2.0 AND a `repository` field.
4. A `SOURCE_RECONSTRUCTION.md` documents what was decompiled, drift fixed, and how
   fidelity was checked.
5. Source committed + pushed. NO behavior change vs published 0.2.0 (this task is
   recovery only — enhancements come later).

## 4. Guardrails

- **Fidelity first, no behavior changes.** This is recovery, not refactor. Any
  enhancement (e.g. on-stop loop-detection) is a SEPARATE follow-up.
- **Match repo conventions** — the existing `.ts` files use JSDoc headers + zero
  runtime deps + injectable deps for testability. Reconstructed files must too.
- **The published `.js` is the source of truth for behavior** — when in doubt,
  the reconstructed `.ts` must compile to equivalent `.js`.
- **No secrets in git** (creds handling stays as-is). **Commit before any branch
  switch.** Best-effort everywhere — this is a notifier, never block a caller.
- Runs in `/Users/bigsms/src/gocode-notify-public`, NOT OpenHandApp.