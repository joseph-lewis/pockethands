// Tests for the branded desktop-notification module (GOCODE_NOTIFY_DESKTOP PRD §3).
//
// Covers:
//   • per-platform command selection (macOS branded applet / osascript fallback,
//     Windows PowerShell toast, Linux notify-send) via an injected runner — zero
//     real subprocesses, zero real banners.
//   • the macOS branded path compiles the .app ONCE then reuses it.
//   • escaping helpers (AppleScript / PowerShell / XML) are injection-safe.
//   • best-effort contract: a failing/throwing runner never throws, resolves to
//     ok:false; an unsupported platform is a clean skip.
//   • the Windows toast XML carries the AUMID + branded text.
import { test } from "node:test";
import assert from "node:assert/strict";
import { promises as fs } from "node:fs";
import os from "node:os";
import path from "node:path";
import {
  notifyDesktop,
  requestDesktopPermission,
  buildWindowsToastScript,
  escapeAppleScript,
  escapePowerShellSingleQuoted,
  escapeXml,
  macAppPath,
  macClickTargetPath,
  writeMacClickTarget,
  WINDOWS_AUMID,
  APP_NAME,
  type SpawnRunner,
} from "../src/desktop_notify.js";
import { authStatusCachePath } from "../src/mac_helper.js";

/** A temp HOME so the macOS .app compile (and ~/.gocode) is sandboxed. */
async function tmpHome(): Promise<string> {
  return fs.mkdtemp(path.join(os.tmpdir(), "gocode-desktop-"));
}

/** A runner that records every call and returns a fixed exit code. */
function recordingRunner(code = 0): {
  run: SpawnRunner;
  calls: Array<{ cmd: string; args: string[]; input?: string; env?: NodeJS.ProcessEnv }>;
} {
  const calls: Array<{ cmd: string; args: string[]; input?: string; env?: NodeJS.ProcessEnv }> = [];
  const run: SpawnRunner = async (cmd, args, opts) => {
    calls.push({ cmd, args, input: opts.input, env: opts.env });
    return { code, stdout: "", stderr: code === 0 ? "" : "boom" };
  };
  return { run, calls };
}

// ── permission request ─────────────────────────────────────────────────────────

test("requestDesktopPermission (macOS): opens Settings + fires a priming banner", async () => {
  const home = await tmpHome();
  const { run, calls } = recordingRunner(0);
  const res = await requestDesktopPermission({
    platform: "darwin",
    home,
    run,
    log: () => {},
    // This test covers the LEGACY fallback (open Settings + applet priming
    // banner). Skip the SIGNED-helper dialog path so it doesn't try to install +
    // poll the real bundle (covered separately in mac_helper.test.ts).
    skipSignedHelper: true,
  });
  assert.equal(res.platform, "darwin");
  assert.equal(res.openedSettings, true, "should open the Notifications settings pane");
  assert.equal(res.primed, true, "should fire a priming banner");
  // It must have opened the Notifications settings deep-link.
  const openCall = calls.find(
    (c) => c.cmd === "open" && c.args.some((a) => a.includes("com.apple.preference.notifications")),
  );
  assert.ok(openCall, "expected `open x-apple.systempreferences:...notifications`");
  // And it must have gone through the branded banner path (osacompile).
  assert.ok(calls.some((c) => c.cmd === "osacompile"), "expected the branded bundle to be (re)built");
});

test("requestDesktopPermission (macOS): SIGNED helper grant short-circuits the Settings hunt", async () => {
  const home = await tmpHome();
  const bundleDir = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-bundle-"));
  const fakeApp = path.join(bundleDir, "GoCodeNotifier.app");
  await fs.mkdir(path.join(fakeApp, "Contents", "MacOS"), { recursive: true });
  await fs.writeFile(path.join(fakeApp, "Contents", "MacOS", "GoCodeNotifier"), "#!/bin/sh\n");
  const calls: Array<{ cmd: string; args: string[]; env?: NodeJS.ProcessEnv }> = [];
  const run: SpawnRunner = async (cmd, args, opts) => {
    calls.push({ cmd, args, env: opts.env });
    if (cmd === "open" && opts.env?.GOCODE_RESULT_FILE) {
      await fs.writeFile(
        opts.env.GOCODE_RESULT_FILE,
        JSON.stringify({ ok: true, status: "authorized", granted: true }) + "\n",
      );
    }
    return { code: 0, stdout: "", stderr: "" };
  };
  const res = await requestDesktopPermission({
    platform: "darwin",
    home,
    run,
    bundledAppPath: fakeApp,
    log: () => {},
  });
  assert.equal(res.primed, true);
  // On a real signed grant we do NOT need to open System Settings.
  assert.equal(res.openedSettings, false, "a signed grant must not need the Settings hunt");
  assert.ok(/native macOS permission dialog/i.test(res.message), `unexpected message: ${res.message}`);
  // It must have launched the signed helper's request-permission via open.
  assert.ok(
    calls.some((c) => c.cmd === "open" && c.args.includes("request-permission")),
    "expected the signed request-permission launch",
  );
  // And the auth-status cache must now read authorized.
  assert.equal((await fs.readFile(authStatusCachePath({ home }), "utf8")).trim(), "authorized");
});

