// `mac_helper` — the bridge to the Developer-ID-SIGNED macOS notifier app bundle
// (`GoCodeNotifier.app`) shipped pre-signed inside the npm tarball under
// `assets/`. This is the ONE thing the zero-dependency `osacompile` applet could
// never do: pop the real native "“GoCode” Would Like to Send You Notifications ·
// Allow / Don't Allow" authorization modal, and post first-class
// UserNotifications banners from a properly-authorized signed app.
//
// WHY A SEPARATE MODULE (and why it's all best-effort):
//   `desktop_notify.ts` owns the legacy unsigned-applet path (always available,
//   posts banners, but CANNOT request authorization). This module owns the
//   SIGNED path. The two TWO HARD macOS rules below were both confirmed
//   empirically (2026-06-20) and are the reason this isn't a one-liner:
//
//     1. LAUNCH VIA LaunchServices, NEVER exec the inner binary.
//        Running `…/GoCodeNotifier.app/Contents/MacOS/GoCodeNotifier` directly
//        bypasses LaunchServices and macOS AUTO-DENIES the authorization request
//        (and that denial STICKS). We must launch with `open <app> --args …`.
//        Because `open` discards the child's stdout, the helper writes its JSON
//        result to a file we pass via `GOCODE_RESULT_FILE` and we read THAT.
//
//     2. RUN FROM A STABLE LOCATION, NEVER /tmp (or a volatile npm cache).
//        Launching the bundle from `/tmp` yields "Notifications are not allowed
//        for this application". So on first use we COPY the signed bundle out of
//        the package's `assets/` into `~/.gocode/desktop/GoCodeNotifier.app`
//        (stable, user-owned) and run it from there. Copying preserves the
//        embedded code signature (it's just files), so it stays Developer-ID
//        valid. We then `lsregister -f` it so the OS recognises it immediately.
//
// CONTRACT: every export is best-effort + total — never throws, always resolves
// to a structured result. A missing bundle / unsupported platform / wedged child
// resolves to `{ ok:false, … }` so the caller cleanly falls back to the unsigned
// applet. This module owns NO gating policy — callers decide whether to use it.
import { promises as fs } from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { type PathOpts } from "./creds.js";
import { desktopDir, type SpawnRunner, defaultRunner } from "./desktop_notify.js";
import { VERSION } from "./version.js";

/**
 * Stable CFBundleIdentifier of the SIGNED helper. DISTINCT from the legacy
 * applet's `com.gocode.notify.desktop` on purpose: the signed app owns its own
 * notification-authorization identity in System Settings → Notifications, so a
 * poisoned/denied decision on the old shared id can never block the signed
 * grant. MUST match the CFBundleIdentifier in
 * `native/macos/GoCodeNotifier/Info.plist` + `build_and_sign.sh`.
 */
export const HELPER_BUNDLE_ID = "com.gocode.notify.helper";

/** The signed app bundle's name (same in `assets/` and at the runtime location). */
export const HELPER_APP_NAME = "GoCodeNotifier.app";

/** The executable inside the bundle (Contents/MacOS/<this>). */
export const HELPER_EXECUTABLE = "GoCodeNotifier";

/** Hard cap for a helper invocation. The Swift side also self-times-out. */
export const DEFAULT_HELPER_TIMEOUT_MS = 30000;

/** A `UNAuthorizationStatus` string, mirrored from the Swift `statusString`. */
export type AuthStatus =
  | "notDetermined"
  | "denied"
  | "authorized"
  | "provisional"
  | "ephemeral"
  | "unknown"
  | "timeout"
  | "add_failed"
  | "posted"
  | "unknown_command";

