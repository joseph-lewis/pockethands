// Tests for the Developer-ID-SIGNED macOS notifier bridge (`mac_helper.ts`).
//
// Covers, with a fully INJECTED runner (zero real subprocesses, zero real
// banners, zero real signing): the install-to-stable-location flow, the
// launch-via-`open` + result-file round-trip, the auth-status cache, and the
// best-effort/total contract (missing bundle / non-macOS → unavailable).
import { test } from "node:test";
import assert from "node:assert/strict";
import { promises as fs } from "node:fs";
import os from "node:os";
import path from "node:path";
import {
  bundledHelperAppPath,
  installedHelperAppPath,
  ensureHelperInstalled,
  runHelper,
  requestMacPermission,
  macHelperStatus,
  notifyViaMacHelper,
  cachedAuthStatus,
  authStatusCachePath,
  HELPER_BUNDLE_ID,
  HELPER_APP_NAME,
  type HelperResult,
} from "../src/mac_helper.js";
import type { SpawnRunner } from "../src/desktop_notify.js";

/** A temp HOME so ~/.gocode is sandboxed per test. */
async function tmpHome(): Promise<string> {
  return fs.mkdtemp(path.join(os.tmpdir(), "gocode-machelper-"));
}

/** A temp dir holding a FAKE bundled .app (just enough for fs.access to pass). */
async function fakeBundle(): Promise<string> {
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-bundle-"));
  const app = path.join(dir, HELPER_APP_NAME);
  await fs.mkdir(path.join(app, "Contents", "MacOS"), { recursive: true });
  await fs.writeFile(path.join(app, "Contents", "MacOS", "GoCodeNotifier"), "#!/bin/sh\n");
  return app;
}

/**
 * A runner that simulates the SIGNED helper: on an `open … --args <cmd>` launch
 * it writes `result` to the GOCODE_RESULT_FILE (mimicking the Swift side), and
 * records every call. `cp`/`lsregister` succeed.
 */
function helperRunner(result: HelperResult, openCode = 0): {
  run: SpawnRunner;
  calls: Array<{ cmd: string; args: string[]; env?: NodeJS.ProcessEnv }>;
} {
  const calls: Array<{ cmd: string; args: string[]; env?: NodeJS.ProcessEnv }> = [];
  const run: SpawnRunner = async (cmd, args, opts) => {
    calls.push({ cmd, args, env: opts.env });
    if (cmd === "open") {
      const resultFile = opts.env?.GOCODE_RESULT_FILE;
      if (resultFile && openCode === 0) {
        await fs.writeFile(resultFile, JSON.stringify(result) + "\n", "utf8");
      }
      return { code: openCode, stdout: "", stderr: openCode === 0 ? "" : "open failed" };
    }
    // cp / lsregister / anything else → success
    return { code: 0, stdout: "", stderr: "" };
  };
  return { run, calls };
}

// ── path resolution ──────────────────────────────────────────────────────────

test("bundledHelperAppPath resolves to assets/GoCodeNotifier.app", () => {
  const p = bundledHelperAppPath();
  assert.ok(p.endsWith(path.join("assets", HELPER_APP_NAME)), `got ${p}`);
});

test("installedHelperAppPath lives under ~/.gocode/desktop", async () => {
  const home = await tmpHome();
  const p = installedHelperAppPath({ home });
  assert.ok(p.includes(path.join(".gocode", "desktop", HELPER_APP_NAME)), `got ${p}`);
});

test("HELPER_BUNDLE_ID is the distinct signed-helper id (not the legacy applet's)", () => {
  assert.equal(HELPER_BUNDLE_ID, "com.gocode.notify.helper");
  assert.notEqual(HELPER_BUNDLE_ID, "com.gocode.notify.desktop");
});

// ── install ──────────────────────────────────────────────────────────────────

test("ensureHelperInstalled copies the bundle + registers it, idempotently", async () => {
  const home = await tmpHome();
  const src = await fakeBundle();
  const { run, calls } = helperRunner({ ok: true, status: "authorized" });
  const dest = await ensureHelperInstalled({ home, run, bundledAppPath: src }, "0.6.0");
  assert.equal(dest, installedHelperAppPath({ home }));
  assert.ok(calls.some((c) => c.cmd === "cp"), "expected a cp -R of the bundle");
  assert.ok(calls.some((c) => c.cmd.endsWith("/Support/lsregister")), "expected lsregister");
  // Simulate the copy actually landing the binary so the idempotent path triggers.
  const destBin = path.join(dest!, "Contents", "MacOS", "GoCodeNotifier");
  await fs.mkdir(path.dirname(destBin), { recursive: true });
  await fs.writeFile(destBin, "#!/bin/sh\n");
  const before = calls.filter((c) => c.cmd === "cp").length;
  await ensureHelperInstalled({ home, run, bundledAppPath: src }, "0.6.0");
  const after = calls.filter((c) => c.cmd === "cp").length;
  assert.equal(after, before, "must not re-copy when already installed at this version");
});

test("ensureHelperInstalled returns undefined when the bundle is missing", async () => {
  const home = await tmpHome();
  const { run } = helperRunner({ ok: true, status: "authorized" });
  const dest = await ensureHelperInstalled(
    { home, run, bundledAppPath: "/nonexistent/GoCodeNotifier.app" },
    "0.6.0",
  );
  assert.equal(dest, undefined);
});

