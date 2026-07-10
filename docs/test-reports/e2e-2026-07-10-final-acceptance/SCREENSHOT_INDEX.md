# Screenshot Evidence Index

> Audited evidence only. A row is not proof unless the image is visually reviewed and its hash is distinct where a transition is claimed.

| Task | Timestamp | Device | Action/state | Expected | Actual | Screenshot | Audit |
|---|---|---|---|---|---|---|---|
| T1 | 2026-07-10 | RF8R11D6J9T | Initial harness baseline | Physical GoCode baseline | Captured; retained as harness evidence | [t1-baseline-current-screen.png](screenshots/t1-baseline-current-screen.png) | Valid baseline |
| T2 | 2026-07-10 16:24:29 | RF8R11D6J9T | Live response/tool result | Response and file tool card visible | Captured | [t2-live-chat-response.png](screenshots/t2-live-chat-response.png) | Partial evidence only |
| T2 | 2026-07-10 16:24:53 | RF8R11D6J9T | Claimed reopened history | Distinct reopened state | Byte-identical to prior frame (SHA-256 `62416fff…`) | [t2-reopen-history.png](screenshots/t2-reopen-history.png) | INVALID transition proof; T2 reopened |
| T2 | 2026-07-10 16:31 | RF8R11D6J9T (live Marionette) | Live response/tool-result state | Response + file-created confirmation visible | Captured, SHA-256 `0cd4e17943…` | [t2-live-response-v2.png](screenshots/t2-live-response-v2.png) | Valid, distinct hash |
| T2 | 2026-07-10 16:31 | RF8R11D6J9T (live Marionette) | Home after closing chat | Recent-chat entry visible, distinct from response frame | Captured, SHA-256 `fdac13e4b8…` | [t2-home-after-close.png](screenshots/t2-home-after-close.png) | Valid, distinct hash |
| T2 | 2026-07-10 16:31 | RF8R11D6J9T (live Marionette) | Reopened transcript (same event IDs rehydrated) | Distinct from Home + response frames | Captured, SHA-256 `55ad85d633…` | [t2-reopened-transcript-v2.png](screenshots/t2-reopened-transcript-v2.png) | Valid, distinct hash — proves persistence |
| T2 | 2026-07-10 16:32 | RF8R11D6J9T (live Marionette) | Continuation turn response (context-aware recall of prior filename) | New agent reply referencing prior turn correctly | Captured, SHA-256 `740e302a7d…` | [t2-continuation-response.png](screenshots/t2-continuation-response.png) | Valid, distinct hash — proves context passed on resume |
| T2 | 2026-07-10 16:32 | RF8R11D6J9T (live Marionette) | Post-scroll transcript state | Transcript intact after swipe, no duplication | Captured, SHA-256 `d8c22d939a…` | [t2-scroll-check.png](screenshots/t2-scroll-check.png) | Valid, distinct hash |

## T4 auto-push live settings (iter-059)
- `screenshots/t4-project-settings-git-publishing-live.png` — Project Settings → Git publishing screen, all auto-push controls (sha ed7a6218…)
- `screenshots/t4-publish-mode-picker-live.png` — publish-mode chip tapped → picker open, proves control is live/interactive (sha f41cb639…)