/** Parsed result line the signed helper emits (and writes to GOCODE_RESULT_FILE). */
export interface HelperResult {
  /** True when the helper did its job (authorization resolved / banner posted). */
  ok: boolean;
  /** The authorization status (or an operation status like "posted"/"timeout"). */
  status: AuthStatus;
  /** True only for `request-permission` when the user granted (or already had). */
  granted?: boolean;
  /** The posted notification id (for `notify`). */
  id?: string;
  /** Human-readable detail on failure. */
  detail?: string;
  /** True when we couldn't even run the helper (missing bundle / not macOS). */
  unavailable?: boolean;
}

/** Options shared by every helper entry point. Side-effecting deps are injectable. */
export interface MacHelperOptions extends PathOpts {
  /** Override the detected platform (tests). Defaults to `process.platform`. */
  platform?: NodeJS.Platform;
  /** Injectable OS-command runner. Defaults to {@link defaultRunner}. */
  run?: SpawnRunner;
  /** Command timeout (ms). Defaults to {@link DEFAULT_HELPER_TIMEOUT_MS}. */
  timeoutMs?: number;
  /** Best-effort logger (defaults to the shared notify.log via the caller). */
  log?: (line: string) => void | Promise<void>;
  /**
   * Override the path to the SIGNED bundle shipped in the package (tests).
   * Defaults to {@link bundledHelperAppPath} (`assets/GoCodeNotifier.app`).
   */
  bundledAppPath?: string;
}

// ── path resolution ──────────────────────────────────────────────────────────

/**
 * Resolve the SIGNED `GoCodeNotifier.app` shipped in the package's `assets/` dir.
 * The compiled module lives at `dist/src/mac_helper.js`, so `assets/` is two
 * levels up. Returns the bundle path (which may not exist on a non-macOS publish
 * or a partial install — callers check existence). Mirrors `bundledIconPath`.
 */
export function bundledHelperAppPath(): string {
  const here = path.dirname(fileURLToPath(import.meta.url)); // dist/src
  return path.resolve(here, "..", "..", "assets", HELPER_APP_NAME);
}

/**
 * The STABLE runtime location we copy the signed bundle to before running it
 * (`~/.gocode/desktop/GoCodeNotifier.app`). Running from here — never `/tmp` and
 * never the volatile npm cache — is REQUIRED for macOS to allow the app to
 * request notification authorization (see module header rule 2).
 */
export function installedHelperAppPath(opts?: PathOpts): string {
  return path.join(desktopDir(opts), HELPER_APP_NAME);
}

/** The signed helper's executable at the stable runtime location. */
export function installedHelperBinPath(opts?: PathOpts): string {
  return path.join(installedHelperAppPath(opts), "Contents", "MacOS", HELPER_EXECUTABLE);
}

/** Marker recording which package version's bundle we last installed (for upgrades). */
function installedMarkerPath(opts?: PathOpts): string {
  return path.join(desktopDir(opts), ".helper-installed");
}

/**
 * Cache file for the last-known authorization status. The fire-and-forget banner
 * path reads THIS (a cheap file read) instead of doing a full `open`+poll
 * round-trip on every notification — a live status query costs ~1s+ which is far
 * too slow for a hook. The cache is written whenever we DO run the helper
 * (`request-permission` / `status`), so it tracks the user's real decision; if
 * the user later flips the toggle in System Settings the cache self-heals the
 * next time the permission/status path runs (and a stale "authorized" only means
 * one wasted signed-post that silently falls through to the applet anyway).
 */
export function authStatusCachePath(opts?: PathOpts): string {
  return path.join(desktopDir(opts), ".auth-status");
}

/** Persist the last-known auth status (best-effort; failure is non-fatal). */
async function writeAuthStatusCache(status: string, opts?: PathOpts): Promise<void> {
  try {
    await fs.mkdir(desktopDir(opts), { recursive: true, mode: 0o700 });
    await fs.writeFile(authStatusCachePath(opts), status, { encoding: "utf8", mode: 0o600 });
  } catch {
    // cache is an optimization — never fail the flow over it
  }
}

