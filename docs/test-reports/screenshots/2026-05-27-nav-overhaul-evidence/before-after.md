# Home AppBar — Before / After (POCKETHANDS_NAV_OVERHAUL)

> Task T-NV-T3 (Phase 7). Pairs the original overflow evidence with the
> post-fix "final state" of the Home AppBar so the AC-UX1/AC-UX2/AC-UX3 +
> DoD §6.2 result is reviewable at a glance.
>
> The "after" frame is the Phase 0 emulator capture (`home_screen.dart` has
> not changed since commit `e024677`, so it remains the current final state).
> Both frames were taken on the **Medium_Phone_API_34** Android emulator
> (`emulator-5554`) in debug mode (note the `DEBUG` corner ribbon).

---

## Before — `RenderFlex OVERFLOWED BY 1` (QA finding W1)

![Home AppBar before — overflow](./2026-05-27-home-appbar-overflow.png)

`2026-05-27-home-appbar-overflow.png`

What's wrong:

- The red Flutter debug stripe **"OVERFLOWED BY 1"** is painted vertically across the title.
- The "PocketHands" title is mangled into **`Pock…Hands`** — the refresh icon overlaps the wordmark because the action row stole all the width.
- **7 items** compete for ~360 dp of AppBar width: `[● Online pill]` `PocketHands` `[refresh]` `[shield]` `[archive]` `[avatar]` — plus the `Projects` / `LLM Profiles` entry points that scrolled off-screen.
- The earlier `Flexible` + ellipsis patch (`home_screen.dart:144`) suppressed the runtime assert but the overflow was **still visually present** because there were simply too many AppBar items.

## After — clean 4-item row, full title, zero overflow

![Home AppBar after — fixed](./2026-05-27-home-appbar-after-fix.png)

`2026-05-27-home-appbar-after-fix.png` (Phase 0, commit `e024677`)

What's fixed:

- **No `OVERFLOWED BY 1` stripe** anywhere on the AppBar.
- The **full "PocketHands" title renders untruncated** — no `Pock…Hands`, no icon overlap.
- The compact **server-status pill** is now a dot-only mark in the `leading:` slot (label preserved in its `Tooltip` + `Semantics`), out of the title Row.
- The action row is reduced to the **max-4 set** (AC-6): server-status dot · title · **Projects** (folder) · **Settings** (gear) · **Avatar**. Every other settings entry point (Knowledge Health, MCP Catalog, Agent Config Sync, LLM Profiles, refresh/shield/archive) was relocated into the new Settings hub reachable via the gear.
- Comfortable breathing room between every item on the narrow viewport (AC-UX3).

---

## Verification cross-reference

| Acceptance criterion | How this pair demonstrates it |
| --- | --- |
| AC-UX1 (zero `RenderFlex OVERFLOWED` on 360/412/768 dp) | "After" frame shows no debug stripe; backed by the `test/home_screen_test.dart` viewport tests (`tester.takeException()` null on all three widths). |
| AC-UX2 (full "PocketHands" title, not ellipsized on 360 dp) | "After" frame shows the complete wordmark; "before" shows the `Pock…Hands` truncation it replaced. |
| AC-UX3 / AC-6 (action row reduced to max 4 items) | "After" frame shows status dot · Projects · Settings gear · Avatar. |
| DoD §6.2 (Home AppBar no longer shows the red "OVERFLOWED BY 1" debug stripe) | Direct before/after visual comparison above. |

> **Phase 7 emulator end-to-end (T-NV-T1):** the per-destination Settings-hub
> smoke screenshots remain **deferred** — the app gates every in-app screen
> behind a GitHub OAuth sign-in against a running OpenHands server, which the
> unattended Ralph loop cannot complete (no credentials, auth flow is
> out-of-scope). The Settings hub is covered instead by the 6 golden tests
> (T-NV-H4) and the widget-test suite. This Home-AppBar before/after pair is
> the live-emulator visual evidence that does not require auth.
