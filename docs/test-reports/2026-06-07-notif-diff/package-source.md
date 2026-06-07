# T-N0 — `@trygocode/notify` source location + publish/local-link decision

**Date:** 2026-06-07
**Task:** T-N0 (Notification Differentiation PRD §2) — locate the `@trygocode/notify`
source repo, document the path, and record the publish-vs-local-link decision so the
rollout (§5) is unambiguous.

## TL;DR (the decision)

- **The canonical v0.2.0 TypeScript source IS present and git-tracked, IN THIS REPO**,
  at **`tools/gocode-notify/`** (name `@trygocode/notify`, version `0.2.0`).
- The PRD §1.0a "source-of-truth loss" premise is **stale**: it inspected only the
  old public mirror `/Users/bigsms/src/gocode-notify-public` (stuck at `0.1.2`,
  genuinely missing the 4 files). It did not know about the in-repo `tools/gocode-notify/`
  copy, which is at `0.2.0` and **has all 24 source files, including the four §1.0a
  calls "missing"** (`dedup_lock.ts`, `launch.ts`, `on_stop.ts`, `opencode.ts`).
- **Decision: edit in-repo (`tools/gocode-notify/src/`), rebuild with `npm run build`,
  and update the global install via `npm i -g .` (or `npm link`).** Defer any
  `npm publish` to the user — publishing is a human decision per PRD §5.2 / §7.

## Evidence

| Location | name | version | has the 4 "missing" files? | git-tracked? | Verdict |
|---|---|---|---|---|---|
| `tools/gocode-notify/` (this repo) | `@trygocode/notify` | **0.2.0** | **YES** — `dedup_lock.ts`, `launch.ts`, `on_stop.ts`, `opencode.ts` all present | YES (59 files, part of OpenHandApp / `joseph-lewis/pockethands`) | **CANONICAL SOURCE** |
| `/Users/bigsms/src/gocode-notify-public` | `@trygocode/notify` | 0.1.2 | NO | separate repo | stale public mirror (the one §1.0a saw) |
| `/opt/homebrew/lib/node_modules/@trygocode/notify` | `@trygocode/notify` | 0.2.0 | dist only (`dist/src/*.js`) | n/a | the globally-installed COMPILED package |

Commands used:
- `cat /opt/homebrew/lib/node_modules/@trygocode/notify/package.json` → version `0.2.0`,
  `repository: None`, `bin.gocode-notify = dist/src/cli.js`.
- `npm view @trygocode/notify version` → `0.2.0`; `repository` empty.
- `grep -rl '"@trygocode/notify"' /Users/bigsms/src --include=package.json` (excluding
  node_modules) → found the in-repo `tools/gocode-notify/` copies across the worktrees
  + main `OpenHandApp`, plus the `gocode-notify-public` mirror.
- `git ls-files tools/gocode-notify/` → 59 tracked files (it is part of this repo, NOT a
  submodule — `git -C tools/gocode-notify rev-parse --show-toplevel` resolves to the
  OpenHandApp worktree root).
- File-set diff: published `dist/src/*.js` = 24 modules; in-repo `src/*.ts` = the same 24
  modules. The 0.1.2 public mirror `src/*.ts` = 20 modules (missing the 4).
- Fidelity sniff: `dedup_lock.ts` = 159 lines (TS + JSDoc) vs compiled `dedup_lock.js`
  = 111 lines — consistent with a TS→JS build, not a divergent file.

## Impact on the rest of the PRD

- **§9 (Homer "v0.2.0 source reconstruction") is largely MOOT.** The source is not lost —
  it is in-repo at `tools/gocode-notify/`. The only legitimate remnant of §9 is an
  optional **fidelity audit** (diff the in-repo `src/*.ts` build output against the
  published `dist/src/*.js` to confirm byte-for-behavior parity, and add a `repository`
  field to `package.json`). That audit is out of scope for T-N0 and remains a separate
  task; this doc only records that the reconstruction-from-decompile work is unnecessary.
- **T-N3 (`--autopilot` flag) ALREADY EXISTS** in the in-repo source:
  - `tools/gocode-notify/src/cli.ts:254` — `if (flagBool(flags, "autopilot")) payload.autopilot = true;`
  - `tools/gocode-notify/src/send.ts:52` declares `autopilot?: boolean`; line 112 serializes
    `body.autopilot = true` when set.
  So T-N3 reduces to **verify + add a unit test** rather than implement.
- **T-N4 (`on_stop.ts` empty `repo_label` → cwd-basename fallback)** is a clean edit on a
  real, present, typed source tree (`tools/gocode-notify/src/on_stop.ts`) — no
  reconstruction needed before it.

## Rollout mechanics (for §5.2)

```
# edit tools/gocode-notify/src/*.ts, then:
cd tools/gocode-notify
npm run build          # tsc -p tsconfig.json  → dist/src/*.js
npm test               # node --test "dist/test/**/*.test.js"
npm i -g .             # OR: npm link  → updates the global gocode-notify CLI
# npm publish → DEFERRED to the user (human decision per §5.2 / §7).
```

## Conclusion

Editing the npm package is **NOT blocked**. The source lives at `tools/gocode-notify/`
in this repo. Future npm-package tasks (T-N3/T-N4) edit in-repo, rebuild, and relink the
global install locally; a public `npm publish` stays a human-gated step.