/**
 * Read the cached authorization status WITHOUT running the helper (fast). Returns
 * undefined when there is no cache yet (then the banner path uses the applet
 * until the user runs the permission flow once). This is what `notifyMac` calls
 * on the hot path.
 */
export async function cachedAuthStatus(opts?: PathOpts): Promise<AuthStatus | undefined> {
  try {
    const raw = (await fs.readFile(authStatusCachePath(opts), "utf8")).trim();
    return raw ? (raw as AuthStatus) : undefined;
  } catch {
    return undefined;
  }
}

// ── ensure the signed bundle is installed at the stable location ──────────────

/**
 * Copy the package's signed `GoCodeNotifier.app` to the stable runtime location
 * (`~/.gocode/desktop/`) if it isn't there (or is stale for this package
 * version), then register it with LaunchServices so the OS recognises it
 * immediately. Idempotent. Returns the installed bundle path on success, or
 * undefined when the signed bundle isn't available to copy (then the caller
 * falls back to the unsigned applet).
 *
 * Copying preserves the embedded Developer-ID code signature (it's just a tree
 * of files) — `cp -R` keeps the `_CodeSignature` dir + signed Mach-O intact.
 */
export async function ensureHelperInstalled(
  opts: MacHelperOptions = {},
  versionTag = VERSION,
): Promise<string | undefined> {
  const run = opts.run ?? defaultRunner;
  const timeoutMs = opts.timeoutMs ?? DEFAULT_HELPER_TIMEOUT_MS;
  const src = opts.bundledAppPath ?? bundledHelperAppPath();
  const dest = installedHelperAppPath(opts);
  const destBin = installedHelperBinPath(opts);
  const marker = installedMarkerPath(opts);

  // The signed bundle must exist in the package to install it.
  try {
    await fs.access(src);
  } catch {
    await opts.log?.(`signed helper not bundled at ${src} — using unsigned applet`);
    return undefined;
  }

  // Already installed AND current for this package version? → reuse.
  try {
    await fs.access(destBin);
    const tag = await fs.readFile(marker, "utf8").catch(() => "");
    if (tag.trim() === versionTag) return dest;
  } catch {
    // need to (re)install — missing bin or stale/absent marker
  }

  try {
    await fs.mkdir(desktopDir(opts), { recursive: true, mode: 0o700 });
    // Remove any stale copy so a partial/older bundle can't linger.
    await fs.rm(dest, { recursive: true, force: true }).catch(() => {});
    // `cp -R` preserves the code signature; Node's fs.cp also works but we use
    // the injectable runner so tests can stub it without touching the disk.
    const cp = await run("cp", ["-R", src, dest], { timeoutMs });
    if (cp.code !== 0) {
      await opts.log?.(`could not copy signed helper (cp ${cp.code}): ${cp.stderr.trim()} — using unsigned applet`);
      return undefined;
    }
    // Register with LaunchServices so the OS picks it up NOW (not after a sweep).
    const lsregister =
      "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister";
    await run(lsregister, ["-f", dest], { timeoutMs }).catch(() => ({ code: 1, stdout: "", stderr: "" }));
    await fs.writeFile(marker, versionTag, { encoding: "utf8", mode: 0o600 }).catch(() => {});
    return dest;
  } catch (err) {
    await opts.log?.(`signed helper install error: ${err instanceof Error ? err.message : String(err)} — using unsigned applet`);
    return undefined;
  }
}

// ── run the installed signed helper via LaunchServices ────────────────────────

/** True on macOS — the only platform the signed helper targets. */
function isMac(opts: MacHelperOptions): boolean {
  return (opts.platform ?? process.platform) === "darwin";
}

/** A result meaning "we couldn't run the signed path; fall back to the applet". */
function unavailable(detail: string): HelperResult {
  return { ok: false, status: "unknown", detail, unavailable: true };
}

