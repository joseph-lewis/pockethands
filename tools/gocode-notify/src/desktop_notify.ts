// `desktop_notify` — BRANDED native desktop notifications on the dev machine
// (GOCODE_NOTIFY_DESKTOP PRD §2). The companion to the phone push: when the
// agent finishes a turn / errors / a loop completes, the SAME event that pings
// your phone via FCM also raises a real OS banner on the computer you're sitting
// at — so you get told whether you're at your desk or away.
//
// SCOPE OF THIS MODULE: take a resolved {title, body, kind, sound} and raise ONE
// native banner on whatever OS we're on, BRANDED as "GoCode" with the GoCode
// icon. It owns the per-platform mechanics + the one-time branding setup; the
// DECISION of whether to fire (settings gating) lives in `on_stop.ts` / the CLI,
// exactly like the phone `send` path.
//
// Contract (mirrors `send.ts` — PRD §0.5 "Never block the agent"):
//   - Hard timeout (default 5s) — a wedged osascript/PowerShell can never hang a
//     hook's turn. Best-effort: NEVER throws, NEVER rejects; always resolves to a
//     {@link DesktopResult}. A failed banner must never block or fail the agent.
//   - Failures are appended to `~/.gocode/notify.log` (shared with the sender).
//
// BRANDING — the whole point of this module (zero new npm deps, OS tools only):
//   • macOS  → we `osacompile` a tiny "GoCode.app" AppleScript bundle ONCE into
//     `~/.gocode/desktop/GoCode.app`, drop the bundled GoCode `.icns`/PNG into
//     it, and invoke its `applet` binary. macOS attributes the banner to the
//     SENDING app bundle, so the notification shows "GoCode" + our icon (a bare
//     `osascript display notification` would show "Script Editor"). `osacompile`
//     ships with every macOS — no Xcode, no Swift, no Homebrew.
//   • Windows → we ensure a Start-Menu `.lnk` shortcut carrying our
//     AppUserModelID ("GoCode.Notify") exists ONCE, then raise a WinRT
//     `ToastGeneric` toast bound to that AUMID via inline PowerShell. Windows
//     keys the toast's app name + icon off the AUMID's shortcut, so the toast
//     reads "GoCode". PowerShell + WinRT ship with Windows 10/11 — no deps.
//   • Linux  → `notify-send -a GoCode -i <icon>` (the `-a` app-name + `-i` icon
//     flags brand it). libnotify is present on essentially every desktop distro.
//
// Zero runtime deps — Node built-ins only (child_process / fs / os / path / url),
// matching the package's zero-dependency rule.
import { spawn } from "node:child_process";
import { promises as fs } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { appendLog } from "./send.js";
import { gocodeDir, type PathOpts } from "./creds.js";
import {
  cachedAuthStatus,
  notifyViaMacHelper,
  requestMacPermission,
} from "./mac_helper.js";

/** Default banner timeout (PRD §2.4: 5s hard cap, same as the phone `send`). */
export const DEFAULT_DESKTOP_TIMEOUT_MS = 5000;

/** The Windows AppUserModelID the branded toast binds to (PRD §2.3). */
export const WINDOWS_AUMID = "GoCode.Notify";

/** The app/bundle display name every platform brands the banner with. */
export const APP_NAME = "GoCode";

/**
 * Version of the compiled macOS helper bundle. BUMP this whenever the applet's
 * AppleScript changes (e.g. the click handler added in 0.5.0) so an existing
 * install's stale `GoCode.app` is recompiled once instead of silently reused.
 * Tracked via a `~/.gocode/desktop/.bundle-v<N>` marker file.
 *
 * v3 (2026-06-20): inject a stable CFBundleIdentifier + register with
 * LaunchServices. macOS 15/26 silently DROP notifications from an app bundle
 * with no bundle id (osacompile's default applet has none), which is why
 * banners "succeeded" (osascript exit 0) but never appeared. Bumped so existing
 * id-less bundles get rebuilt once with the fix.
 */
export const MAC_BUNDLE_VERSION = 3;

/**
 * Stable CFBundleIdentifier stamped into the compiled `GoCode.app`. macOS keys
 * notification authorization (System Settings → Notifications) off this id, so
 * it MUST be stable across rebuilds for the user's "Allow" grant to persist and
 * for the app to even appear in the Notifications list. Reverse-DNS, matches
 * the GoCode brand namespace.
 */
export const MAC_BUNDLE_ID = "com.gocode.notify.desktop";

/** A notification kind label, only used for logging here (gating is upstream). */
export type DesktopKind = string;

/**
 * Env var that hard-disables ALL desktop banners regardless of settings — a
 * machine-level opt-out for headless servers, CI, SSH sessions, or any box where
 * a native banner makes no sense. Treated as truthy for any value other than the
 * usual falsy strings. Checked first thing in {@link notifyDesktop} so it can
 * never spawn a banner process. (The test suite also sets it so unit tests never
 * raise real OS banners.)
 */
export const DISABLE_DESKTOP_ENV = "GOCODE_NOTIFY_NO_DESKTOP";

/** True when {@link DISABLE_DESKTOP_ENV} is set to a truthy value. */
export function desktopDisabledByEnv(env: NodeJS.ProcessEnv = process.env): boolean {
  const raw = env[DISABLE_DESKTOP_ENV];
  if (raw == null) return false;
  const v = raw.trim().toLowerCase();
  return v !== "" && v !== "0" && v !== "false" && v !== "no" && v !== "off";
}

/** The platforms this module knows how to brand a banner on. */
export type DesktopPlatform = "darwin" | "win32" | "linux";

/**
 * Best-effort click target (PRD §3.6): what to open when the user clicks the
 * banner. Currently "open the IDE window for this project" — `app` is the macOS
 * app name (`open -a <app>`), `projectPath` is the project directory to focus.
 * On macOS this is wired through the branded applet's click handler (clicking a
 * banner posted by an AppleScript applet re-runs the applet — we detect that and
 * launch the IDE). On platforms where we can't wire a click action the banner is
 * display-only (the field is accepted but ignored).
 */
