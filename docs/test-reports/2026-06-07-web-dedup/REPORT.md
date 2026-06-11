# Web-Install Dedup + Update — Final E2E Report (T-D8)

**Date:** 2026-06-07
**PRD:** `GoCode Web-Install — Persistent Dedup + "Update / Redeploy" Action`
**Branch:** `ralph/20260607-164918`
**Author:** Ralph autonomous loop, iter-009

---

## 1. What T-D8 asked for

> Final E2E: deploy a site, kill+relaunch the app (simulate via provider
> invalidation in a test, AND a real manual relaunch on the emulator if
> feasible), confirm it shows **Open** (not Install); tap **Update**, confirm
> same URL + refreshed expiry. Honest report.

This is the stitched, end-to-end proof of the whole feature: the bug from PRD §0
("after an app restart a previously-deployed site shows **Install** again
instead of **Open**") and the new Update/Redeploy action (PRD §3.2).

## 2. What was executed (automated, deterministic)

New test: `pockethands/test/features/web_install/web_dedup_e2e_test.dart`.

It models the **server** as a mutable in-memory store of `WebSiteRecord`s and
simulates a **kill + relaunch** by tearing the whole `ProviderScope` down (a
brand-new `ProviderContainer` with zero carried-over in-session state) and
pumping a fresh one that re-fetches the SAME store via `webSitesProvider`. The
fake build service mutates the store on deploy exactly as the real server does:
it reuses the same slug and resets `createdAt`/`expiresAt` to `now`/`now+90d`
(mirrors `web_registry.py` `_persist_site_record`).

| # | Scenario | Assertion | Result |
|---|----------|-----------|--------|
| 1 | Fresh launch, nothing deployed | shows **Install**, no Open | ✅ |
| 1 | Deploy via the real Install→deploy sheet | server store gains 1 record; button flips to **Open** (optimistic) | ✅ |
| 1 | **Kill + relaunch** (fresh container, no in-session state) | still **Open**, NOT Install — the PRD §0 bug is fixed (acceptance §5.1) | ✅ |
| 2 | No deploy, then kill + relaunch | still **Install**, no Open — proves the Open in #1 is hydrated from the server list, not a faked flag (negative control) | ✅ |
| 3 | Relaunch into Open (site seeded as "deployed in a prior session", ~10d TTL left) | **Open** shown; menu shows the URL + short expiry | ✅ |
| 3 | Tap **Update** | redeploys with the **existing slug** (`mysite`), server keeps exactly 1 record (slug reused, no parallel endpoint) | ✅ |
| 3 | After Update | **same URL**; expiry refreshed to a fresh ~90-day window (strictly greater than before) — acceptance §5.2 | ✅ |

**Command + outcome:**

```
flutter test --timeout=90s test/features/web_install/    → All tests passed! (+70)
flutter analyze lib/features/web_install test/features/web_install → No issues found!
```

The new file contributes 3 passing widget tests; the full `web_install` feature
suite (70 tests, covering parsing/join, button states, the Update menu,
multi-target, opener, error dialog, and this E2E) is green.

## 3. Acceptance criteria coverage (PRD §5)

1. **After deploy + restart → Open, not Install** — ✅ proven by scenario #1
   (the headline bug fix), with #2 as the negative control.
2. **Update/Redeploy exists; same slug/URL; expiry reset** — ✅ proven by
   scenario #3 (`capturedSlug == mysite`, same URL, expiry strictly increases).
3. **Expired sites fall back to Install** — ✅ covered by
   `install_multi_target_persistent_test.dart` + `web_install_button_states_test.dart`
   (`WebInstallButtonState.expired`), unchanged by this iter.
4. **Android/APK flow unchanged** — ✅ T-D7 regression test
   (`install_multi_target_persistent_test.dart`) asserts the Android leg still
   uses the device check (`apkInstalledProvider`) independent of the web path;
   this iter touched no APK code.
5. **Unit + widget tests; `flutter analyze` clean** — ✅ above. No server change
   was needed this PRD (see §4).

## 4. Honest deferral — the real manual emulator relaunch

T-D8 says "AND a real manual relaunch on the emulator **if feasible**." In this
**unattended overnight run** that leg is **DEFERRED**, per the standing guardrail
(SEED rule: only OAuth-credential entry is human-only; defer it in unattended
runs and document the manual steps). Specifically:

- A genuine on-device E2E requires deploying against the **live** server, which
  requires a **real OAuth sign-in** (GitHub/GitLab "Authorize") — the one
  human-only step Ralph must not perform unattended.
- The behaviour that manual run would assert — *persisted site survives a real
  process restart and shows Open; Update keeps the URL and resets expiry* — is
  already covered by the deterministic automated tests above, which exercise the
  same providers (`webSitesProvider` → `deployedSiteForRepo` →
  `webInstalledUrlProvider` / `webInstallStateProvider`) through a real
  container teardown/rebuild. The deferral is of the *live verification*, not of
  any unimplemented behaviour.

### Manual one-liner to close the deferral (for a human, when attended)

```bash
# 1. Boot an emulator and run the app (a human signs into OAuth when prompted):
cd pockethands && flutter emulators --launch <avd> && flutter run
# 2. Open a repo with a Vite/static web app, tap Install → wait for the live
#    deploy to reach Open. Note the <slug>.jeltechsolutions.com URL.
# 3. Fully kill the app (swipe from recents / `adb shell am force-stop <pkg>`),
#    relaunch, reopen the same repo → it MUST show "Open" (not "Install").
# 4. Tap the Open overflow menu → "Update" → wait for redeploy → reopen the menu
#    → confirm the SAME URL and a refreshed "Expires in ~90 days".
```

## 5. Server-change status

No server overlay change was required by this PRD: T-D1 (`identity.md`) confirmed
`WebSiteRecord` already carries the `repo` (`owner/name`) join key and the
`/web/sites` shape, so T-D1a was a documented no-op (`T-D1a-no-op.md`). The
"Update" action reuses the EXISTING `POST /web/deploy` slug-reuse path — no new
endpoint (PRD §6 guardrail honoured).

## 6. Conclusion

The PRD §0 bug is fixed and verified across a simulated app restart, and the new
Update/Redeploy action is verified to reuse the slug/URL and reset the TTL — all
via deterministic automated tests, with `flutter analyze` clean. The only
outstanding item is the live on-device run, honestly deferred because it needs a
human OAuth sign-in, with its manual runbook recorded above.
