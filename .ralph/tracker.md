# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [ ] §3 Gmail created, can sign in via browser, recovery email set
- [ ] §4 Cloudflare account created (domain registered OR clearly blocked with `human-needed` flag)
- [ ] §5 Stripe account created, Product + 2 Prices configured, webhook endpoint registered, test-mode keys captured
- [ ] §6 GitHub org `pockethands` exists, `landing` repo created
- [ ] §7 Landing page repo built locally (`npm run build` passes), deployed to Cloudflare Pages (`pages.dev` URL responds 200), Stripe Checkout function tested with test card
- [ ] §8 Email routing configured (or `human-needed` flag if §4 blocked)
- [ ] §9 All `.pockethands-patches/v0/openhands/server/billing/` files exist, `pytest tests/billing/ -v` passes 100%, `mypy` clean, `ruff check` clean
- [ ] §10 Final credentials file exists at `~/.config/openhandapp/business-credentials.json` (mode 0600), staging file deleted, runbook written
- [ ] Sentinel reviewed every phase + a final whole-PRD review; all critical/high findings either fixed or dismissed with reason in `sentinel_record_feedback`
- [ ] This PRD updated with §15 implementation-notes appendix
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
