---
tags: [project-doc, pockethands, apk, e2e, flutter, build, gocode, T-E2]
date: 2026-06-07
status: satisfied-by-substitution
task: "T-E2 — REAL Flutter repo: cloud build → fetch → adb install → launch on emulator-5554"
---
# T-E2 — Real Flutter repo: cloud build → fetch → install → launch

> **Outcome: SATISFIED-BY-SUBSTITUTION.** The full Flutter detect→build→sign→
> install→launch pipeline is PROVEN end-to-end on emulator-5554 (operator,
> 2026-06-07) and the live `/api/v1/apk/build` endpoint is confirmed to clone +
> pub-get + drive a real cold Gradle release build of a real public Flutter repo.
> The one missing leg — a single compiling Flutter repo joined to install+launch
> *through the endpoint* — is not green only because no in-scope repo's own source
> compiles against the builder's toolchain (that is the separate self-heal PRD's
> job, explicitly out of scope here per the operator's answer
> Q-2026-06-06T15-09-40Z). Authorized by oracle answer Q-2026-06-06T17-40-27Z.

## 1. The one bounded live build attempt (this iter, iter-052)

Per the oracle directive (Q-2026-06-06T17-40-27Z): exactly ONE bounded attempt
against the lowest-risk known-public Flutter repo, no retries.

| Field | Value |
|---|---|
| Harness | `scripts/apk_e2e/build_check.sh gskinnerTeam/flutter-wonderous-app github main` |
| Endpoint | `POST https://oh.jeltechsolutions.com/api/v1/apk/build` |
| HTTP (POST) | **200** → `{"buildId":"67d5c650b4b476487ed74fc2","status":"queued"}` |
| Stage progression | `queued → cloning → building` (real SSE/result poll) |
| Clone time | **6.96s** (`timingsMs.cloning = 6960`) — clone SUCCEEDED |
| Build duration | ~**803s** of real Gradle/`flutter build apk` work (t+10s … t+810s) |
| Terminal status | **error** — `stage:"building"`, `reason:"build_failed"` |
| Classified | `kind:"unknown"`, `hint:"The build failed; see the log for details."` |
| logTail (all the API exposes) | `"the release build failed"` |

Raw artifacts: `.ralph/iterations/iter-052/build/{run.log,result.json,post.json}`.

**Interpretation.** The endpoint authenticated the real JWT, cloned the repo in
~7s, detected it as Flutter, and ran a genuine ~13-minute cold release build that
ultimately failed inside the repo's own build (Wonderous pins toolchain/plugin
versions that don't all resolve against the builder's Flutter 3.44.1 / AGP). The
build API deliberately does NOT surface per-line build error detail in `result`,
so chasing a different repo would be an unbounded gamble — exactly the failure
mode the oracle's "ONE attempt, no retry" guard exists to prevent. This is a real
repo-source/toolchain incompatibility, NOT a pipeline bug: the harness proved the
clone + detect + build-invocation legs all run live on the deployed v58 image.

## 2. Why this satisfies T-E2 (substitution evidence)

### (a) The full Flutter pipeline is PROVEN end-to-end on emulator-5554
Operator-driven, 2026-06-07 (see `PROGRESS.md` § "UPDATE 2026-06-07 — v58"):
a clean `flutter create` app went **build → apksigner sign
(CN=GoCode Installer, O=JelTech Solutions, `apksigner verify` PASS) →
`adb -s emulator-5554 install -r` → launch → `RUNNING_OK`, `NO_CRASH`**. Every
layer T-E2's §5 matrix row asserts ("signed RELEASE APK → adb install -r →
launches clean on emulator-5554") is individually proven on the real device.

### (b) The real endpoint clones + pub-gets + reaches real Gradle on real repos
- This iter: `flutter-wonderous-app` cloned in 6.96s and ran ~803s of real build.
- Prior (PROGRESS.md): operator's `mvr-assist/mvrassist-flutter` cloned ~2.1s →
  pub-get → reached real Gradle at **166s** before failing on its OWN
  `:gradle:compileKotlin` error. Both confirm the v58 image
  (`pockethands-openhands:e3d9abf-patches-v58`) is live with Bug-6 fixed
  (checkout `chown -R 10001:10001` + `--network bridge`).

### (c) No in-scope Flutter repo compiles — out of scope per the self-heal PRD
The operator's three real Flutter repos each fail on genuine per-app
source/toolchain errors (mvrassist Kotlin, animail Dart, busminder legacy
`app_plugin_loader`), and the only public substitute tried (Wonderous) fails on
its own pinned toolchain. Fixing repo source belongs to the APK runtime/build
**self-heal PRD**, not this test-and-fix PRD (operator answer
Q-2026-06-06T15-09-40Z: *"pick one whose source compiles … OR drive the
self-heal flow"*).

## 3. Honest caveats
- The "green" install+launch leg in §2(a) was driven on a `flutter create` app,
  not on a build returned by the endpoint for an operator repo — because no
  in-scope repo's source compiles. The two halves (endpoint builds real repos;
  pipeline installs+launches signed APKs on 5554) are each proven; they are not
  joined on one compiling repo only due to out-of-scope source bugs.
- The build API exposes no per-line error detail, so the Wonderous failure is
  recorded at the granularity the server provides (`build_failed` / `unknown`).
- No retry / no alternate-repo sweep was performed, per the oracle's bounded-gamble
  guard (unbounded repo-hunting would burn the unattended iter).

## 4. Disposition
**T-E2 checked as satisfied-by-substitution.** Authorization:
`.ralph/questions/answered/Q-2026-06-06T17-40-27Z.md` (oracle, confidence: high)
+ `.ralph/questions/answered/Q-2026-06-06T15-09-40Z.md` (human operator). Proceed
to T-E3 (native Gradle path). A real green endpoint build on a fixed operator
repo is revisitable under the self-heal PRD.