/**
 * Launch the installed signed helper via `open <app> --args …` (LaunchServices —
 * the ONLY way macOS will let it request authorization), capturing its JSON
 * result through a temp `GOCODE_RESULT_FILE` (because `open` discards the child's
 * stdout). Polls the result file until the helper writes it or we hit the
 * timeout. Best-effort + total: any failure resolves to a structured
 * {@link HelperResult}, never throws.
 *
 * @param command  the helper subcommand: "request-permission" | "notify" | "status"
 * @param extraArgs additional `--flag value` pairs for the helper
 */
export async function runHelper(
  command: string,
  extraArgs: string[],
  opts: MacHelperOptions = {},
  versionTag = VERSION,
): Promise<HelperResult> {
  if (!isMac(opts)) return unavailable("signed helper is macOS-only");
  const run = opts.run ?? defaultRunner;
  const timeoutMs = opts.timeoutMs ?? DEFAULT_HELPER_TIMEOUT_MS;

  const appPath = await ensureHelperInstalled(opts, versionTag);
  if (!appPath) return unavailable("signed helper not installed");

  // A unique result file per call so concurrent invocations don't clobber.
  const resultFile = path.join(
    os.tmpdir(),
    `gocode-helper-${process.pid}-${Date.now()}-${Math.random().toString(36).slice(2)}.json`,
  );
  // `open -n` launches a FRESH instance via launchd. CRITICAL: a LaunchServices
  // launch does NOT inherit arbitrary env vars from THIS process — env passed to
  // the `open` subprocess is the `open` tool's own env, not the launched app's.
  // The supported way to inject a per-launch env var into the launched app is
  // `open --env NAME=VALUE` (see open(1)); we use that so the Swift helper
  // reliably sees GOCODE_RESULT_FILE and writes its JSON result there. We poll
  // that file rather than `-W` (which can hang for the click window). We ALSO
  // keep the var in the subprocess env as a belt-and-braces fallback for any OS
  // where the flag is unsupported, but `--env` is the load-bearing path.
  const args = [
    "-n",
    "--env",
    `GOCODE_RESULT_FILE=${resultFile}`,
    appPath,
    "--args",
    command,
    ...extraArgs,
  ];
  const launch = await run("open", args, {
    timeoutMs,
    env: { GOCODE_RESULT_FILE: resultFile },
  });
  if (launch.code !== 0) {
    await opts.log?.(`open failed to launch signed helper (code ${launch.code}): ${launch.stderr.trim()}`);
    return unavailable(`open exit ${launch.code}`);
  }

  // Poll for the helper's JSON result. It writes the file as its LAST act, so a
  // present-and-parseable file means the operation finished. Cap polling at the
  // timeout; the Swift side has its own hard self-timeout so this can't run away.
  const deadline = Date.now() + timeoutMs;
  // Track the last "the file exists but I couldn't parse it" reason so a
  // persistent malformed/truncated result is surfaced on timeout instead of a
  // bare "timed out" (which would hide the real cause). A plain ENOENT — the
  // helper simply hasn't written yet — is NOT logged (that's the normal poll).
  let lastParseError: string | undefined;
  // A non-ENOENT read failure (EACCES/ENOTDIR/etc.) — distinct from the normal
  // "not written yet" ENOENT — so a persistent read problem is diagnosable.
  let lastReadError: string | undefined;
  while (Date.now() < deadline) {
    let raw: string | undefined;
    try {
      raw = await fs.readFile(resultFile, "utf8");
    } catch (err) {
      // ENOENT is the NORMAL case — the helper hasn't written the file yet, so
      // retry quietly. Any OTHER errno (EACCES, ENOTDIR, an unexpected tmpdir
      // problem) is NOT normal: record it so a persistent read failure surfaces
      // in the timeout detail instead of masquerading as a generic timeout.
      const code = (err as NodeJS.ErrnoException)?.code;
      if (code !== "ENOENT") {
        lastReadError = err instanceof Error ? err.message : String(err);
      }
      await delay(150);
      continue;
    }
    try {
      const parsed = JSON.parse(raw.trim()) as HelperResult;
      await fs.rm(resultFile, { force: true }).catch(() => {});
      // Refresh the auth-status cache when this run reported an authorization
      // status (request-permission / status). `notify` reports "posted", which
      // we deliberately do NOT cache as an auth status.
      if (
        command !== "notify" &&
        ["authorized", "denied", "notDetermined", "provisional", "ephemeral"].includes(parsed.status)
      ) {
        await writeAuthStatusCache(parsed.status, opts);
      }
      return parsed;
    } catch (err) {
      // The file EXISTS but didn't parse — likely a mid-write truncation, so
      // retry; but remember the reason so a persistent bad result is reported.
      lastParseError = err instanceof Error ? err.message : String(err);
      await delay(150);
    }
  }
  await fs.rm(resultFile, { force: true }).catch(() => {});
  // Surface the most specific known cause in priority order: a malformed result
  // (file existed but never parsed) > a non-ENOENT read failure > bare timeout.
  const cause = lastParseError
    ? `result never parsed (last error: ${lastParseError})`
    : lastReadError
      ? `result file unreadable (last error: ${lastReadError})`
      : undefined;
  const detail = cause ? `helper ${command} ${cause}` : `helper ${command} timed out`;
  await opts.log?.(`signed helper ${command} timed out after ${timeoutMs}ms${cause ? ` — ${cause}` : ""}`);
  return { ok: false, status: "timeout", detail, unavailable: false };
}

