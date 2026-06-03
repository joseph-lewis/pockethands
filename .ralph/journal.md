# Ralph Journal — Per-Iteration Log

> Each iteration appends a SHORT block here. Used to spot patterns across many iterations.
> Keep entries terse — full logs live in `.ralph/iterations/iter-NNN/`.

## Entry format

```
### iter-NNN @ YYYY-MM-DD HH:MM
- Task picked: <tracker line>
- Result: success | partial | failed
- Tests: pass | fail | skipped
- Lint: pass | fail | skipped
- Sentinel: pass | findings | unreachable | skipped
- Files changed: file1.dart, file2.dart
- Commit: <sha or "none">
- Notes: <one line, optional>
```

### iter-001 @ 2026-06-03 15:18
- Task picked: T-OC1 — `src/opencode.ts` writer (parity with `cursor.ts`).
- Result: success
- Tests: pass (no-op echo gate; project-wide `tsc --noEmit` clean)
- Lint: pass (no-op echo gate)
- Sentinel: skipped (infra 401 token_invalidated — reviewer model provider auth invalidated, 8/8 modules failed; skip_if_unreachable=true → gate passes per prompt §15)
- Files changed: tools/gocode-notify/src/opencode.ts (new)
- Commit: <pending>
- Notes: Phase-0 task, independent of the Notify hard-dependency. Step-3 on-demand rule SKIPPED gracefully (OpenCode has no auto-loaded standalone rule file; only shared AGENTS.md which we must not clobber) — spec permits "else skip gracefully". Wiring into setup.ts is T-OC2; tests T-OC3; out of scope this iter.

### iter-002 @ 2026-06-03 15:24
- Task picked: T-OC2 — wire it into `setup.ts`.
- Result: success
- Tests: pass (no-op echo gate; package suite 288/288 via `node --test`; `tsc --noEmit` clean)
- Lint: pass (no-op echo gate; tsc serves as type gate)
- Sentinel: skipped (infra 403 — reviewer model provider `cx/gpt-5.5-review` returned HTTP 403, 8/8 analyzer modules failed; skip_if_unreachable=true → gate passes per prompt §15; runId pq07nfyyb7x7zs2cxuxjkjql)
- Files changed: tools/gocode-notify/src/setup.ts, tools/gocode-notify/src/uninstall.ts, tools/gocode-notify/test/{claude,setup,uninstall}.test.ts
- Commit: <pending>
- Notes: Routed OpenCode → writeOpenCodeConfig in defaultConfigWriter and appended uninstallOpenCodeConfig to defaultUninstallers. Wiring necessarily invalidated 3 pre-existing tests that asserted the old 2-runtime/OpenCode-pending behavior — updated them (uninstall dispatcher now 3 runtimes; pending-fall-through tests retargeted to a hypothetical "Future Runtime"; detectStub generalized). Positive OpenCode install/uninstall coverage is T-OC3, kept out of scope.

### iter-003 @ 2026-06-03 15:38
- Task picked: T-OC3 — tests (mirror `cursor.test.ts` / `claude.test.ts`).
- Result: success
- Tests: pass (no-op echo gate; package suite 299/299 via `node --test`; `tsc --noEmit` clean)
- Lint: pass (no-op echo gate; tsc serves as type gate)
- Sentinel: skipped (infra 401 token_invalidated — reviewer model `cx/gpt-5.5-review` returned HTTP 401, 9/9 analyzer modules failed; skip_if_unreachable=true → gate passes per prompt §15; runId sevq567iol5n2aor1iaozr3r)
- Files changed: tools/gocode-notify/test/opencode.test.ts (new)
- Commit: <pending>
- Notes: opencode.test.ts was found pre-existing-but-untracked in the working tree (left by a prior iter); verified it compiles + all 299 tests green, then committed it under T-OC3. Coverage matches spec: fresh-install shape + plugin contents, MERGE preserve (user mcp server + top-level keys), byte-identical idempotency, surgical uninstall (marker-checked plugin removal, user file untouched), empty-mcp-object drop, no-op + idempotent uninstall, malformed-json-as-write-failure (no clobber), defaultConfigWriter routing, and the setup() all-three-runtimes integration test (real detector + real defaultConfigWriter, temp HOME). Tests-only, no source change. dist/ is gitignored (not committed).

### iter-004 @ 2026-06-03 15:42
- Task picked: T-OC4 — docs.
- Result: success
- Tests: pass (no-op echo gate; README-snippet suite 4/4 re-run after edit; `npm run build` clean)
- Lint: pass (no-op echo gate)
- Sentinel: skipped (infra 401 token_invalidated — reviewer model `cx/gpt-5.5-review` auth invalidated, 8/8 analyzer modules failed; skip_if_unreachable=true → gate passes per prompt §15; runId qb0c5uywcws5ixdjcndpgxic)
- Files changed: tools/gocode-notify/README.md
- Commit: <pending>
- Notes: README already listed OpenCode in title/description/install + package.json description already enumerates it (no change needed there). Added the missing OpenCode `session.idle` mechanism to the "three triggers" table row A, a one-line blockquote documenting the plugin (~/.config/opencode/plugin/gocode-notify.js → on-stop --source opencode), the troubleshooting "hook doesn't fire" row, and the Layout table (src/opencode.ts). No "Claude + Cursor only" wording remained to remove. A linter race briefly reverted edits mid-iter; re-verified all four landed before commit.

### iter-005 @ 2026-06-03 15:50
- Task picked: Extend CLI `push.ts` `push-on-stop` with the §3 pull-before-push flow + `auto_push.pull_before_push` gate.
- Result: success
- Tests: pass (no-op echo gate; push suite 26/26; package suite 304/304 via `node --test`; `tsc --noEmit` clean)
- Lint: pass (no-op echo gate; tsc serves as type gate)
- Sentinel: skipped (infra 401 token_invalidated — reviewer model `cx/gpt-5.5-review` auth invalidated, 8/8 analyzer modules failed; skip_if_unreachable=true → gate passes per prompt §15; runId pgygy4d9gbsbwy9s6tu2himv)
- Files changed: tools/gocode-notify/src/push.ts, tools/gocode-notify/test/push.test.ts
- Commit: <pending>
- Notes: Inserted PRD §3 between commit (step 7) and push (step 8): fetch → isFastForwardPossible (merge-base --is-ancestor; code 1=diverged, 0/128=FF) → on divergence `pull --rebase --autostash` → clean refreshes short SHA + falls through to plain FF push; conflict collects unmerged files (diff --diff-filter=U), `rebase --abort` (autostash restores), NO push, error-class conflict signal, new outcome `conflict-aborted` (exit 0). Gate `auto_push.pull_before_push` default true; ===false opts back to FF-only. Never --force, never -X theirs/ours. DECISION: emitted the conflict as kind:"error" (PRD §4 says git_conflict IS error-class) rather than adding a `git_conflict` kind to send.ts NOTIFY_KINDS — that schema + deep-link payload + conversation_id are the later Phase 2/3 tasks; using "error" now avoids preempting them and is reversible. CLI has no conversation_id (dev-machine context) so no deep-link payload here. fetch failure (offline/new branch) falls through to the existing plain push. Server-sandbox parity is the next (separate) task.
