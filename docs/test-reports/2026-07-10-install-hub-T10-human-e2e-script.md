---
tags: [project-doc, pockethands, install-hub, e2e, human-checklist, flavours]
date: 2026-07-10
status: deferred-human
---
# T10 — Install Hub on-device E2E (HUMAN class) — Manual Verification Script

> **Why this is deferred to a human (per PRD convention).** T10 is explicitly
> tagged `(HUMAN class allowed per convention.)` in `.homer/prd.md` §5. It requires
> the **Marionette MCP** live-device driving loop (`runner.mcp.enabled = false` in
> this Homer config — no Marionette tools this run) AND a **WSL server redeploy** of
> the S1/S2/S3 install-target overlays (`.pockethands-patches/v0/…`), which the PRD
> §"environment/conventions" line and AGENTS.md rule 1 both mark as **HUMAN steps**.
> The server code + its unit tests (the *done bar* for server work) are already green
> (T1/T2/T3, committed). This checklist is the operator's on-device sign-off leg.
> Same a/b-split deferral pattern used for the T9(b) live-device Marionette leg.

## Preconditions (operator sets these up)

1. Physical device `RF8R11D6J9T` attached (`adb devices` shows it `device`), signed
   into GitHub + GitLab. (Emulator `emulator-5554` is the documented secondary.)
2. The `.pockethands-patches/v0/` overlays carrying `/api/v1/install/targets`,
   `/api/v1/install/icon`, and the flavour-aware APK build params are **deployed** to
   the WSL OpenHands server (deploy runbook §2.5 rebuild + restart). Verify:
   `curl -sS -H "Authorization: Bearer <JWT>" \
     "https://oh.jeltechsolutions.com/api/v1/install/targets?repo=<owner/repo>&git_provider=github&ref=main"`
   returns a JSON manifest (NOT the SPA HTML shell — HTML shell = route not deployed).
3. A debug build of the Flutter app installed & running on the device with its VM
   service URI captured (see `GOCODE_FULL_E2E_TEST_AND_FIX_PRD_2026-07-07.md` §"launch").
4. A **real test repo with ≥2 Flutter flavours** (e.g. a `shorebird.yaml` with
   `flavors:` + `lib/main_<key>.dart` per flavour) pushed to the signed-in account.

## Steps — multi-flavour APK install (the core T10 assert)

1. Open the repo in the app; tap the app-bar **Install / Open** action → lands on the
   **Install Hub** page (NOT the old sheet). ✅ if the new page renders.
2. Confirm **Websites** section renders first, then **Apps**, and the multi-flavour
   app shows **one row per flavour** (e.g. `App — Parent`, `App — Driver`), each with
   its own icon + `Install` button. ✅ if N flavours → N rows, correct labels/icons.
3. Tap **Install** on flavour **A** (e.g. "Parent"). Progress shows inline on the row.
   Background the app (open YouTube) → return → progress **re-attaches** (row still
   `installing`, badge visible). ✅ if job survived backgrounding.
4. When the Android install prompt fires, complete it. Row flips to **Open**.
5. **Assert the CORRECT flavour binary landed** (the crux of T10):
   ```bash
   adb -s RF8R11D6J9T shell pm list packages | grep <applicationId-of-flavour-A>
   ```
   ✅ if flavour A's `applicationId` (from the manifest / gradle `productFlavors`) is
   present and flavour B's is **absent** (unless separately installed).
6. Tap **Open** on flavour A's row → launches THAT app (intent by `applicationId`). ✅.
7. Repeat 3–6 for a second flavour to confirm each row installs ITS own binary/appId.

## Steps — website row deploy + open

8. On a Websites-section row, tap **Install** → web deploy runs (inline progress,
   dismissible/backgroundable per BUGA-1). On success the row flips to **Open**.
9. Tap **Open** → launches the live deployed URL in the browser. ✅.

## Global in-progress badge + auto-scroll

10. While a job runs, navigate away in the app; the app-bar action shows the animated
    in-progress badge from anywhere. Tap it → returns to the Hub and **auto-scrolls to
    the running row**. ✅ (widget-level behaviour already covered by T8 tests).

## Failure-path spot check

11. Force a failure (e.g. bad flavour/entrypoint). Row shows an error chip; tapping it
    opens the existing **"Send to AI" self-heal** card. ✅.

## Sign-off

- [ ] Multi-flavour: each flavour row installs ITS binary; `pm list packages` confirms
      the correct `applicationId` per row.
- [ ] Web row deploys and Open launches the live URL.
- [ ] Background/re-attach works (server keeps running; Hub re-attaches on return).
- [ ] Global badge + auto-scroll to running row.
- [ ] Failure → error chip → Send-to-AI card.

Operator records the outcome + screenshots under `docs/test-reports/` and, once green
on-device, this is the real done bar for the Install Hub client-side E2E.