test("requestDesktopPermission never throws on a failing runner (best-effort)", async () => {
  const home = await tmpHome();
  const { run } = recordingRunner(1); // every spawn 'fails'
  const res = await requestDesktopPermission({ platform: "darwin", home, run, log: () => {} });
  // Must still resolve a structured result, not throw.
  assert.equal(res.platform, "darwin");
  assert.ok(typeof res.message === "string" && res.message.length > 0);
});

test("requestDesktopPermission (linux): primes a banner, doesn't open Settings", async () => {
  const home = await tmpHome();
  const { run, calls } = recordingRunner(0);
  const res = await requestDesktopPermission({ platform: "linux", home, run, log: () => {} });
  assert.equal(res.openedSettings, false, "linux has no per-app grant pane to open");
  // Should have attempted a notify-send banner.
  assert.ok(calls.some((c) => c.cmd === "notify-send"), "expected a notify-send priming banner");
});

// ── platform selection ─────────────────────────────────────────────────────────

test("macOS: branded applet path is used when skipBranding is false", async () => {
  const home = await tmpHome();
  const { run, calls } = recordingRunner(0);
  const res = await notifyDesktop(
    { title: "GoCode — alerc8", body: "Finished", sound: true },
    { platform: "darwin", home, run, skipBranding: false, log: () => {} },
  );
  assert.equal(res.ok, true);
  assert.equal(res.platform, "darwin");
  // It must have compiled the .app (osacompile) then invoked the applet binary.
  const cmds = calls.map((c) => c.cmd);
  assert.ok(cmds.includes("osacompile"), `expected osacompile, got ${cmds.join(",")}`);
  const appletCall = calls.find((c) => c.cmd.endsWith("/Contents/MacOS/applet"));
  assert.ok(appletCall, "expected the branded applet binary to be invoked");
  // The banner text is passed via env vars the applet reads.
  assert.equal(appletCall?.env?.GOCODE_NOTIFY_TITLE, "GoCode — alerc8");
  assert.equal(appletCall?.env?.GOCODE_NOTIFY_MESSAGE, "Finished");
  assert.equal(appletCall?.env?.GOCODE_NOTIFY_SOUND, "1");
  // 2026-06-20: the bundle must be stamped with a CFBundleIdentifier (via
  // PlistBuddy) and registered with LaunchServices, or macOS 15/26 silently
  // drops the banner. Assert both happened on the branded build path.
  const plistCall = calls.find((c) => c.cmd === "/usr/libexec/PlistBuddy");
  assert.ok(plistCall, "expected PlistBuddy to stamp the CFBundleIdentifier");
  assert.ok(
    plistCall?.args.some((a) => a.includes("com.gocode.notify.desktop")),
    `expected the stable bundle id in the PlistBuddy args, got ${plistCall?.args.join(" ")}`,
  );
  assert.ok(
    calls.some((c) => c.cmd.endsWith("/Support/lsregister")),
    "expected the bundle to be registered with LaunchServices",
  );
});

