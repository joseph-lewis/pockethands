# Nav call-site audit — `context.go` / `context.goNamed`

> **Task:** T-NV-M1 (PocketHands NAV_OVERHAUL, PRD §4 Phase 2).
> **Produced:** 2026-05-27 (Ralph iter-004).
> **Purpose:** Inventory every `context.go(` / `context.goNamed(` call site so
> T-NV-M2 knows exactly which sites to convert to `push`/`pushNamed` and which
> legitimately keep `go` (replace-stack). This is an audit artifact — **no code
> is changed in this iter.**

## Method

```
cd pockethands
grep -rn "\.goNamed(" lib/features/
grep -rn "\.go("      lib/features/
# plus a codebase-wide sweep outside lib/features for completeness (DoD §6)
grep -rn "\.go(\|\.goNamed(" lib/ | grep -v lib/features/
```

`home_screen.dart` is intentionally absent below: Phase 0 (commit `e024677`)
already migrated all ~10 of its AppBar entry points from `goNamed` → `pushNamed`.
A re-grep confirms zero `go`/`goNamed` remain in `home_screen.dart`.

## Decision key

- **PUSH** — drill-down navigation (list→detail, parent→child settings). The
  target must show a back arrow and return to the caller. `go` here is the bug
  (replaces the stack → `canPop()` false → no back button). This is the core of
  what the PRD fixes.
- **KEEP go** — legitimate replace-stack: app entry / landing flows (home,
  onboarding, sign-in, share-intent intake) and explicit "bail to root"
  fallbacks. Returning to these after they've done their job is wrong UX. Per
  DoD §6 each retained `go` should carry a `// nav: stack-replace intentional`
  comment.
- **Scope column** — IN = file is inside the PRD §5 file whitelist (Ralph may
  edit in T-NV-M2). OUT = outside the whitelist → if it needs a change, it is a
  FOLLOW-UP, not a T-NV-M2 edit.

---

## A. Call sites under `lib/features/` (T-NV-M1 primary scope)

| # | File:line | Call | Trigger | Decision | Scope | Rationale |
|---|-----------|------|---------|----------|-------|-----------|
| 1 | `settings/server/server_settings_screen.dart:110` | `goNamed(LinkedProvidersScreen.routeName)` | Tap "Linked Providers" `ListTile` inside Server Settings | **PUSH** | **IN** (`features/settings/**`) | Parent→child settings drill-down. User is inside Server Settings; tapping the row must push Linked Providers with a back arrow returning to Server Settings. This is exactly a settings-style screen per DoD §6. **→ Convert in T-NV-M2.** |
| 2 | `projects/project_list_screen.dart:282` | `goNamed(ProjectDetailScreen.routeName, queryParameters: {repo, gitProvider})` | Tap a repo row in the project list | **PUSH** (recommended) | **OUT** (`features/projects/**` not whitelisted) | List→detail drill-down; `go` here means Project Detail has no back arrow to the list. Correct fix is `push`, **but the file is outside the PRD §5 whitelist.** → **FOLLOW-UP** (do NOT edit in T-NV-M2). Not a "settings-style" screen, so it does not block DoD §6. |
| 3 | `share_intake/share_intake_screen.dart:119` | `goNamed(ChatScreen.routeName, pathParameters: {id})` | `_sendToConversation` — user picks a conversation to receive shared images | **KEEP go** | OUT | Share-intent **entry flow**. After dispatching the shared images to a chat, returning to the intake screen (images already consumed) is nonsensical — replace-stack is the correct UX, analogous to onboarding/sign-in. |
| 4 | `share_intake/share_intake_screen.dart:131` | `goNamed(ProjectListScreen.routeName)` | `_startNewChat` — user starts a fresh chat from the intake screen | **KEEP go** | OUT | Same entry-flow reasoning as #3. The intake screen has done its job once it hands off; it should not linger on the back stack. |
| 5 | `share_intake/share_intake_screen.dart:148` | `go('/')` | `_cancel` else-branch — user bails and the route stack can't pop | **KEEP go** | OUT | Explicit "bail to root" fallback (only when `!context.canPop()`). The happy path already uses `context.pop()`; this `go('/')` is the cold-start-share-intent safety net. Existing code comment (lines 134–140) documents the intent. |

**Summary of `lib/features/` sites:** 5 total → **1 PUSH conversion in scope** (#1),
1 PUSH recommended but out-of-scope → FOLLOW-UP (#2), 3 legitimately KEEP `go` (#3–#5).

---

## B. Call sites outside `lib/features/` (codebase-wide, for DoD §6 completeness)

| # | File:line | Call | Trigger | Decision | Scope | Rationale |
|---|-----------|------|---------|----------|-------|-----------|
| 6 | `app.dart:487` | `router.goNamed(ShareIntakeScreen.routeName)` | Router-level redirect when an OS share-intent arrives | **KEEP go** | IN (`app.dart` whitelisted) but no change needed | Entry-flow redirect — replace-stack is correct (the share intent IS the entry). No conversion. |
| 7 | `services/push_notification_service.dart:369` | (doc comment only — `///`) | — | **N/A** | OUT | Not a live call site; it's a docstring describing the deep-link contract. |
| 8 | `services/push_notification_service.dart:413` | `router.goNamed(ChatScreen.routeName, ...)` | Push-notification deep-link tap opens a conversation | **KEEP go** | OUT (`*_service.dart`, PRD §2 forbids) | Deep-link entry = replace-stack (correct). Also a service file → out of scope by PRD §2 "no `*_service.dart` edits" regardless. |

None of the out-of-scope `go` sites reach a **settings-style** screen, so DoD §6
("no remaining `goNamed` that reaches a settings-style screen") is satisfiable by
converting only site **#1** in T-NV-M2.

---

## C. T-NV-M2 work order (derived from this audit)

1. **Convert (in scope):**
   - Site #1 — `server_settings_screen.dart:110` `goNamed` → `pushNamed`. One
     commit, run scoped `flutter test` after.
2. **Retain `go` with a `// nav: stack-replace intentional` comment** (DoD §6)
   where the file is in scope and we touch it: site #6 (`app.dart:487`). Sites
   #3–#5 and #8 are out of the whitelist — their `go` is correct but the comment
   addition is itself a FOLLOW-UP (see below) since we may not edit those files.
3. **FOLLOW-UPs to file in `docs/follow_ups.md`** (T-NV-M2 / a later pass):
   - `project_list_screen.dart:282` (#2) — list→detail should use `push` for a
     working back arrow, but `features/projects/**` is outside the PRD §5
     whitelist. Suggested fix: `goNamed` → `pushNamed` (queryParameters
     unchanged). Why deferred: out of NAV_OVERHAUL file scope.
   - Annotate the retained `go` sites in `share_intake_screen.dart` (#3–#5) and
     `push_notification_service.dart` (#8) with `// nav: stack-replace
     intentional` per DoD §6. Why deferred: those files are outside the whitelist.

---

*Audit complete. T-NV-M2 converts site #1 only; all other findings are either
legitimate `go` retentions or out-of-scope FOLLOW-UPs.*
