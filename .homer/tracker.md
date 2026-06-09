# Homer Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.
>
> Source PRD: docs/POCKETHANDS_NOTIFY_HUMAN_GATING_PRD_2026-06-08.md
> Package-only scope: changes live in `tools/gocode-notify/` (CLI) and
> `.pockethands-patches/v0/openhands/server/push/` (server overlay). NO
> Mac-specific / local-hook edits. Snippet-originated loop-script adoption only.

## Tasks

<!-- TASKS_START -->
- [x] T-S1: Server — add `PUSH_WORTHY_KINDS` frozenset + `_is_push_worthy(kind)` in `.pockethands-patches/v0/openhands/server/push/dispatcher.py`. Demote `ralph_question` + `ralph_advanced` to non-push info kinds (logged, never FCM'd); `send_for_event` early-returns 0 for non-push-worthy kinds after logging. Pytest: a `ralph_question` send attempts zero FCM legs; a `ralph_halted` send fans out as before.
- [x] T-S5: Server — add new silent `ralph_resumed` kind to `RALPH_KINDS` + `ACCEPTED_KINDS` (dispatcher.py) and to `ralph_events.py` (const + title/body, never pushed). Validate it routes to the stall state machine and never to FCM.
- [x] T-S4: Server — implement the per-(user,project) offline/quota-stall state machine in dispatcher.py (PRD §6.1): first `ralph_waiting` while armed pushes + →stalled; subsequent `ralph_waiting` while stalled DROPs; `ralph_resumed`/`ralph_completed`/`ralph_halted` re-arm; TTL safety valve (default 6h). Pytest: 5×waiting → exactly 1 push; waiting,resumed,waiting → 2 pushes; TTL expiry re-arms.
- [x] T-S2: Server — foreground presence store + `POST /api/v1/notify/presence` (JWT-authed, body `{conversation_id|null}`, `extra="forbid"`, 45s TTL, lazy eviction). Per-user isolation. Pytest: user A heartbeat never affects user B; null clears presence.
- [x] T-S3: Server — foreground suppression in `send_for_event` (PRD §5.3): for push-worthy kinds, suppress (return 0) when live-foreground chat == `conversation_id`. Pytest: same-chat foreground → 0 sends; different-chat → full fan-out; no/expired presence → full fan-out. Fail-open on lookup error (INV-2).
- [x] T-S6: Server — single shared `_gate_and_dispatch` so BOTH `/api/v1/notify/send` (notify_routes.py) and `/api/v1/ralph/notify` (routes/ralph.py) run the IDENTICAL gate (presence + stall + push-worthiness). No second classifier (INV-4). Pytest covers both entry routes.
- [ ] T-C1: CLI — extend `NOTIFY_KINDS` in `tools/gocode-notify/src/send.ts` to add `ralph_waiting` + `ralph_resumed`; update `isNotifyKind` and the `--kind` enum error string in `src/cli.ts`. node --test: `send --kind ralph_resumed` validates ok.
- [ ] T-CUR1: CLI — in `tools/gocode-notify/src/on_stop.ts`, parse the Cursor `stop` hook stdin JSON (when present) and map status→kind: `completed→finished`, `aborted→awaiting_input`, `error→error`. Back-compatible: absent/empty stdin → today's `finished`. Chosen kind flows through the same server gate. node --test stubs stdin per status and asserts the emitted kind.
- [ ] T-CUR2: CLI — in `tools/gocode-notify/src/cursor.ts`, ensure the `stop` hook command forwards the hook stdin to `on-stop` (add `--from-hook cursor` if the parser needs it). Idempotent re-merge via `setup --force`. node --test: merged hooks.json contains exactly our updated stop entry; uninstall strips it.
- [ ] T-L1: Snippet — update `tools/gocode-notify/snippets/ralph-homer.sh` to document the full kind contract (completed / halted-needs-human / waiting-edge / resumed) and show the edge-only `ralph_waiting`+`ralph_resumed` pattern. This snippet is the canonical contract loop scripts adopt.
- [ ] T-C2: CLI — bump `tools/gocode-notify/package.json` 0.2.0 → 0.3.0, `npm run build` to refresh `dist/`, update `README.md` kind table (incl. Cursor status→kind mapping for T-CUR4). Do NOT `npm publish` (operator-gated). `npm test` green.
- [ ] T-CUR4: CLI — document the Cursor `stop.status`→kind mapping in `tools/gocode-notify/README.md` (folded into the T-C2 0.3.0 bump). Verifiable: README contains the mapping table.
- [ ] T-COV3: CLI — third-party one-liner + discoverability (PRD §8.6). Document the single paste line (`gocode-notify send --kind finished --source <name> || true`) in `tools/gocode-notify/README.md`, AND have `gocode-notify status` (src/status.ts) echo a "To notify from your own script, add: …" hint. node --test: status output contains the hint when paired.
- [ ] T-COV4: CLI — `gocode-notify doctor` self-diagnostic (PRD §8.6 R10). New subcommand (or extend src/status.ts) printing a checklist: (1) paired? (2) server reachable? (3) which runner hooks installed (Cursor stop/needs-input, Claude Stop/Notification)? (4) is `gocode-notify` resolvable on PATH for non-login shells? Each ✗ prints the exact fix command. Always exit 0. node --test per check (stub fs/fetch).
- [ ] T-COV1: CLI/snippet — make the silent no-op LOUD (PRD §8.6). When a completion/halt notify is attempted but the CLI is absent or unpaired, write a clear one-line diagnostic; surface "⚠️ loop completion pushes will NOT reach your phone — run `gocode-notify login`" via `gocode-notify status`/`doctor`. No silent failure. node --test: unpaired status shows the warning.
- [ ] T-COV2: Snippet — crash-safe terminal notify (PRD §8.6). In `tools/gocode-notify/snippets/ralph-homer.sh`, document + provide a `trap`-based pattern so an UNEXPECTED loop exit (crash/kill) still fires one best-effort `loop_halted` push. Verifiable: snippet contains the trap pattern with `|| true` guards.
- [ ] T-COV5: Snippet/contract — document the "every terminal-exit path notifies" pattern (PRD §8.7 R12). In `tools/gocode-notify/snippets/ralph-homer.sh`, define a single `terminal_halt <kind> <detail>` helper pattern (set status + push_notify + break) so no loop-exit path can finish early WITHOUT a push. Verifiable: snippet documents the helper + lists the terminal kinds (halted/completed/waiting). NOTE: actually wiring it into `.cursor/skills/*/_loop_inner.sh` is a Mac-local follow-up (deferred section) — this task only ships the documented package-side contract/snippet.
<!-- TASKS_END -->

## Deferred / human-gated (NOT auto-run by this loop)

> These need a live server rebuild+deploy, a Flutter device, an npm publish, or
> an upstream Cursor bug fix — they are documented in the PRD and tracked here but
> intentionally left UNCHECKED for a human. The loop should NOT attempt them.

- T-L2: Loop scripts adopt the snippet contract (`.cursor/skills/.../_loop_inner.sh`) — Mac-local skill files, out of package scope; do as a follow-up commit.
- T-FE1 / T-FE2: Flutter presence heartbeat + deep-link/race-silence — needs the Flutter app + a device.
- T-CUR3: `AskQuestion` postToolUse hook — blocked on an upstream Cursor bug fix.
- Server overlay deploy (rebuild Docker image per runbook §2.5) + live verification — operator-gated.

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "homer: all tasks complete" message.
3. Write a summary to `.homer/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