test("macOS: SIGNED helper posts the banner when the auth-status cache says authorized", async () => {
  const home = await tmpHome();
  // Seed the auth-status cache so the hot path takes the signed route.
  const cache = authStatusCachePath({ home });
  await fs.mkdir(path.dirname(cache), { recursive: true });
  await fs.writeFile(cache, "authorized");
  // A fake bundled .app so ensureHelperInstalled succeeds, and a runner that
  // writes the helper's "posted" result for the open launch.
  const bundleDir = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-bundle-"));
  const fakeApp = path.join(bundleDir, "GoCodeNotifier.app");
  await fs.mkdir(path.join(fakeApp, "Contents", "MacOS"), { recursive: true });
  await fs.writeFile(path.join(fakeApp, "Contents", "MacOS", "GoCodeNotifier"), "#!/bin/sh\n");
  const calls: Array<{ cmd: string; args: string[]; env?: NodeJS.ProcessEnv }> = [];
  const run: SpawnRunner = async (cmd, args, opts) => {
    calls.push({ cmd, args, env: opts.env });
    if (cmd === "open" && opts.env?.GOCODE_RESULT_FILE) {
      await fs.writeFile(opts.env.GOCODE_RESULT_FILE, JSON.stringify({ ok: true, status: "posted", id: "x" }) + "\n");
    }
    return { code: 0, stdout: "", stderr: "" };
  };
  const res = await notifyDesktop(
    { title: "GoCode — proj", body: "Finished", sound: true },
    { platform: "darwin", home, run, skipBranding: false, bundledAppPath: fakeApp, log: () => {} },
  );
  assert.equal(res.ok, true);
  assert.equal(res.platform, "darwin");
  // It must have gone through the signed helper (open --args notify), NOT osacompile.
  const openNotify = calls.find((c) => c.cmd === "open" && c.args.includes("notify"));
  assert.ok(openNotify, "expected the signed helper notify path");
  assert.ok(!calls.some((c) => c.cmd === "osacompile"), "must NOT compile the applet when the signed path is used");
});

test("macOS: branded .app is compiled ONCE then reused on the next call", async () => {
  const home = await tmpHome();
  const { run, calls } = recordingRunner(0);
  const opts = { platform: "darwin" as const, home, run, skipBranding: false, log: () => {} };
  await notifyDesktop({ title: "A", body: "1" }, opts);
  // Pretend the applet now exists on disk (the real osacompile would create it).
  const appletBin = path.join(macAppPath({ home }), "Contents", "MacOS", "applet");
  await fs.mkdir(path.dirname(appletBin), { recursive: true });
  await fs.writeFile(appletBin, "#!/bin/sh\n");
  const before = calls.filter((c) => c.cmd === "osacompile").length;
  await notifyDesktop({ title: "B", body: "2" }, opts);
  const after = calls.filter((c) => c.cmd === "osacompile").length;
  assert.equal(after, before, "osacompile must not run again when the .app exists");
});

test("macOS: falls back to plain osascript when branding is skipped", async () => {
  const home = await tmpHome();
  const { run, calls } = recordingRunner(0);
  const res = await notifyDesktop(
    { title: "T", body: "B", sound: false },
    { platform: "darwin", home, run, skipBranding: true, log: () => {} },
  );
  assert.equal(res.ok, true);
  const osa = calls.find((c) => c.cmd === "osascript");
  assert.ok(osa, "expected an osascript fallback call");
  // No sound clause when sound is false.
  assert.ok(!osa!.args.join(" ").includes("sound name"));
  assert.ok(!calls.some((c) => c.cmd === "osacompile"), "must not compile when skipping branding");
});

test("Windows: powershell toast with the branded AUMID + text", async () => {
  const { run, calls } = recordingRunner(0);
  const res = await notifyDesktop(
    { title: "GoCode — repo", body: "Finished", sound: true },
    { platform: "win32", run, log: () => {} },
  );
  assert.equal(res.ok, true);
  assert.equal(res.platform, "win32");
  const ps = calls.find((c) => c.cmd === "powershell");
  assert.ok(ps, "expected a powershell call");
  assert.ok(ps!.input?.includes(WINDOWS_AUMID), "toast script must bind the GoCode AUMID");
  assert.ok(ps!.input?.includes("GoCode — repo"), "toast script must carry the title");
  assert.ok(ps!.input?.includes("CreateToastNotifier"), "must raise a WinRT toast");
});

test("Linux: notify-send with branded app name + icon", async () => {
  const { run, calls } = recordingRunner(0);
  const res = await notifyDesktop(
    { title: "T", body: "B" },
    { platform: "linux", run, skipBranding: false, log: () => {} },
  );
  assert.equal(res.ok, true);
  const ns = calls.find((c) => c.cmd === "notify-send");
  assert.ok(ns, "expected notify-send");
  assert.ok(ns!.args.includes("-a") && ns!.args.includes(APP_NAME), "must brand the app name");
  // summary + body are positional at the end.
  assert.equal(ns!.args[ns!.args.length - 2], "T");
  assert.equal(ns!.args[ns!.args.length - 1], "B");
});

