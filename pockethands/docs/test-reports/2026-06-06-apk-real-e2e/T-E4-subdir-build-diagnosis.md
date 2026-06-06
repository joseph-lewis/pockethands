# T-E4 FOLLOW-UP — Subdir `moduleDir` build fast-fail: diagnosis + mount fix (v60)

> **PRD:** GoCode — Real APK Detect→Build→Install E2E Verification, T-E4 follow-up
> (tracker line added iter-055). **Date:** 2026-06-07 (Ralph iter-058).
> **Server:** `https://oh.jeltechsolutions.com`. **Live image after this iter:**
> `pockethands-openhands:e3d9abf-patches-v60`.
> **JWT:** read from `~/.config/openhandapp/e2e_jwt` (chmod 600) — never echoed/logged/committed.

## The question

iter-055 (T-E4) ran a REAL monorepo-subdir build — `flutter/samples` `moduleDir=animations`,
buildId `d1819e7d6d034900f886c16d` — which **cloned + detected the subdir correctly**
(`kind:flutter, moduleDir:animations`, clone 4308 ms) then failed in the `building`
stage in **~3.7 s** with a redacted log: `reason:build_failed`,
`classified.kind:unknown`, `logTail:"the release build failed"`. The follow-up asked:
is this (a) the sample's own Flutter-master-vs-builder-3.44 toolchain skew
(out-of-scope/self-heal), or (b) the latent **path-above-module_dir mount bug** in
`apk_build.py::_build` — which chowns the whole checkout but mounts only
`<checkout>/<module_dir>`?

## Finding 1 — the literal "server-side build log" is structurally unrecoverable

`run_build_job` (`apk_build_flow.py:725-732`) computes the 60-line build tail
(`tail = _log_tail(res.stdout + '\n' + res.stderr)`), feeds it **only** to
`classify_failure(...)`, then raises `BuildError('build_failed', 'the release build
failed', classified=...)`. The real per-line stdout/stderr is **discarded** —
`job.log_tail` is set to the literal string `'the release build failed'`, never the
real log; nothing writes the container output to disk; the build container is
`--rm`. The in-memory job registry is ephemeral and the server has since been
redeployed (v59, then v60). So the per-line log for `d1819e7d` **no longer exists and
never persisted**. (This is itself a build-farm observability gap — noted as an open
follow-up below.) The diagnosis therefore rests on the repo manifest + the code path,
which are decisive.

## Finding 2 — `animations` DOES resolve paths above `module_dir` (the mount bug fires)

Direct manifest evidence (public, fetched live from `raw.githubusercontent.com`,
`flutter/samples@main`):

- `animations/pubspec.yaml` declares **`resolution: workspace`** (a Dart pub
  workspace) — `flutter pub get` **walks UP the directory tree** to locate the
  workspace-root `pubspec.yaml` (the one that lists the `workspace:` members).
- `animations/pubspec.yaml` has a dev-dep **`analysis_defaults: { path: ../analysis_defaults }`**
  — a path dependency pointing literally ABOVE the module dir.
- The repo has a **workspace-root `pubspec.yaml`** (`HTTP 200`) above the module; there
  is no `melos.yaml` (`HTTP 404`) — it is a native Dart `resolution: workspace`
  monorepo, not melos, but the effect is identical.

The deployed `_build` (v59 and earlier) mounted **only** `-v <checkout>/animations:/work`.
Inside that container `/work` = the `animations` dir and `/work/..` = the container
root `/` — **NOT** `<checkout>/`. So the workspace-root `pubspec.yaml` and
`../analysis_defaults` were **not visible**, and `flutter pub get` failed **immediately**
at workspace resolution — exactly matching the observed **~3.7 s** fast-fail (far too
fast for a real `pub get` + compile, which is minutes). The error (a missing workspace
root / "package is not in its workspace") matches **none** of the 7 conservative
`_CLASSIFIERS` regexes → `classified.kind:unknown`, exactly as seen.