export interface ClickTarget {
  /** macOS app name to launch, e.g. "Cursor" / "Visual Studio Code". */
  app: string;
  /** Project directory to open/focus in that app (the agent's cwd). */
  projectPath: string;
}

/** What `notifyDesktop` was asked to show. */
export interface DesktopPayload {
  /** Banner title (e.g. "GoCode — alerc8"). Falls back to {@link APP_NAME}. */
  title?: string;
  /** Banner body — the human-readable line ("Finished · Refactor auth"). */
  body?: string;
  /** Notify kind, for logging/telemetry only (the caller already gated on it). */
  kind?: DesktopKind;
  /** Play the system notification sound with the banner (PRD §2.1 default on). */
  sound?: boolean;
  /** Best-effort: open the IDE window for this project when clicked (PRD §3.6). */
  click?: ClickTarget;
}

/** Structured result of {@link notifyDesktop}. Always resolved; never throws. */
export interface DesktopResult {
  /** True when the OS command exited 0 (banner raised). */
  ok: boolean;
  /** The platform we targeted (or "unsupported" when we have no path for it). */
  platform: DesktopPlatform | "unsupported";
  /** Human-readable reason on failure / skip — also written to the log. */
  error?: string;
}

/** The injectable shape of a "run this OS command" call (stubbed in tests). */
export type SpawnRunner = (
  cmd: string,
  args: string[],
  opts: { input?: string; timeoutMs: number; env?: NodeJS.ProcessEnv },
) => Promise<{ code: number; stdout: string; stderr: string }>;

/** Options for {@link notifyDesktop}. Every side-effecting dep is injectable. */
export interface NotifyDesktopOptions extends PathOpts {
  /** Override the detected platform (tests). Defaults to `process.platform`. */
  platform?: NodeJS.Platform;
  /** Command timeout (ms). Defaults to {@link DEFAULT_DESKTOP_TIMEOUT_MS}. */
  timeoutMs?: number;
  /** Injectable OS-command runner. Defaults to the real {@link defaultRunner}. */
  run?: SpawnRunner;
  /** Best-effort logger. Defaults to appending to `~/.gocode/notify.log`. */
  log?: (line: string) => void | Promise<void>;
  /** Timestamp source for log lines (defaults to ISO now). */
  timestamp?: () => string;
  /**
   * Per-call environment overlay. Merged over `process.env` for both the
   * machine-level {@link DISABLE_DESKTOP_ENV} opt-out check AND the spawned
   * notifier child process, so the two stay consistent (mostly for tests).
   */
  env?: NodeJS.ProcessEnv;
  /**
   * Skip the one-time branding setup (macOS .app compile / Windows shortcut).
   * When true the banner still fires but UNBRANDED (Script Editor / PowerShell).
   * Used as the automatic fallback when branding setup fails, and by tests.
   */
  skipBranding?: boolean;
  /**
   * Skip the preferred Developer-ID-SIGNED helper path on macOS and go straight
   * to the legacy `osacompile` applet. Used by tests (so banner-selection tests
   * don't depend on a built `.app`) and as a hard opt-out. The signed path is
   * already conditional on the user having GRANTED the signed helper, so this is
   * mostly a test/escape hatch.
   */
  skipSignedHelper?: boolean;
  /**
   * Version tag passed to the signed helper installer so a package upgrade
   * re-copies the bundle. Defaults to the empty string (install once); callers
   * that know the package version pass it to force a refresh on upgrade.
   */
  helperVersionTag?: string;
  /**
   * Override the path to the SIGNED bundle shipped in the package (tests). When
   * pointed at a nonexistent path the signed path resolves as unavailable and we
   * fall back to the applet — exactly what the legacy-path tests want.
   */
  bundledAppPath?: string;
}

/**
 * Default OS-command runner: spawn `cmd args`, optionally feed `input` on stdin,
 * capture stdout/stderr, and resolve with the exit code. NEVER rejects — a spawn
 * error (binary missing) resolves to a non-zero code so the flow treats it as a
 * skip, not a throw. A hard timeout kills a wedged child so a hook never hangs.
 */
export const defaultRunner: SpawnRunner = (cmd, args, opts) =>
  new Promise((resolve) => {
    let settled = false;
    const finish = (r: { code: number; stdout: string; stderr: string }) => {
      if (settled) return;
      settled = true;
      resolve(r);
    };
    let child: ReturnType<typeof spawn>;
    try {
      child = spawn(cmd, args, {
        stdio: ["pipe", "pipe", "pipe"],
        env: opts.env ? { ...process.env, ...opts.env } : process.env,
      });
    } catch (err) {
      finish({ code: 127, stdout: "", stderr: String(err) });
      return;
    }
    let stdout = "";
    let stderr = "";
    child.stdout?.setEncoding("utf8");
    child.stderr?.setEncoding("utf8");
    child.stdout?.on("data", (c) => (stdout += c));
    child.stderr?.on("data", (c) => (stderr += c));
    const timer = setTimeout(() => {
      try {
        child.kill("SIGKILL");
      } catch {
        // ignore
      }
      finish({ code: 124, stdout, stderr: stderr || "timeout" });
    }, opts.timeoutMs);
    child.on("error", (err) => {
      clearTimeout(timer);
      finish({ code: 127, stdout, stderr: stderr || String(err) });
    });
    child.on("close", (code) => {
      clearTimeout(timer);
      finish({ code: code ?? 1, stdout, stderr });
    });
    if (opts.input !== undefined) {
      try {
        child.stdin?.end(opts.input);
      } catch {
        // a broken pipe must not throw
      }
    } else {
      try {
        child.stdin?.end();
      } catch {
        // ignore
      }
    }
  });

/** Directory under `~/.gocode/` holding the branding helper (the .app / marker). */
export function desktopDir(opts?: PathOpts): string {
  return path.join(gocodeDir(opts), "desktop");
}

/**
 * Resolve the bundled GoCode icon shipped in the package's `assets/` dir. The
 * compiled module lives at `dist/src/desktop_notify.js`, so `assets/` is two
 * levels up (`dist/src/.. /.. /assets`). Returns the platform-appropriate file
 * (PNG everywhere; `.ico` is only meaningful to Windows but we ship PNG too).
 * Returns undefined when the asset can't be located (then we brand by name only).
 */