// ── best-effort contract ────────────────────────────────────────────────────────

test("never throws: a runner that rejects resolves to ok:false", async () => {
  const run: SpawnRunner = async () => {
    throw new Error("kaboom");
  };
  const res = await notifyDesktop({ title: "T" }, { platform: "linux", run, log: () => {} });
  assert.equal(res.ok, false);
});

test("a non-zero runner exit resolves to ok:false (degrade, never block)", async () => {
  const { run } = recordingRunner(1);
  const res = await notifyDesktop({ title: "T" }, { platform: "win32", run, log: () => {} });
  assert.equal(res.ok, false);
  assert.equal(res.platform, "win32");
});

test("opts.env opt-out: GOCODE_NOTIFY_NO_DESKTOP via opts.env skips before spawning", async () => {
  const { run, calls } = recordingRunner(0);
  const res = await notifyDesktop(
    { title: "T" },
    { platform: "linux", run, env: { GOCODE_NOTIFY_NO_DESKTOP: "1" }, log: () => {} },
  );
  assert.equal(res.ok, false);
  assert.equal(res.platform, "unsupported");
  assert.match(res.error ?? "", /GOCODE_NOTIFY_NO_DESKTOP/);
  assert.equal(calls.length, 0, "must not spawn when disabled via opts.env");
});

test("Linux: sound:false passes the suppress-sound hint", async () => {
  const { run, calls } = recordingRunner(0);
  await notifyDesktop(
    { title: "T", body: "B", sound: false },
    { platform: "linux", run, log: () => {} },
  );
  const ns = calls.find((c) => c.cmd === "notify-send");
  assert.ok(ns, "expected notify-send");
  assert.ok(
    ns!.args.includes("-h") && ns!.args.includes("int:suppress-sound:1"),
    "sound:false must add the suppress-sound hint",
  );
});

test("unsupported platform is a clean skip", async () => {
  const { run, calls } = recordingRunner(0);
  const res = await notifyDesktop(
    { title: "T" },
    { platform: "aix" as NodeJS.Platform, run, log: () => {} },
  );
  assert.equal(res.ok, false);
  assert.equal(res.platform, "unsupported");
  assert.equal(calls.length, 0, "must not spawn anything for an unknown platform");
});

// ── escaping helpers ─────────────────────────────────────────────────────────────

test("escapeAppleScript escapes quotes and backslashes", () => {
  assert.equal(escapeAppleScript('a "b" \\ c'), 'a \\"b\\" \\\\ c');
});

test("escapePowerShellSingleQuoted doubles single quotes", () => {
  assert.equal(escapePowerShellSingleQuoted("it's a 'test'"), "it''s a ''test''");
});

test("escapeXml escapes the five entities", () => {
  assert.equal(escapeXml(`<a href="x" & 'y'>`), "&lt;a href=&quot;x&quot; &amp; &apos;y&apos;&gt;");
});

test("buildWindowsToastScript embeds escaped title/body and the AUMID", () => {
  const script = buildWindowsToastScript(
    { title: "Tom & Jerry", body: "<done>", sound: false },
    { aumid: "GoCode.Notify" },
  );
  assert.ok(script.includes("Tom &amp; Jerry"));
  assert.ok(script.includes("&lt;done&gt;"));
  assert.ok(script.includes("GoCode.Notify"));
  // sound:false → the silent audio element is present.
  assert.ok(script.includes('<audio silent="true"/>'));
});

// ── click-through (macOS, PRD §3.6) ──────────────────────────────────────────

test("writeMacClickTarget writes a TSV '<app>\\t<path>' line", async () => {
  const home = await tmpHome();
  await writeMacClickTarget({ app: "Cursor", projectPath: "/Users/me/proj" }, { home });
  const raw = await fs.readFile(macClickTargetPath({ home }), "utf8");
  assert.equal(raw, "Cursor\t/Users/me/proj\n");
});

test("writeMacClickTarget clears the file when there is no click target", async () => {
  const home = await tmpHome();
  // First write a target, then clear it — a click must no-op, not re-open a
  // STALE target from a previous banner.
  await writeMacClickTarget({ app: "Cursor", projectPath: "/p" }, { home });
  await writeMacClickTarget(undefined, { home });
  const raw = await fs.readFile(macClickTargetPath({ home }), "utf8");
  assert.equal(raw, "");
});

