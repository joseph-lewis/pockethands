# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] Claude-running-inside-Cursor produces **ONE** notification (source = Cursor); two genuinely different chats finishing together still produce **two**.
- [x] Single-source notifications (Cursor / Claude / OpenCode alone) unchanged; subagents still never notify.
- [x] FOLLOW-UP (T-N2): client fast-path lock in `tools/gocode-notify/src/on_stop.ts` (best-effort, fail-open defence-in-depth; server dedup in `dispatcher.py` is authoritative and shipped in iter-027).
- [x] Synced IDE chats appear on the **home** Recent list (badged read-only) and the external-IDE notification **deep-links into the synced chat**, not Home.
- [x] The home greeting shows the **true total** project count across linked providers (no flicker, no paint block).
- [x] Per-user isolation verified (dedup + synced surfacing); `flutter analyze` clean; unit/widget/CLI tests green; Sentinel pass (best-effort); iOS+Android builds (debug+release) succeed.
- [x] CLI change noted for the next `@trygocode/notify` publish; server change is an overlay baked at image build (operator rebuild step noted in the tracker).
<!-- TASKS_END -->

## Operator tail (release steps — NOT Ralph; documented here per the final task)

The notify dedup / sync / count PRD's code has landed. Two operator deploy steps
ship the server + CLI halves (full runbook:
`docs/POCKETHANDS_DEPLOY_RUNBOOK.md` → "GoCode Notify — cross-source dedup +
sync surfacing + true project count"):

1. **Server overlay rebuild + redeploy.** The cross-source dedup coalescer
   (T-N1) is the overlay file
   `.pockethands-patches/v0/openhands/server/push/dispatcher.py`. It is **baked
   at image build** — bump to the next free `e3d9abf-patches-v<N>` tag via the
   standard overlay Rebuild flow (Dockerfile `FROM` current live tag, `COPY` the
   changed `dispatcher.py`, in-container import smoke, flip `POCKETHANDS_IMAGE=`,
   `systemctl --user restart openhands-app`). Optional tuning knob:
   `GOCODE_NOTIFY_DEDUP_WINDOW_S` (default 8s). Pure Python overlay — no new pip
   deps, no DB migration.
2. **CLI publish.** The client fast-path lock (T-N2,
   `tools/gocode-notify/src/dedup_lock.ts` + `on_stop.ts`/`cli.ts`) ships on the
   next `@trygocode/notify` npm publish (bump from `0.1.6`, `npm publish`).
   Best-effort / fail-open; the server overlay is authoritative, so publish order
   relative to the image redeploy does not matter.

The Flutter halves (T-N3 true count, T-N4/T-N5 home sync surfacing + deep-link)
need no operator action — they ship with the normal mobile app release.

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