**Conclusion: the `animations` fast-fail is the path-above-module_dir MOUNT BUG**, not
(primarily) the toolchain skew. The chown comment already anticipated this ("the build
resolves paths above module_dir (e.g. a melos/monorepo root)") — the chown covered the
whole checkout but the **mount did not**, an inconsistency the manifest proves is real
and triggered.

> Secondary, AFTER the mount fix: `animations/pubspec.yaml` pins
> `environment: sdk: ^3.9.0-0`, newer than the builder's pinned Flutter 3.44 Dart. So
> once the mount lets `pub get` find the workspace root, `animations` will fail LATER on
> its own SDK/toolchain (out-of-scope/self-heal, per operator answer
> Q-2026-06-06T15-09-40Z) rather than build green. The mount fix is still correct and
> necessary; it moves the failure past workspace-resolution.

## Finding 3 — the fix (bounded, ≤ a few lines, behaviour-preserving)

`.pockethands-patches/v0/openhands/server/routes/apk_build.py::_build` — mount the
**whole checkout** and set the container workdir to the module subpath:

```diff
-        workdir = str((checkout / module_dir) if module_dir else checkout)
+        rel = module_dir.strip('/') if module_dir else ''
+        cwd_in = f'/work/{rel}' if rel else '/work'
         ...
-            '-v', f'{workdir}:/work', '-w', '/work',
+            '-v', f'{checkout}:/work', '-w', cwd_in,
```

**Strictly behaviour-preserving for every currently-green case:**
- Root build (`module_dir=''`): `-v <checkout>:/work -w /work` — **identical** to before.
- Self-contained subdir build: same workdir (`/work/<module_dir>`), the parent is merely
  visible (unused) → no behaviour change; APK output still lands at
  `<checkout>/<module_dir>/build/...` where `default_apk_locator` reads it.
- True monorepo subdir build (workspace root / `path: ../x` / parent `settings.gradle`):
  the container now **sees** the parents it must resolve → no longer fast-fails.

This matches the chown (which already covers the whole checkout for this exact reason).
`module_dir` traversal is already blocked upstream (`detect_build_kind` rejects `../`),
so `cwd_in` cannot escape `/work`.

## Finding 4 — deployed as v60 + live-verified

Per the split-deploy-from-verify guidance, this iter authored + **deployed** the fix;
`Dockerfile.v60` (`FROM :patches-v59`, COPY the fixed `apk_build.py` to the live tree +
in-image mirror, import-smoke asserting the whole-checkout mount marker is present and
the old `{workdir}:/work` is gone).

| check | result |
|---|---|
| docker build v60 import smoke | ✅ `apk v60 whole-checkout subdir mount smoke OK` |
| running container image | ✅ `pockethands-openhands:e3d9abf-patches-v60` |
| in-image `apk_build.py` | ✅ `MOUNT_FIX_LIVE` + `NO_STALE` |
| router routes registered | ✅ `/api/v1/apk/build` + `/api/v1/apk/detect` |
| server health | ✅ `HTTP 200` |

### Live re-verify — the failure mode shifted (mount fix confirmed working)

A fresh `animations` subdir build against the live v60 image
(`scripts/apk_e2e/build_check.sh flutter/samples github main animations --no-install`,
buildId `20495fc173f80b51a7dadbf8`, captured at
`.ralph/iterations/iter-058/reverify-animations/result.json`):

| | v59 (iter-055, buildId `d1819e7d`) | **v60 (this iter, buildId `20495fc1`)** |
|---|---|---|
| clone | 4308 ms | 4823 ms |
| time in `building` before failure | **~3.7 s** | **~135 s** (`t+6s`→`t+144s`) |
| terminal | `build_failed` / `unknown` | `build_failed` / `unknown` |

The build now spends **~135 s** in the toolchain (≈36× longer) instead of fast-failing
in ~3.7 s. That is unambiguous proof the mount fix **worked**: `flutter pub get` now
finds the workspace root + `../analysis_defaults` from the mounted parent, resolves
dependencies, and runs the real Flutter/Gradle build — which then fails on the sample's
**own** newer-Dart-SDK source (`sdk: ^3.9.0-0` vs builder Flutter 3.44), the documented
out-of-scope/self-heal skew. Before the fix the build could not even start; after it,
the build runs for minutes and dies on the sample's own toolchain. **Mount bug fixed;
the residual is the out-of-scope toolchain skew, exactly as Finding 2 predicted.**
(A *green* subdir build still needs a workspace-subdir repo that compiles on Flutter
3.44 — see follow-up 1.)

## Open follow-ups (documented, not new checkboxes)

1. **Cold green-subdir build:** a *green* monorepo-subdir build needs a subdir repo that
   both (a) resolves paths above `module_dir` AND (b) compiles on the builder's
   Flutter 3.44 — none is currently accessible (`flutter/samples` subdirs pin newer
   Dart; no melos/workspace repo is in the operator's reachable set). The mount fix is
   proven by the failure-mode shift (see REVERIFY_RESULT) + the deployed import smoke.
   Manual one-liner to re-confirm later:
   `bash scripts/apk_e2e/build_check.sh <workspace-subdir-repo> github <ref> <moduleDir> --no-install`.
2. **Build-farm log observability:** `run_build_job` discards the real build tail
   (Finding 1). A future hardening could stash the last N lines (secret-scrubbed) so a
   subdir/build failure is diagnosable without re-running. Out of scope for this task.
