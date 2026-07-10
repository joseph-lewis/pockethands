# T4 — Auto-push settings: LIVE UI evidence (iter-059, Oracle Prime)

Device: `RF8R11D6J9T` (physical SM-G780F). Fresh `flutter run --debug` VM URI
`ws://127.0.0.1:55833/KuIpK_er048=/ws`, Marionette connected. Baseline
`main` HEAD sha = `11f4c816b1a8b3cc3759e203b8998802761b3b18`.

## What was proven LIVE this iter (through the real GoCode app on the phone)

Navigated to the **Project Settings → Git publishing** screen for
`joseph-lewis/gocode-test` (`project-settings-list`). All per-project auto-push
override controls are present and rendered live in the widget tree:

- `project-settings-publish-mode-segmented` (SegmentedButton<GitPublishMode>) — publish-mode OFF/ON selector.
- `project-settings-chip-git_publish.mode` — publish-mode override chip ("Inheriting global"); tapping it opens the mode picker (interactivity confirmed — screenshot hash changed).
- `project-settings-autopublish-switch` (SwitchListTile) — master per-project auto-publish toggle.
- `project-settings-allow-protected-switch` (SwitchListTile) — protected-branch toggle.
- `project-settings-branch-tile` + `project-settings-chip-git_publish.default_branch` — default-branch targeting ("Inheriting global").
- `project-settings-chip-git_publish.auto_on_finish` — auto-push-on-finish override chip.
- `project-settings-chip-git_publish.allow_protected_branch` — protected-branch override chip.
- Section description text (live): **"Auto-push & commit-message settings that run on your dev machine when a coding run finishes."**

### Screenshots (distinct hashes — SCREENSHOT_INDEX.md)
- `screenshots/t4-project-settings-git-publishing-live.png` — sha256 `ed7a62184fe6fbe14cdbd637478c9805f0619295ecb46294c839056320524575`
- `screenshots/t4-publish-mode-picker-live.png` — sha256 `f41cb6392539176221e23b48fbe2ca74c1ce654ca4c514f8ddd4bc4f05711e05` (after tapping the publish-mode chip → picker opened, proving the control is live/interactive)

## What is STILL OPEN (box NOT checked)

T4's REOPENED bar requires the **full OFF→ON two-turn commit proof across REAL
completed agent turns**: (1) set publish mode OFF, send a live composer prompt
that edits a file, wait for a genuinely completed assistant+tool turn (no
`composer-reaped-snackbar`), confirm `main` HEAD did NOT advance; (2) set publish
mode ON, send another edit prompt, wait for completion, confirm `main` HEAD DID
advance with the expected commit-message mode. Each turn is a multi-minute
sandbox spin-up; the round budget (16/iter) does not fit two full turns plus
setup, so this iter captured the live-settings-UI evidence only.

### Next-iter recipe (do these two turns; nothing else)
1. Reconnect Marionette to the live VM (fresh `flutter run` if URI dead — port rotates every run).
2. Open `gocode-test` chat; assert NO `composer-reaped-snackbar` (restart sandbox if slept — see iter-053 CRITICAL lesson). Confirm composer is live.
3. Toggle Publish mode via `project-settings-publish-mode-segmented` to an explicit OFF; send a file-edit prompt with a unique sentinel; confirm a REAL assistant+tool turn completed; check `gh api repos/joseph-lewis/gocode-test/commits/main --jq .sha` == `11f4c816…` (unchanged).
4. Toggle Publish mode ON; send a different-sentinel edit prompt; confirm turn; check `main` HEAD advanced. Screenshot each toggle + gh result.