export function bundledIconPath(ext: "png" | "ico" = "png"): string | undefined {
  try {
    const here = path.dirname(fileURLToPath(import.meta.url)); // dist/src
    const candidate = path.resolve(here, "..", "..", "assets", `gocode-icon.${ext}`);
    return candidate;
  } catch {
    return undefined;
  }
}

/** Escape a string for safe embedding inside an AppleScript double-quoted literal. */
export function escapeAppleScript(s: string): string {
  return s.replace(/\\/g, "\\\\").replace(/"/g, '\\"');
}

/** Escape a string for safe embedding inside a PowerShell single-quoted literal. */
export function escapePowerShellSingleQuoted(s: string): string {
  return s.replace(/'/g, "''");
}

/** Escape text for safe embedding inside toast XML (the 5 XML entities). */
export function escapeXml(s: string): string {
  return s
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&apos;");
}

/**
 * Raise ONE branded native desktop banner for `payload`. Best-effort + total:
 * NEVER throws, NEVER rejects; always resolves to a {@link DesktopResult}, and
 * the caller can treat any result as "exit 0". Branding setup is one-time and
 * cached; if it fails the banner still fires unbranded (degrade, never block).
 */
export async function notifyDesktop(
  payload: DesktopPayload,
  opts: NotifyDesktopOptions = {},
): Promise<DesktopResult> {
  const platform = (opts.platform ?? process.platform) as NodeJS.Platform;
  const timeoutMs = opts.timeoutMs ?? DEFAULT_DESKTOP_TIMEOUT_MS;
  const run = opts.run ?? defaultRunner;
  const logLine = async (line: string): Promise<void> => {
    try {
      if (opts.log) await opts.log(line);
      else await appendLog(`DESKTOP: ${line}`, { home: opts.home, timestamp: opts.timestamp });
    } catch {
      // logging must never block the flow
    }
  };

  // Machine-level hard opt-out (headless / CI / SSH). Never spawn anything.
  // Honour a per-call `opts.env` override too (consistency with the runner,
  // which merges opts.env into the child env) — falling back to process.env.
  if (desktopDisabledByEnv({ ...process.env, ...(opts.env ?? {}) })) {
    await logLine(`disabled via ${DISABLE_DESKTOP_ENV} — skipped`);
    return { ok: false, platform: "unsupported", error: `disabled via ${DISABLE_DESKTOP_ENV}` };
  }

  const title = (payload.title ?? APP_NAME).trim() || APP_NAME;
  const body = (payload.body ?? "").trim();
  const sound = payload.sound !== false; // default ON (PRD §2.1)
  const click = payload.click;

  try {
    if (platform === "darwin") {
      return await notifyMac({ title, body, sound, click }, { ...opts, run, timeoutMs, log: logLine });
    }
    if (platform === "win32") {
      return await notifyWindows({ title, body, sound, click }, { ...opts, run, timeoutMs, log: logLine });
    }
    if (platform === "linux") {
      return await notifyLinux({ title, body, sound, click }, { ...opts, run, timeoutMs, log: logLine });
    }
    await logLine(`no desktop banner path for platform "${platform}" — skipped`);
    return { ok: false, platform: "unsupported", error: `unsupported platform ${platform}` };
  } catch (err) {
    // Defence in depth: this module must never throw. Surface the real message
    // (platform-specific integrations are fragile — keep the breadcrumb).
    const msg = err instanceof Error ? err.message : String(err);
    await logLine(`unexpected error on ${platform} — treated as no-op: ${msg}`);
    return { ok: false, platform: "unsupported", error: `unexpected error: ${msg}` };
  }
}

/** Result of {@link requestDesktopPermission}. Always resolved; never throws. */
export interface PermissionResult {
  /** The platform we targeted. */
  platform: DesktopPlatform | "unsupported";
  /** True when we managed to open the OS notification settings pane. */
  openedSettings: boolean;
  /** True when a priming banner was fired (registers the app with the OS). */
  primed: boolean;
  /** Human-readable note for the CLI to print. */
  message: string;
}

/**
 * Make the OS notification-permission UI appear for GoCode, so the user grants
 * permission with a click instead of hunting through Settings.
 *
 * macOS (since 0.6.0 — the SIGNED helper changed this): we now ship a
 * Developer-ID-signed `GoCodeNotifier.app` in the package, so we CAN pop the real
 * native Allow/Deny MODAL via `UNUserNotificationCenter.requestAuthorization`.
 * The flow is:
 *   1. Try the signed helper's `request-permission` (see mac_helper.ts). On a
 *      real grant we're DONE — no Settings hunt, and a confirming banner fires.
 *   2. If the signed helper is UNAVAILABLE (non-macOS publish / missing bundle)
 *      or the user previously DENIED (macOS won't re-prompt), fall back to the
 *      legacy reliable next-best thing: register the branded applet, open
 *      **System Settings → Notifications** (deep-link), and fire a priming
 *      banner so the GoCode toggle is one tap away.
 * On Windows/Linux notifications don't gate behind a per-app grant the same
 * way, so this just fires a priming banner and reports success.
 *
 * Best-effort + total: never throws; always resolves to a {@link PermissionResult}.
 */
export async function requestDesktopPermission(
  opts: NotifyDesktopOptions = {},
): Promise<PermissionResult> {
  const platform = (opts.platform ?? process.platform) as NodeJS.Platform;
  const run = opts.run ?? defaultRunner;
  const timeoutMs = opts.timeoutMs ?? DEFAULT_DESKTOP_TIMEOUT_MS;
  const logLine = async (line: string): Promise<void> => {
    try {
      if (opts.log) await opts.log(line);
      else await appendLog(`PERMISSION: ${line}`, { home: opts.home, timestamp: opts.timestamp });
    } catch {
      // logging must never block
    }
  };

  if (platform !== "darwin") {
    // Prime a banner so the app is registered; no per-app grant gate to open.
    const primed = await notifyDesktop(
      { title: APP_NAME, body: "GoCode notifications are enabled.", sound: false },
      opts,
    );
    const message = primed.ok
      ? "Fired a test banner — desktop notifications are working."
      : `Could not fire a test banner (${primed.error ?? "unknown"}).`;
    // Log the outcome too (parity with the macOS branch) so the `permissions`
    // command leaves a breadcrumb on Linux / unsupported notification setups.
    await logLine(message);
    return {
      platform: primed.platform,
      openedSettings: false,
      primed: primed.ok,
      message,
    };
  }

  // macOS path.
  //
  // PREFERRED (2026-06-20): pop the REAL native Allow/Deny modal via the
  // Developer-ID-SIGNED helper. Unlike the legacy `osacompile` applet (which
  // can't request authorization at all), the signed app calls
  // UNUserNotificationCenter.requestAuthorization, which shows the system modal
  // the first time and persists the user's choice. We try this first; if it
  // genuinely grants (or the user already granted), we're DONE — no Settings
  // hunt needed. If the signed helper is unavailable (non-macOS publish, missing
  // bundle) or the user previously denied, we fall back to the legacy
  // open-Settings + priming-banner nudge below.
  // `skipSignedHelper` (tests / hard opt-out) makes this resolve as unavailable
  // so we go straight to the legacy open-Settings + priming-banner fallback.
  const helper = opts.skipSignedHelper
    ? { ok: false, status: "unknown" as const, unavailable: true }
    : await requestMacPermission(
        {
          home: opts.home,
          run,
          timeoutMs: opts.timeoutMs,
          log: logLine,
          platform: "darwin",
          bundledAppPath: opts.bundledAppPath,
        },
        opts.helperVersionTag,
      );
  if (!helper.unavailable && (helper.status === "authorized" || helper.granted === true)) {
    const msg = "Showed the native macOS permission dialog — GoCode desktop notifications are now allowed.";
    await logLine(msg);
    // Also fire a confirming banner so the user immediately sees a real one.
    await notifyDesktop(
      { title: APP_NAME, body: "Desktop notifications are on. You’ll get a banner when your agent finishes.", sound: true },
      opts,
    ).catch(() => undefined);
    return { platform: "darwin", openedSettings: false, primed: true, message: msg };
  }

  let openedSettings = false;
  try {
    // Open System Settings straight to the Notifications pane (deep-link). The
    // modern URL; falls back silently if the OS doesn't honour it.
    const opened = await run("open", ["x-apple.systempreferences:com.apple.preference.notifications"], {
      timeoutMs,
    });
    openedSettings = opened.code === 0;
    if (!openedSettings) {
      await logLine(`could not open Notifications settings (open exit ${opened.code})`);
    }
  } catch (err) {
    await logLine(`open Settings threw — ignored: ${err instanceof Error ? err.message : String(err)}`);
  }

  // Fire a priming banner — this both verifies the path AND nudges macOS to
  // register the (now bundle-id-stamped) app into the Notifications list.
  const primed = await notifyDesktop(
    {
      title: APP_NAME,
      body: "Tap “Allow” for GoCode in System Settings → Notifications to get desktop alerts.",
      sound: true,
    },
    opts,
  );

  // If the signed helper was present but the user had previously DENIED, say so
  // explicitly — they must re-enable it in Settings (macOS won't re-prompt).
  const deniedNote =
    !helper.unavailable && helper.status === "denied"
      ? "GoCode notifications are currently turned OFF — re-enable them in System Settings → Notifications → GoCode. "
      : "";

  const message = primed.ok
    ? deniedNote +
      (openedSettings
        ? "Opened System Settings → Notifications and fired a test banner. Turn ON “Allow Notifications” for GoCode."
        : "Fired a test banner. Open System Settings → Notifications and turn ON “Allow Notifications” for GoCode.")
    : `${deniedNote}Could not fire the priming banner (${primed.error ?? "unknown"}). Open System Settings → Notifications and enable GoCode manually.`;

  await logLine(message);
  return { platform: "darwin", openedSettings, primed: primed.ok, message };
}

// ── internal per-platform implementations ────────────────────────────────────

interface PlatformCtx extends NotifyDesktopOptions {
  run: SpawnRunner;
  timeoutMs: number;
  log: (line: string) => Promise<void>;
}

interface Banner {
  title: string;
  body: string;
  sound: boolean;
  /** Best-effort click target — open the IDE window for this project. */
  click?: ClickTarget;
}

// ── macOS ────────────────────────────────────────────────────────────────────

/** Path to the branded helper app bundle under `~/.gocode/desktop/GoCode.app`. */
export function macAppPath(opts?: PathOpts): string {
  return path.join(desktopDir(opts), "GoCode.app");
}

/**
 * Path to the click-target state file the applet reads when a banner is clicked
 * (PRD §3.6). Holds a single `"<app>\t<projectPath>"` line written just before
 * the most recent banner is posted; the applet's click handler opens that IDE.
 * Single-file (last-write-wins) is fine: the user clicks the banner they just
 * saw, and a banner only stays clickable while it's the latest.
 */
export function macClickTargetPath(opts?: PathOpts): string {
  return path.join(desktopDir(opts), "click-target.tsv");
}

/**
 * Ensure the branded `GoCode.app` AppleScript bundle exists under
 * `~/.gocode/desktop/`. Compiled ONCE with `osacompile` (ships with macOS), then
 * the bundled GoCode icon is dropped in as `applet.icns` so the banner shows our
 * icon + "GoCode". Idempotent: a second call no-ops when the bundle is present.
 *
 * The bundle's AppleScript reads the banner text from env vars
 * (GOCODE_NOTIFY_TITLE / GOCODE_NOTIFY_MESSAGE / GOCODE_NOTIFY_SOUND) so we never
 * recompile per banner — we just set env + invoke the `applet` binary directly
 * (the only invocation that actually works headless; `open -a` silently no-ops
 * for AppleScript applets).
 *
 * CLICK-THROUGH (PRD §3.6): clicking a banner posted by an AppleScript applet
 * sends a fresh `run` event back to THIS applet (documented macOS behaviour). We
 * distinguish the two run modes by the presence of GOCODE_NOTIFY_TITLE:
 *   • env var SET   → we're posting a banner (the normal invoke).
 *   • env var EMPTY → we were re-run by a notification CLICK → read the last
 *     click-target file and `open -a <ide> <projectPath>` to focus the IDE.
 * This keeps click-through ZERO-dependency (pure osacompile/AppleScript) — no
 * Swift, no signed binary, no extra npm dep.
 *
 * Returns the applet binary path on success, or undefined when branding could
 * not be set up (caller then falls back to a plain unbranded `osascript`).
 */
export async function ensureMacBrandedApp(ctx: PlatformCtx): Promise<string | undefined> {
  const appPath = macAppPath(ctx);
  const appletBin = path.join(appPath, "Contents", "MacOS", "applet");
  const versionMarker = path.join(desktopDir(ctx), `.bundle-v${MAC_BUNDLE_VERSION}`);
  try {
    // Already built AND at the CURRENT bundle version? → reuse. The version
    // marker lets a package update (e.g. adding the click handler) force a
    // one-time recompile of a stale bundle from an older install.
    await fs.access(appletBin);
    await fs.access(versionMarker);
    return appletBin;
  } catch {
    // need to (re)build it — missing applet OR stale/absent version marker
  }
  try {
    await fs.mkdir(desktopDir(ctx), { recursive: true, mode: 0o700 });
    // The applet reads the banner text from the environment so we compile ONCE.
    // The same applet handles a notification CLICK (a second `run` with NO env)
    // by opening the IDE recorded in the click-target file (see header).
    const clickFile = macClickTargetPath(ctx);
    const script = [
      'on run',
      '  set theTitle to (system attribute "GOCODE_NOTIFY_TITLE")',
      '  if theTitle is "" then',
      '    -- No banner env → this run came from a notification CLICK. Open the',
      '    -- IDE recorded by the last post (format: "<app>\\t<projectPath>").',
      '    my handleClick()',
      '    return',
      '  end if',
      '  set theMsg to (system attribute "GOCODE_NOTIFY_MESSAGE")',
      '  set theSound to (system attribute "GOCODE_NOTIFY_SOUND")',
      '  if theSound is "1" then',
      '    display notification theMsg with title theTitle sound name "Glass"',
      '  else',
      '    display notification theMsg with title theTitle',
      '  end if',
      'end run',
      '',
      'on handleClick()',
      '  try',
      `    set p to "${escapeAppleScript(clickFile)}"`,
      '    set f to POSIX file p',
      '    set raw to (read f as «class utf8»)',
      '    if raw is "" then return',
      '    set AppleScript\'s text item delimiters to tab',
      '    set parts to text items of raw',
      '    set AppleScript\'s text item delimiters to ""',
      '    if (count of parts) < 2 then return',
      '    set ideApp to item 1 of parts',
      '    set projPath to item 2 of parts',
      '    -- strip any trailing newline from projPath',
      '    if projPath ends with linefeed then set projPath to text 1 thru -2 of projPath',
      '    if projPath ends with return then set projPath to text 1 thru -2 of projPath',
      '    do shell script "open -a " & quoted form of ideApp & " " & quoted form of projPath',
      '  end try',
      'end handleClick',
    ].join("\n");
    const scptPath = path.join(desktopDir(ctx), "gocode-notify.applescript");
    await fs.writeFile(scptPath, script, "utf8");
    // Remove any stale/partial bundle so osacompile writes a clean one.
    await fs.rm(appPath, { recursive: true, force: true }).catch(() => {});
    const compiled = await ctx.run("osacompile", ["-o", appPath, scptPath], {
      timeoutMs: ctx.timeoutMs,
    });
    if (compiled.code !== 0) {
      await ctx.log(`osacompile failed (code ${compiled.code}): ${compiled.stderr.trim()} — falling back to unbranded`);
      return undefined;
    }
    // Drop the GoCode icon into the bundle so the banner is branded with it.
    // The applet's icon file is Contents/Resources/applet.icns. We convert the
    // bundled PNG → icns via `sips` (ships with macOS); if that fails the banner
    // is still branded by NAME ("GoCode") which is the important part.
    await brandMacIcon(appPath, ctx).catch(() => {});
    // CRITICAL (2026-06-20): give the bundle a stable CFBundleIdentifier and
    // register it with LaunchServices. macOS 15/26 silently DROP notifications
    // from a bundle with no identifier — osacompile's default applet ships none,
    // which is why banners reported success but never appeared. This makes the
    // app authorizable + visible in System Settings → Notifications so the OS
    // can persist the user's "Allow" grant. Best-effort: a failure here just
    // means the banner may still be suppressed (degrade, never block).
    await ensureMacBundleIdentity(appPath, ctx).catch(() => {});
    // Stamp the version marker so we don't recompile until the bundle changes.
    // Clear any older `.bundle-v*` markers first so the dir doesn't accumulate.
    try {
      const dir = desktopDir(ctx);
      for (const entry of await fs.readdir(dir)) {
        if (entry.startsWith(".bundle-v")) {
          await fs.rm(path.join(dir, entry), { force: true }).catch(() => {});
        }
      }
      await fs.writeFile(versionMarker, "", { encoding: "utf8", mode: 0o600 });
    } catch {
      // marker is an optimization — a failed write just means we recompile next
      // time (correct, just slightly wasteful). Never fail the banner over it.
    }
    return appletBin;
  } catch (err) {
    await ctx.log(`branded app setup error: ${err instanceof Error ? err.message : String(err)} — falling back to unbranded`);
    return undefined;
  }
}

/** Best-effort: convert the bundled PNG to icns and replace the applet icon. */
async function brandMacIcon(appPath: string, ctx: PlatformCtx): Promise<void> {
  const png = bundledIconPath("png");
  if (!png) return;
  try {
    await fs.access(png);
  } catch {
    return; // asset missing — keep the default applet icon (still name-branded)
  }
  const icnsTarget = path.join(appPath, "Contents", "Resources", "applet.icns");
  const res = await ctx.run("sips", ["-s", "format", "icns", png, "--out", icnsTarget], {
    timeoutMs: ctx.timeoutMs,
  });
  if (res.code !== 0) {
    await ctx.log(`icon conversion skipped (sips code ${res.code}) — banner is name-branded only`);
  }
}

/**
 * Stamp a stable `CFBundleIdentifier` into the compiled applet's Info.plist and
 * register the bundle with LaunchServices.
 *
 * WHY (2026-06-20): `osacompile` produces an applet whose Info.plist has NO
 * `CFBundleIdentifier`. On macOS 15/26 the notification system keys
 * authorization off the bundle id, so an id-less app is treated as
 * un-authorizable and its `display notification` banners are silently dropped
 * (the `osascript`/applet call still exits 0 — it "posted" — so nothing looked
 * wrong from our side). Stamping a stable id makes the app:
 *   1. appear in System Settings → Notifications (so the user can Allow it), and
 *   2. retain that grant across rebuilds (the id is stable, see {@link MAC_BUNDLE_ID}).
 * We then `lsregister -f` the bundle so the OS picks it up immediately rather
 * than waiting for a Spotlight/LaunchServices sweep.
 *
 * Best-effort + total: never throws (caller wraps in `.catch`), and any failure
 * just leaves the banner possibly-suppressed rather than blocking the hook.
 */
export async function ensureMacBundleIdentity(appPath: string, ctx: PlatformCtx): Promise<void> {
  const plist = path.join(appPath, "Contents", "Info.plist");
  // PlistBuddy ships with every macOS. `Set` updates an existing key; if the
  // key is absent (osacompile's applet has none) `Set` fails, so try `Add`.
  const setRes = await ctx.run(
    "/usr/libexec/PlistBuddy",
    ["-c", `Set :CFBundleIdentifier ${MAC_BUNDLE_ID}`, plist],
    { timeoutMs: ctx.timeoutMs },
  );
  if (setRes.code !== 0) {
    const addRes = await ctx.run(
      "/usr/libexec/PlistBuddy",
      ["-c", `Add :CFBundleIdentifier string ${MAC_BUNDLE_ID}`, plist],
      { timeoutMs: ctx.timeoutMs },
    );
    if (addRes.code !== 0) {
      await ctx.log(
        `could not stamp CFBundleIdentifier (PlistBuddy ${addRes.code}): ${addRes.stderr.trim()} — notifications may be suppressed by macOS`,
      );
      // No id → registering is pointless; bail (the banner may still be dropped,
      // but we've logged the actionable reason).
      return;
    }
  }
  // Register the bundle with LaunchServices so the OS recognises it as an app
  // that can post notifications, NOW (not after a background sweep). `-f` forces
  // a (re)register of this exact path.
  const lsregister =
    "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister";
  const reg = await ctx.run(lsregister, ["-f", appPath], { timeoutMs: ctx.timeoutMs });
  if (reg.code !== 0) {
    await ctx.log(`lsregister returned ${reg.code} — bundle may not appear in Notification settings immediately`);
  } else {
    await ctx.log(`stamped CFBundleIdentifier ${MAC_BUNDLE_ID} + registered bundle with LaunchServices`);
  }
}

/**
 * Write (or clear) the click-target file the applet reads on a banner click
 * (PRD §3.6). When `click` is set we write a single tab-separated line
 * `"<app>\t<projectPath>"`; when it's undefined we truncate the file to empty so
 * a click on this banner no-ops rather than re-opening a STALE target from a
 * previous banner. Best-effort — the caller swallows any error.
 */
export async function writeMacClickTarget(
  click: ClickTarget | undefined,
  opts?: PathOpts,
): Promise<void> {
  const file = macClickTargetPath(opts);
  await fs.mkdir(path.dirname(file), { recursive: true, mode: 0o700 });
  // Strip tabs/newlines from fields so the single-line TSV format can't be
  // broken by a weird app name or path (paths with tabs are not a thing we hit,
  // but defend anyway). Empty content when no target → click no-ops.
  const content = click
    ? `${oneLine(click.app)}\t${oneLine(click.projectPath)}\n`
    : "";
  await fs.writeFile(file, content, { encoding: "utf8", mode: 0o600 });
}

/** Collapse tabs/newlines to spaces so a value is safe in the single-line TSV. */
function oneLine(s: string): string {
  return s.replace(/[\t\r\n]+/g, " ").trim();
}

async function notifyMac(banner: Banner, ctx: PlatformCtx): Promise<DesktopResult> {
  // PREFERRED path (2026-06-20): the Developer-ID-SIGNED helper app. It posts a
  // first-class UserNotifications banner from a properly-authorized app and
  // carries a real click action. Only used when the user has actually granted
  // notification permission to the signed helper (status "authorized") — if they
  // haven't (notDetermined/denied), a signed-helper post would silently no-op,
  // so we fall through to the legacy applet which still shows *something*. We do
  // NOT request authorization here (that's the `permissions`/`setup` flow's job,
  // where there's a human to click Allow); a fire-and-forget banner must never
  // pop a modal. Best-effort: any failure falls through to the applet.
  if (!ctx.skipBranding && !ctx.skipSignedHelper) {
    try {
      // Read the CACHED auth status (a cheap file read) — never a live
      // `open`+poll round-trip on the hot fire-and-forget path. The cache is
      // populated by the `permissions`/`setup` flow when the user grants. No
      // cache (or not "authorized") → fall through to the applet.
      const cached = await cachedAuthStatus(ctx);
      if (cached === "authorized") {
        // KNOWN LIMITATION (signed-banner click-through): the signed helper exits
        // ~0.4s after posting, so its in-process click delegate is gone by the
        // time a user actually clicks the banner; a click then relaunches the app
        // with no args (→ a no-op `status` run) and does NOT route to the IDE. We
        // still pass the click target on the notification's userInfo (harmless),
        // but reliable click-to-open remains the legacy applet's job. The signed
        // path's win is the real Allow dialog + correct "GoCode" attribution; if
        // a guaranteed click action matters more than attribution for a given
        // banner, the applet fallback (below) handles the click via click-target.tsv.
        if (banner.click) {
          await writeMacClickTarget(banner.click, ctx).catch(() => {});
        }
        const posted = await notifyViaMacHelper(
          {
            title: banner.title,
            body: banner.body,
            sound: banner.sound,
            clickApp: banner.click?.app,
            clickPath: banner.click?.projectPath,
          },
          { home: ctx.home, run: ctx.run, timeoutMs: ctx.timeoutMs, log: ctx.log, platform: "darwin" },
          ctx.helperVersionTag,
        );
        if (posted.ok) {
          await ctx.log(`signed-helper banner shown (${banner.title})`);
          return { ok: true, platform: "darwin" };
        }
        await ctx.log(`signed-helper banner failed (${posted.detail ?? posted.status}) — falling back to applet`);
      }
    } catch (err) {
      await ctx.log(`signed-helper path errored (${err instanceof Error ? err.message : String(err)}) — falling back to applet`);
    }
  }
  // Branded path: invoke the compiled GoCode.app applet so the banner is
  // attributed to "GoCode" (+ our icon) instead of "Script Editor".
  if (!ctx.skipBranding) {
    const applet = await ensureMacBrandedApp(ctx);
    if (applet) {
      // Record the click target BEFORE posting, so a click on the banner we're
      // about to show opens the right IDE/project (last-write-wins — the user
      // clicks the banner they just saw). We ONLY write when THIS banner has a
      // click target: a later display-only banner (no IDE source, e.g. a webhook
      // ping) must NOT clear an earlier clickable banner's target, or clicking
      // that still-visible earlier banner would no-op. Best-effort: a failed
      // write just means the click no-ops (the banner still shows). (macOS only
      // surfaces one process-wide applet, so this is a single shared file; the
      // window between two clickable banners that target DIFFERENT projects is
      // the known limit of the zero-dep applet approach — see header.)
      if (banner.click) {
        await writeMacClickTarget(banner.click, ctx).catch(() => {});
      }
      // The compiled applet reads the banner text from the environment (via
      // AppleScript `system attribute`), so we pass it as env vars rather than
      // recompiling per banner.
      const res = await ctx.run(applet, [], {
        timeoutMs: ctx.timeoutMs,
        env: {
          ...(ctx.env ?? {}),
          GOCODE_NOTIFY_TITLE: banner.title,
          GOCODE_NOTIFY_MESSAGE: banner.body,
          GOCODE_NOTIFY_SOUND: banner.sound ? "1" : "0",
        },
      });
      if (res.code === 0) {
        await ctx.log(`branded banner shown (${banner.title})`);
        return { ok: true, platform: "darwin" };
      }
      await ctx.log(`branded applet failed (code ${res.code}): ${res.stderr.trim()} — falling back to osascript`);
    }
  }
  // Fallback: plain unbranded osascript (shows "Script Editor" but still works).
  const t = escapeAppleScript(banner.title);
  const b = escapeAppleScript(banner.body);
  const soundClause = banner.sound ? ' sound name "Glass"' : "";
  const script = `display notification "${b}" with title "${t}"${soundClause}`;
  const res = await ctx.run("osascript", ["-e", script], { timeoutMs: ctx.timeoutMs });
  if (res.code === 0) {
    await ctx.log(`unbranded banner shown (${banner.title})`);
    return { ok: true, platform: "darwin" };
  }
  await ctx.log(`osascript failed (code ${res.code}): ${res.stderr.trim()}`);
  return { ok: false, platform: "darwin", error: res.stderr.trim() || `osascript exit ${res.code}` };
}

// ── Windows ──────────────────────────────────────────────────────────────────

/**
 * Build the inline PowerShell that (1) ensures a Start-Menu shortcut carrying
 * our AUMID exists so Windows brands the toast "GoCode", then (2) raises a WinRT
 * ToastGeneric toast bound to that AUMID. Pure PowerShell + WinRT — no modules.
 */
export function buildWindowsToastScript(banner: Banner, opts: { aumid?: string; iconPath?: string } = {}): string {
  const aumid = opts.aumid ?? WINDOWS_AUMID;
  const title = escapeXml(banner.title);
  const body = escapeXml(banner.body);
  const iconLine = opts.iconPath
    ? `<image placement="appLogoOverride" hint-crop="circle" src="${escapeXml(opts.iconPath)}"/>`
    : "";
  const audioLine = banner.sound ? "" : '<audio silent="true"/>';
  // The shortcut-ensure block creates a .lnk in the user's Start Menu with the
  // System.AppUserModel.ID property = our AUMID (required for an unpackaged app
  // to brand a toast). Idempotent: skipped when the shortcut already exists.
  return [
    "$ErrorActionPreference = 'Stop'",
    `$AppId = '${escapePowerShellSingleQuoted(aumid)}'`,
    "$AppName = 'GoCode'",
    "$startMenu = [Environment]::GetFolderPath('Programs')",
    "$lnk = Join-Path $startMenu 'GoCode.lnk'",
    // Ensure a Start-Menu shortcut whose AppUserModelID = our AUMID exists. An
    // unpackaged app MUST have such a shortcut for Windows to brand its toast
    // (name + icon) off the AUMID. Done once; skipped when already present.
    "if (-not (Test-Path $lnk)) {",
    "  try {",
    "    $ws = New-Object -ComObject WScript.Shell",
    "    $s = $ws.CreateShortcut($lnk)",
    "    $s.TargetPath = (Join-Path $env:SystemRoot 'System32\\\\cmd.exe')",
    "    $s.Arguments = '/c rem GoCode Notify'",
    "    $s.IconLocation = (Join-Path $env:SystemRoot 'System32\\\\cmd.exe') + ',0'",
    "    $s.Save()",
    // Stamp System.AppUserModel.ID onto the shortcut via the Windows property
    // store (the ONLY thing that actually links the .lnk to our AUMID).
    "    $code = @'",
    "using System;",
    "using System.Runtime.InteropServices;",
    "public static class GoCodeLnk {",
    "  [ComImport, Guid(\"00021401-0000-0000-C000-000000000046\")] public class CShellLink {}",
    "  [ComImport, Guid(\"000214F9-0000-0000-C000-000000000046\"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]",
    "  public interface IShellLinkW {",
    "    void GetPath([Out] System.Text.StringBuilder f, int c, IntPtr d, int g); void GetIDList(out IntPtr p); void SetIDList(IntPtr p);",
    "    void GetDescription(System.Text.StringBuilder n, int c); void SetDescription(string n); void GetWorkingDirectory(System.Text.StringBuilder d, int c);",
    "    void SetWorkingDirectory(string d); void GetArguments(System.Text.StringBuilder a, int c); void SetArguments(string a);",
    "    void GetHotkey(out short h); void SetHotkey(short h); void GetShowCmd(out int s); void SetShowCmd(int s);",
    "    void GetIconLocation(System.Text.StringBuilder p, int c, out int i); void SetIconLocation(string p, int i);",
    "    void SetRelativePath(string p, int r); void Resolve(IntPtr h, int f); void SetPath(string p);",
    "  }",
    "  [ComImport, Guid(\"45e2b4ae-b1c3-11d0-b92f-00a0c90312e1\"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]",
    "  public interface IShellLinkDataList { void AddDataBlock(IntPtr d); void CopyDataBlock(uint s, out IntPtr d); void RemoveDataBlock(uint s); void GetFlags(out uint f); void SetFlags(uint f); }",
    "  [StructLayout(LayoutKind.Sequential)] public struct PROPERTYKEY { public Guid fmtid; public uint pid; }",
    "  [ComImport, Guid(\"886d8eeb-8cf2-4446-8d02-cdba1dbdcf99\"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]",
    "  public interface IPropertyStore { void GetCount(out uint c); void GetAt(uint i, out PROPERTYKEY k); void GetValue(ref PROPERTYKEY k, out PROPVARIANT v); void SetValue(ref PROPERTYKEY k, ref PROPVARIANT v); void Commit(); }",
    "  [StructLayout(LayoutKind.Explicit)] public struct PROPVARIANT { [FieldOffset(0)] public ushort vt; [FieldOffset(8)] public IntPtr p; }",
    "  [DllImport(\"ole32.dll\")] public static extern int PropVariantClear(ref PROPVARIANT pv);",
    "  [DllImport(\"shell32.dll\", CharSet=CharSet.Unicode)] public static extern IntPtr SHStrDupW(string s, out IntPtr o);",
    "  public static void SetAumid(string lnk, string aumid) {",
    "    var link = (IShellLinkW)new CShellLink(); var pf = (System.Runtime.InteropServices.ComTypes.IPersistFile)link; pf.Load(lnk, 0);",
    "    var ps = (IPropertyStore)link; var key = new PROPERTYKEY { fmtid = new Guid(\"9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3\"), pid = 5 };",
    "    var pv = new PROPVARIANT { vt = 31 }; IntPtr str; SHStrDupW(aumid, out str); pv.p = str;",
    "    ps.SetValue(ref key, ref pv); ps.Commit(); pf.Save(lnk, true); PropVariantClear(ref pv);",
    "  }",
    "}",
    "'@",
    "    Add-Type -TypeDefinition $code -Language CSharp | Out-Null",
    "    [GoCodeLnk]::SetAumid($lnk, $AppId)",
    "  } catch {}",
    "}",
    "[Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType=WindowsRuntime] | Out-Null",
    "[Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType=WindowsRuntime] | Out-Null",
    "$template = @\"",
    "<toast>",
    "  <visual>",
    '    <binding template="ToastGeneric">',
    `      <text>${title}</text>`,
    `      <text>${body}</text>`,
    `      ${iconLine}`,
    "    </binding>",
    "  </visual>",
    `  ${audioLine}`,
    "</toast>",
    "\"@",
    "$xml = New-Object Windows.Data.Xml.Dom.XmlDocument",
    "$xml.LoadXml($template)",
    "$toast = [Windows.UI.Notifications.ToastNotification]::new($xml)",
    "$notifier = [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($AppId)",
    "$notifier.Show($toast)",
  ].join("\n");
}

async function notifyWindows(banner: Banner, ctx: PlatformCtx): Promise<DesktopResult> {
  const iconPath = bundledIconPath("png");
  const script = buildWindowsToastScript(banner, {
    aumid: WINDOWS_AUMID,
    iconPath: ctx.skipBranding ? undefined : iconPath,
  });
  // Run via powershell with stdin so we never hit cmd-line length / quoting limits.
  const res = await ctx.run(
    "powershell",
    ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", "-"],
    { input: script, timeoutMs: ctx.timeoutMs },
  );
  if (res.code === 0) {
    await ctx.log(`toast shown (${banner.title})`);
    return { ok: true, platform: "win32" };
  }
  await ctx.log(`powershell toast failed (code ${res.code}): ${res.stderr.trim()}`);
  return { ok: false, platform: "win32", error: res.stderr.trim() || `powershell exit ${res.code}` };
}

// ── Linux ────────────────────────────────────────────────────────────────────

async function notifyLinux(banner: Banner, ctx: PlatformCtx): Promise<DesktopResult> {
  const icon = bundledIconPath("png");
  const args = ["-a", APP_NAME];
  if (icon && !ctx.skipBranding) args.push("-i", icon);
  // Best-effort sound control: there is no portable notify-send sound flag, but
  // the freedesktop `suppress-sound` hint is honoured by GNOME/KDE daemons, so
  // map `sound:false` → suppress. (Daemons that ignore the hint just play their
  // default — no portable way to force-silence those, hence "best effort".)
  if (!banner.sound) args.push("-h", "int:suppress-sound:1");
  // notify-send positional args: <summary> [body]
  args.push(banner.title);
  if (banner.body) args.push(banner.body);
  const res = await ctx.run("notify-send", args, { timeoutMs: ctx.timeoutMs });
  if (res.code === 0) {
    await ctx.log(`notify-send banner shown (${banner.title})`);
    return { ok: true, platform: "linux" };
  }
  await ctx.log(`notify-send failed (code ${res.code}): ${res.stderr.trim()}`);
  return { ok: false, platform: "linux", error: res.stderr.trim() || `notify-send exit ${res.code}` };
}