test("writeMacClickTarget collapses tabs/newlines so the single-line TSV is safe", async () => {
  const home = await tmpHome();
  await writeMacClickTarget(
    { app: "My\tApp", projectPath: "/a/b\n/c" },
    { home },
  );
  const raw = await fs.readFile(macClickTargetPath({ home }), "utf8");
  assert.equal(raw, "My App\t/a/b /c\n");
});

test("macOS: posting with a click target records it before invoking the applet", async () => {
  const home = await tmpHome();
  const { run } = recordingRunner(0);
  await notifyDesktop(
    {
      title: "✅ Cursor · proj — Agent finished",
      body: "proj · done",
      sound: true,
      click: { app: "Cursor", projectPath: "/Users/me/proj" },
    },
    { platform: "darwin", home, run, skipBranding: false, log: () => {} },
  );
  // The click-target file is written so a click on this banner opens Cursor.
  const raw = await fs.readFile(macClickTargetPath({ home }), "utf8");
  assert.equal(raw, "Cursor\t/Users/me/proj\n");
});

test("macOS: a later DISPLAY-ONLY banner does NOT clear an earlier clickable target", async () => {
  const home = await tmpHome();
  const { run } = recordingRunner(0);
  const opts = { platform: "darwin" as const, home, run, skipBranding: false, log: () => {} };
  // 1) A clickable banner records its target.
  await notifyDesktop(
    { title: "t1", body: "b1", sound: true, click: { app: "Cursor", projectPath: "/p1" } },
    opts,
  );
  // 2) A later banner with NO click (e.g. a webhook ping) must NOT wipe it —
  //    the earlier banner is still on screen and clicking it should still work.
  await notifyDesktop({ title: "t2", body: "b2", sound: true }, opts);
  const raw = await fs.readFile(macClickTargetPath({ home }), "utf8");
  assert.equal(raw, "Cursor\t/p1\n", "earlier clickable target survives a display-only banner");
});

test("macOS: the compiled applet AppleScript contains the click handler", async () => {
  const home = await tmpHome();
  const { run } = recordingRunner(0);
  await notifyDesktop(
    { title: "t", body: "b", sound: true, click: { app: "Cursor", projectPath: "/p" } },
    { platform: "darwin", home, run, skipBranding: false, log: () => {} },
  );
  // osacompile reads the .applescript source we wrote to ~/.gocode/desktop.
  const src = await fs.readFile(
    path.join(home, ".gocode", "desktop", "gocode-notify.applescript"),
    "utf8",
  );
  assert.ok(src.includes("on handleClick()"), "applet has a click handler");
  assert.ok(src.includes('open -a '), "click handler shells out to `open -a`");
  // The no-env branch (a click re-run) routes to the click handler.
  assert.ok(src.includes('if theTitle is "" then'), "detects click re-run via empty env");
});

test("macOS: a stale bundle (no version marker) is recompiled once", async () => {
  const home = await tmpHome();
  const { run, calls } = recordingRunner(0);
  const opts = { platform: "darwin" as const, home, run, skipBranding: false, log: () => {} };
  // First post compiles + stamps the version marker. Materialize the applet
  // binary on disk (the real osacompile would) so the reuse check can pass.
  await notifyDesktop({ title: "a", body: "b", sound: true }, opts);
  const appletBin = path.join(macAppPath({ home }), "Contents", "MacOS", "applet");
  await fs.mkdir(path.dirname(appletBin), { recursive: true });
  await fs.writeFile(appletBin, "#!/bin/sh\n");
  assert.equal(calls.filter((c) => c.cmd === "osacompile").length, 1, "compiled once");
  // A second post with the applet present AND the current marker → reuse.
  await notifyDesktop({ title: "c", body: "d", sound: true }, opts);
  assert.equal(
    calls.filter((c) => c.cmd === "osacompile").length,
    1,
    "reused — applet + current version marker both present",
  );
  // Remove the version marker to simulate a stale bundle from an older install.
  const dir = path.join(home, ".gocode", "desktop");
  for (const e of await fs.readdir(dir)) {
    if (e.startsWith(".bundle-v")) await fs.rm(path.join(dir, e));
  }
  // Next post must recompile (marker gone) even though the applet binary exists.
  await notifyDesktop({ title: "e", body: "f", sound: true }, opts);
  assert.equal(
    calls.filter((c) => c.cmd === "osacompile").length,
    2,
    "recompiled once the version marker was missing (stale bundle upgrade)",
  );
});