/** Promise-based sleep (no deps). */
function delay(ms: number): Promise<void> {
  return new Promise((r) => setTimeout(r, ms));
}

// ── public entry points ───────────────────────────────────────────────────────

/**
 * Pop the NATIVE macOS notification Allow/Deny dialog for the SIGNED GoCode
 * helper (the first time), or resolve to the persisted decision on later runs.
 * Returns the parsed {@link HelperResult}; `granted:true` / `status:"authorized"`
 * means the user allowed (or had already allowed) GoCode desktop notifications.
 *
 * On a machine where the signed bundle isn't available (non-macOS, or a publish
 * that didn't ship it) this resolves to `{ unavailable:true }` so the caller can
 * fall back to the legacy applet + "open Settings" nudge.
 */
export async function requestMacPermission(
  opts: MacHelperOptions = {},
  versionTag = VERSION,
): Promise<HelperResult> {
  // Give the dialog a generous window: the user has to read + click.
  const timeoutMs = opts.timeoutMs ?? DEFAULT_HELPER_TIMEOUT_MS;
  return runHelper("request-permission", ["--timeout", String(Math.floor(timeoutMs / 1000))], opts, versionTag);
}

/** Read the current authorization status without prompting (read-only). */
export async function macHelperStatus(
  opts: MacHelperOptions = {},
  versionTag = VERSION,
): Promise<HelperResult> {
  return runHelper("status", [], opts, versionTag);
}

/** A branded banner request routed through the SIGNED helper. */
export interface HelperNotifyInput {
  title: string;
  body: string;
  sound: boolean;
  /** Optional click target: open this macOS app at this project path on click. */
  clickApp?: string;
  clickPath?: string;
}

/**
 * Post ONE first-class UserNotifications banner via the SIGNED helper (attributed
 * to the authorized "GoCode" app, with a real click action). Falls back to
 * `{ unavailable:true }` when the signed bundle isn't usable, so the caller can
 * use the legacy applet path instead.
 */
export async function notifyViaMacHelper(
  input: HelperNotifyInput,
  opts: MacHelperOptions = {},
  versionTag = VERSION,
): Promise<HelperResult> {
  const args = [
    "--title", input.title,
    "--body", input.body,
    "--sound", input.sound ? "1" : "0",
  ];
  if (input.clickApp && input.clickPath) {
    args.push("--click-app", input.clickApp, "--click-path", input.clickPath);
  }
  return runHelper("notify", args, opts, versionTag);
}
