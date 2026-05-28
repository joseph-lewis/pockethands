# Login With Either — UI/UX audit (§3.UX checklist)

> **Task:** T-LE-P5 — UX audit pass per §3.UX of `POCKETHANDS_NAV_OVERHAUL.md`
> on every Flutter screen this PRD touched.
> **Date:** 2026-05-28 (Ralph iter-044).
> **Scope of fixes:** cheap §3.UX categories applied inline; expensive items
> filed to `docs/follow_ups.md`.
> **Screenshots:** DEFERRED — per the standing E2E policy in
> `.ralph/guardrails.md`, Ralph does not boot the emulator. Before/after visual
> review is Joseph's at deploy time; this audit is a code-level pass over the
> 14 cheap-fix categories.

## Screens audited

The PRD's whitelisted Flutter UI surfaces (§5.2) that render widgets:

1. `lib/features/onboarding/steps/welcome_step.dart`
2. `lib/features/onboarding/steps/github_signin_step.dart` (now hosts both provider buttons)
3. `lib/features/settings/linked_providers/linked_providers_screen.dart`
4. `lib/features/settings/linked_providers/widgets/merge_dialog.dart`

(The other §5.2 files — `onboarding_controller.dart`,
`linked_providers_controller.dart`, `whoami_service.dart`,
`web_client_config_service.dart` — are controllers/services with no widget
tree, so the visual checklist does not apply.)

## §3.UX checklist results

Legend: ✅ pass · ✏️ fixed inline this iter · ➡️ deferred to `docs/follow_ups.md` · — n/a

| # | Category | welcome_step | github_signin_step | linked_providers_screen | merge_dialog |
|---|---|---|---|---|---|
| 1 | No RenderFlex overflows | ✅ | ✅¹ | ✅² | ✅³ |
| 2 | Tap targets ≥ 48×48 | ✅ | ✅ (`Size.fromHeight(52)`) | ✅ (Material buttons) | ✅ |
| 3 | Tooltip/Semantics on icon-only buttons | — | — (no icon-only buttons) | ✅ (refresh has `tooltip`; disabled primary-unlink has explanatory `Tooltip`) | — |
| 4 | Hard-coded colors → theme colors | ✅ | ✅ | ✅⁴ | ✅ |
| 5 | Consistent spacing tokens | ✅ (8/16/24/32) | ✅ | ✅ | ✅ |
| 6 | AppBar title fits 360dp | — (no AppBar) | — (no AppBar) | ✅ ("Linked Providers") | — |
| 7 | Helpful empty-state copy | — | ✅ (status row) | ✅ ("Not linked" + Link affordance) | — |
| 8 | Loading state (centered spinner) | — | ✅ (in-button spinner during sign-in) | ✅ (`_Spinner` centered) | ✅ (buttons disable while `_busy`) |
| 9 | Friendly + actionable error state | — | ✅ (`_SignInStatusRow` error path) | ✅ (`_ErrorBlock` + dedicated `_UnauthorizedErrorBlock` with "Sign in again") | ✅ (SnackBar on merge failure) |
| 10 | Form fields have labels | — | — | — | — (no form fields) |
| 11 | Destructive action: error styling + confirmation | — | — | ✏️ **Fixed** — Unlink already required an `AlertDialog` confirmation; the confirm button was `FilledButton.tonal` (default color). Restyled to `colorScheme.error`/`onError` to match item 11 and the `mcp_optout_confirm_dialog` convention. | ✅ (merge is non-destructive — archives, never deletes; `barrierDismissible: false` guards accidental dismissal) |
| 12 | Long text selectable / copyable | — | — | — (no raw paths/tokens shown) | — |
| 13 | Body padding ≥ 16dp | ✅ (h:24) | ✅ (h:24) | ✅ (ListTile + banner h:16) | ✅ (AlertDialog default insets) |
| 14 | Cards use `Card`/M3 equivalent | — (full-bleed step) | — | ✅ (`ListTile` rows + `Divider`) | — (dialog) |

¹ `github_signin_step` uses the established onboarding `Column` + `Spacer`
pattern (shared by every wizard step). Horizontal layout is overflow-safe
(`Expanded`/`Text.rich` in the hint + status rows). Extreme-short-height
vertical clipping is a pre-existing trait of the whole onboarding wizard, not
introduced by this PRD; not restructured here.
² Rows are `ListTile`s inside a scrollable `ListView`; the `_UnsupportedBanner`
and error/loading blocks use `Expanded`/scrollers. No fixed-width Rows.
³ Three dialog actions live in the `AlertDialog` `OverflowBar`, which wraps to a
vertical stack on narrow widths automatically — no manual overflow handling
needed.
⁴ The GitLab brand orange (`Color(0xFFFC6D26)`) in `_ProviderAvatar` is a
deliberate, documented brand color (item 4 explicitly exempts third-party logo
colors); everything else uses `Theme.of(context).colorScheme`.

## Inline fixes applied this iter

- **`linked_providers_screen.dart` — Unlink confirm button error styling.**
  The destructive "Unlink" confirmation (`_ProviderRow._onUnlink`) now styles
  its confirm `FilledButton` with `colorScheme.error`/`onError`, matching
  §3.UX item 11 and the existing `mcp_optout_confirm_dialog.dart` pattern. No
  behaviour change; existing widget tests (which assert on the row-level
  `TextButton` "Unlink", not the dialog confirm) are unaffected.

## Deferred to `docs/follow_ups.md`

- **[high] Onboarding "Sign in with GitLab" button is rendered but permanently
  disabled.** `signInWithGitLab()` exists in the controller (T-LE-F2) but the
  button's `onPressed` is still the T-LE-F1 stub (`null`). Wiring it is a logic
  change, out of scope for a §3.UX visual pass — filed for a follow-up task.
- **[low] "Link GitHub" affordance for a GitLab-primary user** (already filed
  under LOGIN_WITH_EITHER from T-LE-F4) — the not-linked GitHub secondary row
  has no Link button because there is no client-side `linkGithub()` yet.

No expensive whole-screen redesigns, animation, or i18n issues were spotted on
these four surfaces.