test("ensureHelperInstalled re-copies on a version change (upgrade)", async () => {
  const home = await tmpHome();
  const src = await fakeBundle();
  const { run, calls } = helperRunner({ ok: true, status: "authorized" });
  await ensureHelperInstalled({ home, run, bundledAppPath: src }, "0.6.0");
  const destBin = path.join(installedHelperAppPath({ home }), "Contents", "MacOS", "GoCodeNotifier");
  await fs.mkdir(path.dirname(destBin), { recursive: true });
  await fs.writeFile(destBin, "#!/bin/sh\n");
  const before = calls.filter((c) => c.cmd === "cp").length;
  await ensureHelperInstalled({ home, run, bundledAppPath: src }, "0.7.0"); // new version
  const after = calls.filter((c) => c.cmd === "cp").length;
  assert.equal(after, before + 1, "a version bump must re-copy the bundle");
});

// ── run via open + result file ────────────────────────────────────────────────

test("runHelper launches via `open --args` and parses the result file", async () => {
  const home = await tmpHome();
  const src = await fakeBundle();
  const { run, calls } = helperRunner({ ok: true, status: "authorized", granted: true });
  const res = await runHelper("request-permission", ["--timeout", "20"], { home, run, bundledAppPath: src }, "0.6.0");
  assert.equal(res.ok, true);
  assert.equal(res.status, "authorized");
  assert.equal(res.granted, true);
  const openCall = calls.find((c) => c.cmd === "open");
  assert.ok(openCall, "expected an open call");
  assert.ok(openCall!.args.includes("-n"), "must launch a fresh instance via -n");
  assert.ok(openCall!.args.includes("--args"), "must pass --args to the app");
  assert.ok(openCall!.args.includes("request-permission"), "must forward the subcommand");
  assert.ok(openCall!.env?.GOCODE_RESULT_FILE, "must set GOCODE_RESULT_FILE for the helper");
});

test("runHelper is unavailable on a non-macOS platform", async () => {
  const home = await tmpHome();
  const { run } = helperRunner({ ok: true, status: "authorized" });
  const res = await runHelper("status", [], { home, run, platform: "linux" });
  assert.equal(res.unavailable, true);
});

test("runHelper resolves to timeout when the helper never writes a result", async () => {
  const home = await tmpHome();
  const src = await fakeBundle();
  // open succeeds but writes NO result file → the poll loop must time out cleanly.
  const run: SpawnRunner = async () => ({ code: 0, stdout: "", stderr: "" });
  const res = await runHelper("status", [], { home, run, bundledAppPath: src, timeoutMs: 300 }, "0.6.0");
  assert.equal(res.status, "timeout");
  assert.equal(res.ok, false);
});

// ── auth-status cache ─────────────────────────────────────────────────────────

test("a request-permission run writes the auth-status cache", async () => {
  const home = await tmpHome();
  const src = await fakeBundle();
  const { run } = helperRunner({ ok: true, status: "authorized", granted: true });
  await requestMacPermission({ home, run, bundledAppPath: src }, "0.6.0");
  assert.equal(await cachedAuthStatus({ home }), "authorized");
});

test("a status run refreshes the cache; notify does NOT overwrite it as an auth status", async () => {
  const home = await tmpHome();
  const src = await fakeBundle();
  // First, a status run caches "denied".
  await macHelperStatus({ home, run: helperRunner({ ok: true, status: "denied" }).run, bundledAppPath: src }, "0.6.0");
  assert.equal(await cachedAuthStatus({ home }), "denied");
  // A notify run reports "posted" — must NOT clobber the cached auth status.
  await notifyViaMacHelper(
    { title: "T", body: "B", sound: true },
    { home, run: helperRunner({ ok: true, status: "posted", id: "x" }).run, bundledAppPath: src },
    "0.6.0",
  );
  assert.equal(await cachedAuthStatus({ home }), "denied", "notify must not change the auth-status cache");
});

test("cachedAuthStatus is undefined when no cache exists yet", async () => {
  const home = await tmpHome();
  assert.equal(await cachedAuthStatus({ home }), undefined);
  // And the path is under ~/.gocode/desktop.
  assert.ok(authStatusCachePath({ home }).includes(path.join(".gocode", "desktop", ".auth-status")));
});

test("notifyViaMacHelper forwards click target args", async () => {
  const home = await tmpHome();
  const src = await fakeBundle();
  const { run, calls } = helperRunner({ ok: true, status: "posted", id: "n1" });
  await notifyViaMacHelper(
    { title: "Done", body: "ok", sound: false, clickApp: "Cursor", clickPath: "/p/roj" },
    { home, run, bundledAppPath: src },
    "0.6.0",
  );
  const openCall = calls.find((c) => c.cmd === "open");
  assert.ok(openCall!.args.includes("notify"), "must invoke the notify subcommand");
  // sound:false → the pair "--sound" "0" appears in order.
  const soundIdx = openCall!.args.indexOf("--sound");
  assert.ok(soundIdx >= 0 && openCall!.args[soundIdx + 1] === "0", "sound:false → --sound 0");
  assert.ok(openCall!.args.includes("--click-app") && openCall!.args.includes("Cursor"));
  assert.ok(openCall!.args.includes("--click-path") && openCall!.args.includes("/p/roj"));
});
