# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] Tier config + entitlement store; everyone defaults Free.
- [x] `GET /entitlements` + app current-plan reflection.
- [ ] Stripe checkout + portal session routes (test mode); deep-link return.
- [ ] Webhook → entitlement transitions (active/past_due/canceled→Free), signed + idempotent.
- [ ] Plans screen + upgrade/manage UX + app-wide gating prompts.
- [ ] Enforcement: concurrent-loop cap, tier-aware idle→hibernate (reaper enabled), storage cap + auto-archive (+ Free 30-day history).
- [ ] Security review of webhook/secrets; isolation verified; `flutter analyze` clean; tests green; Sentinel pass; iOS+Android builds (debug+release) succeed.
- [ ] Create Stripe account/products/prices (test → live), set webhook endpoint + secret.
- [ ] Flip Stripe to **live mode** + bank link.
- [ ] Trademark / entity / EULA + privacy policy text.
- [ ] App Store / Play submissions (web-checkout-compatible).
- [ ] Set prod env (Stripe live keys, webhook secret) on WSL + rebuild image (runbook).
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
