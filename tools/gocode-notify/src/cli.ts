#!/usr/bin/env node
// gocode-notify CLI entrypoint.
//
// This is the SCAFFOLD only (Milestone A, task 1). Individual subcommands
// (login / send / test / setup / status / mcp / uninstall) are implemented in
// later milestones. For now the entrypoint resolves help/version and reports
// not-yet-implemented for the known commands so the bin is wired and testable.
import { realpathSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { VERSION } from "./version.js";
import { login } from "./login.js";
import { resolveServerUrl, type PathOpts } from "./creds.js";
import { launch, type LaunchInput, type LaunchResult } from "./launch.js";
import {
  send,
  isNotifyKind,
  NOTIFY_KINDS,
  type SendOptions,
  type SendPayload,
} from "./send.js";
import { enqueue, flush } from "./outbox.js";
import { gatherStatus, formatStatus, formatStatusSteps } from "./status.js";
import { isAgentDriven, stdoutSink, type StepSink } from "./agent.js";
import { serveStdio, type McpDeps } from "./mcp.js";
import { setup, type SetupOptions } from "./setup.js";
import { uninstall, type UninstallOptions } from "./uninstall.js";
import { cmdConfig } from "./config.js";
import {
  onStop,
  isClaudeHookImportedByCursor,
  parseCursorStopStatus,
  cursorStopStatusToKind,
  type OnStopOptions,
  clickTarget,
  projectLabel,
} from "./on_stop.js";
import {
  notifyDesktop,
  requestDesktopPermission,
  desktopDisabledByEnv,
  type DesktopResult,
} from "./desktop_notify.js";
import { resolveNotifySettings } from "./config.js";
import { deriveRepoIdentity } from "./repo_key.js";
import { decorateTitle, decorateBody } from "./notify_copy.js";
import { gatherDoctor, formatDoctor } from "./doctor.js";

/** Subcommands the finished CLI will expose (see PRD §4.1). */
export const COMMANDS = [
  "login",
  "send",
  "test",
  "setup",
  "status",
  "doctor",
  "permissions",
  "mcp",
  "uninstall",
  "config",
  "on-stop",
  "on-notification",
  "launch",
] as const;

/** Aliases that route to a canonical command in {@link runAsync}. */
export const COMMAND_ALIASES: Readonly<Record<string, Command>> = {
  autopilot: "launch",
};

export type Command = (typeof COMMANDS)[number];

/**
 * Read all available data from `process.stdin` when it is a pipe (not a TTY),
 * returning the full content as a string. Best-effort: returns an empty string on
 * any error or if stdin is a TTY (no data to consume). Used by {@link cmdOnStop}
 * to consume the Cursor `stop` hook's JSON payload (T-CUR1 / PRD §8.5).
 *
 * The read is bounded to {@link MAX_STDIN_BYTES} to prevent a misbehaving hook
 * from blocking with an enormous payload. The function resolves (never rejects)
 * so it can never block the hook's turn.
 */
export const MAX_STDIN_BYTES = 65536; // 64 KiB — far more than any hook JSON

export async function readStdinIfPipe(stream?: NodeJS.ReadableStream): Promise<string> {
  const src = stream ?? process.stdin;
  // In a TTY / non-pipe context there is nothing to read — return early so we
  // never block waiting for input on an interactive terminal.
  if ((src as NodeJS.ReadStream).isTTY) return "";
  return new Promise<string>((resolve) => {
    const chunks: Buffer[] = [];
    let totalBytes = 0;
    src.on("data", (chunk: Buffer | string) => {
      const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk);
      totalBytes += buf.byteLength;
      if (totalBytes <= MAX_STDIN_BYTES) chunks.push(buf);
    });
    src.on("end", () => {
      try {
        resolve(Buffer.concat(chunks).toString("utf8"));
      } catch {
        resolve("");
      }
    });
    src.on("error", () => resolve(""));
  });
}

export function printHelp(): void {
  console.log(
    [
      `gocode-notify v${VERSION}`,
      "",
      "Free phone notifications for any coding agent via the GoCode app.",
      "",
      "Usage: gocode-notify <command> [options]",
      "",
      "Commands:",
      "  login      Pair this machine with your GoCode account",
      "  send       Send a single push notification",
      "  test       Send a canned test push (add --desktop for a local banner)",
      "  setup      Pair + detect runtimes + write configs",
      "  status     Report credentials / server / detected runtimes",
      "  doctor     Self-diagnostic checklist with exact fix commands",
      "  permissions  Request macOS desktop-notification permission (opens Settings)",
      "  mcp        Run as an MCP server over stdio",
      "  uninstall  Remove entries this tool added",
      "  config     Get/set Notify settings (get | set <key> <value> | pull)",
      "  on-stop    End-of-turn dispatcher (auto-push or finished ping)",
      "  on-notification  Needs-input hook dispatcher (embedded-Cursor aware)",
      "  launch     Hand a big task off to your GoCode server (alias: autopilot)",
      "",
      "  -h, --help       Show this help",
      "  -v, --version    Print the version",
      "  --agent-driven   Emit one JSON line per step (machine-readable)",
    ].join("\n"),
  );
}

/**
 * Parse `--flag value` / `--flag=value` pairs from an argv slice. A flag with no
 * following value (end of argv or another `--flag` next) becomes a boolean
 * `true`. Bare positionals are ignored — the CLI is flag-driven. Used by
 * subcommand handlers; kept tiny to honour the zero-dep rule (no arg library).
 */
export function parseFlags(argv: readonly string[]): Map<string, string | true> {
  const flags = new Map<string, string | true>();
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (!arg.startsWith("--")) continue;
    const eq = arg.indexOf("=");
    if (eq !== -1) {
      flags.set(arg.slice(2, eq), arg.slice(eq + 1));
      continue;
    }
    const key = arg.slice(2);
    const next = argv[i + 1];
    if (next !== undefined && !next.startsWith("--")) {
      flags.set(key, next);
      i++;
    } else {
      flags.set(key, true);
    }
  }
  return flags;
}

/** Read a flag as a string, or undefined when absent / passed as a bare boolean. */
function flagString(flags: Map<string, string | true>, name: string): string | undefined {
  const v = flags.get(name);
  return typeof v === "string" ? v : undefined;
}

/**
 * Collect the bare positional arguments from an argv slice, mirroring the exact
 * value-consumption logic of {@link parseFlags} so a positional is never confused
 * with a flag's value. A `--flag value` pair consumes `value`; a `--flag=value`
 * or a trailing/boolean `--flag` consumes nothing. Everything left over (an arg
 * not starting with `--` and not eaten as a flag value) is a positional. Used by
 * `launch`, whose task string is positional (PRD §4.2).
 */
export function collectPositionals(argv: readonly string[]): string[] {
  const positionals: string[] = [];
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg.startsWith("--")) {
      if (arg.indexOf("=") !== -1) continue;
      const next = argv[i + 1];
      if (next !== undefined && !next.startsWith("--")) i++;
      continue;
    }
    positionals.push(arg);
  }
  return positionals;
}

/** Injectable dependencies for {@link cmdLogin} (lets tests stub fetch/HOME/sink). */
export interface LoginCommandDeps extends PathOpts {
  /** Injectable fetch (defaults to the global, via {@link login}). */
  fetchImpl?: typeof fetch;
  /** Timeout override in ms (defaults to login's 10s cap). */
  timeoutMs?: number;
  /** Injectable interactive code prompt (defaults to a readline prompt). */
  promptCode?: () => Promise<string>;
  /** Sink for `--agent-driven` step lines (defaults to {@link stdoutSink}). */
  sink?: StepSink;
}

/** Handle `gocode-notify login [--code N] [--label "..."] [--server URL] [--agent-driven]`. */
export async function cmdLogin(args: readonly string[], deps: LoginCommandDeps = {}): Promise<number> {
  const flags = parseFlags(args);
  const agent = isAgentDriven(flags);
  const sink = deps.sink ?? stdoutSink;

  // In agent-driven mode there is no human at the terminal: an absent --code is
  // an error, not a cue to prompt. Inject a prompt that fails fast so login()
  // returns a clean ok:false step instead of blocking on stdin (PRD §2.4).
  const promptCode =
    deps.promptCode ??
    (agent
      ? async (): Promise<string> => {
          throw new Error("--agent-driven requires --code (no interactive prompt)");
        }
      : undefined);

  const result = await login({
    code: flagString(flags, "code"),
    label: flagString(flags, "label"),
    server: flagString(flags, "server"),
    home: deps.home,
    fetchImpl: deps.fetchImpl,
    timeoutMs: deps.timeoutMs,
    promptCode,
  });

  if (result.ok && result.credentials) {
    if (agent) {
      sink({
        step: "login",
        ok: true,
        detail: `paired as ${result.credentials.user_id} (${result.credentials.label})`,
      });
    } else {
      console.log(`✓ Paired as ${result.credentials.user_id} (${result.credentials.label}).`);
      console.log("  Credentials saved to ~/.gocode/credentials");
    }
    return 0;
  }

  const error = result.error ?? "pairing failed";
  if (agent) {
    sink({ step: "login", ok: false, detail: error });
  } else {
    console.error(`gocode-notify login: ${error}`);
  }
  return 1;
}

/** Injectable dependencies for {@link cmdSend} (lets tests stub fetch/HOME). */
export interface SendCommandDeps extends PathOpts {
  /** Injectable fetch (defaults to the global, via {@link send}). */
  fetchImpl?: typeof fetch;
  /** Request timeout override in ms (defaults to send's 5s cap). */
  timeoutMs?: number;
  /** Timestamp source for log/outbox lines (defaults to ISO now). */
  timestamp?: () => string;
  /** Sink for `--agent-driven` step lines (defaults to {@link stdoutSink}). */
  sink?: StepSink;
  /**
   * Injectable desktop-banner impl for {@link fireSendDesktop} (defaults to the
   * real {@link notifyDesktop}). Lets tests assert the parallel desktop banner
   * without raising a real OS banner.
   */
  notifyDesktopImpl?: typeof notifyDesktop;
}

/**
 * Fire a branded desktop banner for a `send` (any kind — notably
 * `awaiting_input` questions and `error`s, which never flow through the
 * `on-stop` finish dispatcher). This is the parity twin of `on_stop.fireDesktop`
 * for the plain-`send` path, so EVERY notification the phone gets can also pop on
 * the computer (PRD §3).
 *
 * Behaviour:
 *   - Resolves this repo's identity + merged settings (60s-TTL cache) so the
 *     banner is gated on the SAME server-synced `desktop.enabled` as the phone.
 *   - Skips silently when desktop is disabled, or when even a best-effort banner
 *     can't be built. NEVER throws, NEVER blocks, NEVER affects the exit code
 *     (the phone push remains the source of truth).
 *   - Decorates title/body WORD-FOR-WORD like the phone push via the shared
 *     {@link decorateTitle}/{@link decorateBody}, and reuses the project label +
 *     click target (open the IDE for this project) the finish banner uses.
 *
 * An explicit `--title`/`--body` on the send wins over the per-kind default
 * (matching the phone, where an explicit title/body overrides the default copy).
 */
export async function fireSendDesktop(
  payload: SendPayload,
  deps: SendCommandDeps,
): Promise<DesktopResult | undefined> {
  // Hard machine-level opt-out (headless / CI / SSH / tests): bail BEFORE any
  // settings network call so this path is a true no-op when desktop banners are
  // disabled for the box. Mirrors `notifyDesktop`'s own env check, but earlier —
  // so we never even resolve settings (which would otherwise add a fetch the
  // phone-send unit tests don't expect).
  if (desktopDisabledByEnv()) return undefined;

  // Resolve repo identity (for the project label + settings scoping + click
  // target). Best-effort: a derive failure → undefined repo → label falls back
  // to the cwd basename, exactly like the finish path.
  const cwd = process.cwd();
  let repo: Awaited<ReturnType<typeof deriveRepoIdentity>> | undefined;
  try {
    repo = await deriveRepoIdentity(cwd);
  } catch {
    repo = undefined;
  }

  // Resolve merged settings for this repo (fail-safe: if nothing is known the
  // resolver returns conservative defaults, where `desktop` is absent → ON by
  // default, matching the finish banner's `desktop?.enabled !== false`).
  let resolved;
  try {
    resolved = await resolveNotifySettings({
      home: deps.home,
      repo,
      fetchImpl: deps.fetchImpl,
      timeoutMs: deps.timeoutMs,
    });
  } catch {
    return undefined;
  }
  const settings = resolved.settings;
  // Gate on the SAME setting as the finish banner (ON by default; only an
  // explicit `false` silences the computer banner).
  if (settings.desktop?.enabled === false) return undefined;

  const source = payload.source;
  const project = payload.project ?? projectLabel(repo, cwd);
  // An explicit --title/--body wins (matches the phone send overriding default
  // copy); otherwise the shared decorators produce the per-kind default folded
  // with the source label + project, identical to the phone push.
  const title = payload.title
    ? payload.title
    : decorateTitle({ kind: payload.kind, source, project });
  const body = payload.body
    ? payload.body
    : decorateBody({ kind: payload.kind, project });

  const desktopImpl = deps.notifyDesktopImpl ?? notifyDesktop;
  try {
    return await desktopImpl(
      {
        title,
        body,
        kind: payload.kind,
        sound: settings.desktop?.sound !== false,
        // Clicking the banner opens the IDE window for THIS project (the agent's
        // cwd) — same behaviour as the finish banner. Omitted (display-only)
        // when we can't name the IDE or the path.
        click: clickTarget(source, cwd),
      },
      {
        home: deps.home,
        timeoutMs: deps.timeoutMs,
        timestamp: deps.timestamp,
      },
    );
  } catch {
    // A desktop banner must never block or fail a send.
    return undefined;
  }
}

/**
 * Handle `gocode-notify send --kind K [--title T] [--body B] [--source S]
 * [--project P] [--dedupe-key D] [--server URL]`.
 *
 * Validates `--kind` against the canonical enum (a usage error → non-zero exit,
 * since it is caught before any network and signals a misconfigured hook). Every
 * VALID send then follows the PRD §4.4 non-blocking contract: it ALWAYS exits 0,
 * even on network/server failure, so a hook never blocks the agent's turn. On a
 * delivery failure the payload is queued to the offline outbox; on a successful
 * send the backlog is flushed opportunistically (server is known reachable).
 *
 * In parallel with the phone push it fires a branded desktop banner via
 * {@link fireSendDesktop} (gated on `desktop.enabled`), so questions/errors
 * raised through `send` pop on the computer too — not just chat finishes.
 */
export async function cmdSend(args: readonly string[], deps: SendCommandDeps = {}): Promise<number> {
  const flags = parseFlags(args);
  const agent = isAgentDriven(flags);
  const quiet = flagBool(flags, "quiet");
  const sink = deps.sink ?? stdoutSink;

  const kind = flagString(flags, "kind");
  if (kind === undefined) {
    const detail = `--kind is required (one of: ${NOTIFY_KINDS.join(", ")})`;
    if (agent) sink({ step: "validate", ok: false, detail });
    else if (!quiet) console.error(`gocode-notify send: ${detail}`);
    return 2;
  }
  if (!isNotifyKind(kind)) {
    const detail = `invalid --kind "${kind}" (expected one of: ${NOTIFY_KINDS.join(", ")})`;
    if (agent) sink({ step: "validate", ok: false, detail });
    else if (!quiet) console.error(`gocode-notify send: ${detail}`);
    return 2;
  }

  const payload: SendPayload = { kind };
  const title = flagString(flags, "title");
  if (title) payload.title = title;
  const body = flagString(flags, "body");
  if (body) payload.body = body;
  const source = flagString(flags, "source");
  if (source) payload.source = source;
  const project = flagString(flags, "project");
  if (project) payload.project = project;
  const dedupeKey = flagString(flags, "dedupe-key");
  if (dedupeKey) payload.dedupe_key = dedupeKey;
  // --autopilot forces the "Autopilot" tray badge on (loop kinds are badged
  // automatically server-side; this is for an explicit non-loop Autopilot send).
  if (flagBool(flags, "autopilot")) payload.autopilot = true;

  const server = await resolveServerUrl(flagString(flags, "server"), deps);
  const sendOpts: SendOptions = {
    home: deps.home,
    fetchImpl: deps.fetchImpl,
    timeoutMs: deps.timeoutMs,
    timestamp: deps.timestamp,
    server,
  };

  // Fire the phone push and the branded desktop banner IN PARALLEL so the
  // computer is told the same instant the phone is (PRD §3) — for EVERY kind
  // that flows through `send`, notably `awaiting_input` (questions), which the
  // `on-stop` finish dispatcher never sees. Without this, only chat-FINISH
  // banners popped on the desktop and questions/errors raised via `send` were
  // phone-only. The banner is gated on the SAME server-synced `desktop.enabled`
  // setting as the finish banner, decorated WORD-FOR-WORD identically (same
  // emoji + source label + project), and is best-effort + total (never throws,
  // never blocks, never changes the exit code). See {@link fireSendDesktop}.
  const [result] = await Promise.all([
    send(payload, sendOpts),
    fireSendDesktop(payload, deps).catch(() => undefined),
  ]);
  if (result.ok) {
    // Server is reachable → drain any notifications queued while offline.
    await flush((p) => send(p, sendOpts), deps);
    const where =
      typeof result.sent === "number"
        ? ` (delivered to ${result.sent} device${result.sent === 1 ? "" : "s"})`
        : "";
    if (agent) sink({ step: "send", ok: true, detail: `sent ${payload.kind}${where}` });
    else if (!quiet) console.log(`✓ Sent ${payload.kind}${where}.`);
  } else {
    // Offline / failed → queue for the next send. Still exit 0 (non-blocking).
    await enqueue(payload, deps);
    const detail = `${payload.kind} not delivered (${result.error}); queued for retry`;
    if (agent) sink({ step: "send", ok: false, detail });
    else if (!quiet) console.error(`gocode-notify send: ${detail}.`);
  }
  // PRD §4.4: a failed notification must NEVER block a hook — always exit 0.
  return 0;
}

/** The canned payload `gocode-notify test` sends (PRD §4.1). */
export const TEST_PAYLOAD: SendPayload = {
  kind: "finished",
  title: "GoCode test",
  body: "If you can read this on your phone, gocode-notify is working.",
  source: "manual",
};

/**
 * Handle `gocode-notify test [--server URL]`. Sends the canned {@link TEST_PAYLOAD}
 * push so a user (or an agent installer, per PRD §2 Path 2) can verify the phone
 * receives it post-install.
 *
 * Unlike {@link cmdSend} — which is wired into fire-and-forget hooks and so MUST
 * always exit 0 — `test` is an interactive diagnostic. It reports the outcome and
 * exits NON-zero on failure so the human/agent running it sees that the push did
 * not reach the server. It does not queue to the outbox (a stale "GoCode test"
 * surfacing later would be confusing); it is a clean one-shot probe.
 */
export async function cmdTest(args: readonly string[], deps: SendCommandDeps = {}): Promise<number> {
  const flags = parseFlags(args);
  const agent = isAgentDriven(flags);
  const sink = deps.sink ?? stdoutSink;

  // `--desktop`: fire a BRANDED local desktop banner so the user can verify the
  // computer-notification path (and its GoCode branding) works during install,
  // independent of the phone push (GOCODE_NOTIFY_DESKTOP PRD §3). Unlike the
  // fire-and-forget hook path, this interactive probe reports the real outcome
  // and exits non-zero on failure so the human/agent sees it.
  if (flagBool(flags, "desktop")) {
    const desk = await notifyDesktop(
      {
        title: "GoCode test",
        body: "If you can read this banner, GoCode desktop notifications work.",
        kind: "finished",
        sound: true,
      },
      { home: deps.home, timeoutMs: deps.timeoutMs, timestamp: deps.timestamp },
    );
    if (desk.ok) {
      if (agent) sink({ step: "test-desktop", ok: true, detail: `desktop banner shown (${desk.platform})` });
      else console.log(`✓ Desktop banner shown (${desk.platform}). Look for the GoCode notification on your screen.`);
      return 0;
    }
    const detail = `desktop banner not shown (${desk.error ?? "unknown"})`;
    if (agent) sink({ step: "test-desktop", ok: false, detail });
    else console.error(`gocode-notify test --desktop: ${detail}.`);
    return 1;
  }

  const server = await resolveServerUrl(flagString(flags, "server"), deps);
  const sendOpts: SendOptions = {
    home: deps.home,
    fetchImpl: deps.fetchImpl,
    timeoutMs: deps.timeoutMs,
    timestamp: deps.timestamp,
    server,
  };

  const result = await send(TEST_PAYLOAD, sendOpts);
  if (result.ok) {
    const where =
      typeof result.sent === "number"
        ? ` (delivered to ${result.sent} device${result.sent === 1 ? "" : "s"})`
        : "";
    if (agent) sink({ step: "test", ok: true, detail: `test push sent${where}` });
    else console.log(`✓ Test push sent${where}. Check your phone for the GoCode notification.`);
    return 0;
  }
  const detail = `test push not delivered (${result.error})`;
  if (agent) sink({ step: "test", ok: false, detail });
  else console.error(`gocode-notify test: ${detail}.`);
  return 1;
}

/**
 * Handle `gocode-notify permissions` (alias `perms`). Makes the OS
 * notification-permission UI appear so the user grants GoCode desktop banners
 * with a click instead of hunting through Settings.
 *
 * On macOS this now pops the REAL native Allow/Deny modal via the Developer-ID-
 * signed helper bundled in the package (see {@link requestDesktopPermission}); if
 * the signed helper is unavailable or you previously denied, it falls back to
 * registering the branded bundle, opening System Settings → Notifications, and
 * firing a priming banner. Always exits 0 — best-effort convenience, never a gate.
 */
export async function cmdPermissions(args: readonly string[], deps: SendCommandDeps = {}): Promise<number> {
  const flags = parseFlags(args);
  const agent = isAgentDriven(flags);
  const sink = deps.sink ?? stdoutSink;

  const res = await requestDesktopPermission({
    home: deps.home,
    timeoutMs: deps.timeoutMs,
    timestamp: deps.timestamp,
  });

  if (agent) {
    // `ok` reflects whether the NOTIFICATION path actually worked (the priming
    // banner fired) — NOT merely that we opened Settings. On macOS, opening
    // Settings is only a partial remediation; reporting ok:true off it alone
    // would be false-success telemetry for automation consuming the sink.
    sink({
      step: "permissions",
      ok: res.primed,
      detail: res.message,
    });
  } else {
    console.log(`🔔 ${res.message}`);
    if (res.platform === "darwin" && !res.primed) {
      // Only show the Settings-hunt hint when we did NOT manage a real grant
      // (e.g. previously denied, or the signed helper wasn't available).
      console.log(
        "   (If no dialog appeared, enable “Allow Notifications” for GoCode in\n" +
          "    System Settings → Notifications — it’s now one tap away.)",
      );
    }
  }
  return 0;
}

/**
 * Handle `gocode-notify status [--server URL]`. Prints a coherent report of
 * credentials / server reachability / detected runtimes (PRD §4.1, §8). Purely
 * informational — always exits 0, even when nothing is paired or reachable.
 */
export async function cmdStatus(args: readonly string[], deps: SendCommandDeps = {}): Promise<number> {
  const flags = parseFlags(args);
  const agent = isAgentDriven(flags);
  const sink = deps.sink ?? stdoutSink;
  const report = await gatherStatus({
    home: deps.home,
    serverFlag: flagString(flags, "server"),
    fetchImpl: deps.fetchImpl,
    timeoutMs: deps.timeoutMs,
  });
  if (agent) {
    for (const step of formatStatusSteps(report)) sink(step);
  } else {
    for (const line of formatStatus(report)) console.log(line);
  }
  return 0;
}

/** Injectable dependencies for {@link cmdDoctor} (lets tests stub fetch/HOME/PATH). */
export interface DoctorCommandDeps extends PathOpts {
  /** Injectable fetch for the server probe. */
  fetchImpl?: typeof fetch;
  /** Probe timeout override in ms. */
  timeoutMs?: number;
  /** Override for `$PATH` (lets tests inject a fixture PATH). */
  pathEnv?: string;
  /** `--server` flag override (used when deps supply it programmatically). */
  serverFlag?: string;
}

/**
 * Handle `gocode-notify doctor [--server URL]` (PRD §8.6 R10 / T-COV4).
 * Prints a checklist: (1) paired? (2) server reachable? (3) which runner hooks
 * installed (Cursor stop / Claude Stop + Notification)? (4) gocode-notify on
 * PATH for non-login shells? Each ✗ item prints the exact fix command.
 * Always exits 0 — it is an informational report, not a gate.
 */
export async function cmdDoctor(args: readonly string[], deps: DoctorCommandDeps = {}): Promise<number> {
  const flags = parseFlags(args);
  const report = await gatherDoctor({
    home: deps.home,
    serverFlag: flagString(flags, "server") ?? deps.serverFlag,
    fetchImpl: deps.fetchImpl,
    timeoutMs: deps.timeoutMs,
    pathEnv: deps.pathEnv,
  });
  for (const line of formatDoctor(report)) console.log(line);
  return 0;
}

/** True when a flag is present as a bare boolean or explicit `=true`. */
function flagBool(flags: Map<string, string | true>, name: string): boolean {
  const v = flags.get(name);
  return v === true || v === "true";
}

/** Injectable dependencies for {@link cmdSetup} (lets tests stub the orchestration). */
export interface SetupCommandDeps extends PathOpts {
  /** Injectable fetch (passed through to the pair step). */
  fetchImpl?: typeof fetch;
  /** Timeout override in ms (passed through to the pair step). */
  timeoutMs?: number;
  /** Injectable interactive code prompt (defaults to a readline prompt via login). */
  promptCode?: () => Promise<string>;
  /** Injectable pair step (defaults to {@link login} via {@link setup}). */
  pairImpl?: SetupOptions["pairImpl"];
  /** Injectable runtime detector (defaults to detectRuntimes via {@link setup}). */
  detectImpl?: SetupOptions["detectImpl"];
  /** Injectable per-runtime config writer (defaults to the pending writer). */
  writeConfig?: SetupOptions["writeConfig"];
  /** Sink for `--agent-driven` step lines (defaults to {@link stdoutSink}). */
  sink?: StepSink;
}

/**
 * Handle `gocode-notify setup [--pair-code N] [--label "..."] [--server URL]
 * [--force] [--agent-driven]`. Runs the installer orchestration (PRD §5): pair →
 * detect runtimes → write configs → summary. Idempotent; `--force` re-pairs.
 *
 * In `--agent-driven` mode each step is emitted as one JSON line and an absent
 * `--pair-code` is an error (no interactive prompt — there is no human at the
 * terminal), mirroring `cmdLogin`. Exit 0 when setup succeeded, else 1.
 */
export async function cmdSetup(args: readonly string[], deps: SetupCommandDeps = {}): Promise<number> {
  const flags = parseFlags(args);
  const agent = isAgentDriven(flags);
  const sink = deps.sink ?? stdoutSink;

  // No human at the terminal in agent-driven mode: an absent --pair-code is an
  // error, not a cue to prompt. Inject a prompt that fails fast (same contract
  // as cmdLogin) so the pair step returns a clean ok:false instead of hanging.
  const promptCode =
    deps.promptCode ??
    (agent
      ? async (): Promise<string> => {
          throw new Error("--agent-driven requires --pair-code (no interactive prompt)");
        }
      : undefined);

  const result = await setup({
    pairCode: flagString(flags, "pair-code"),
    label: flagString(flags, "label"),
    server: flagString(flags, "server"),
    force: flagBool(flags, "force"),
    home: deps.home,
    fetchImpl: deps.fetchImpl,
    timeoutMs: deps.timeoutMs,
    promptCode,
    pairImpl: deps.pairImpl,
    detectImpl: deps.detectImpl,
    writeConfig: deps.writeConfig,
  });

  if (agent) {
    for (const step of result.steps) sink(step);
  } else {
    console.log("gocode-notify setup");
    console.log("");
    for (const step of result.steps) {
      console.log(`  ${step.ok ? "✓" : "✗"} ${step.step}: ${step.detail}`);
    }
  }

  // On macOS, proactively trigger the notification-permission flow so the user
  // doesn't have to hunt for the GoCode toggle: register the branded bundle,
  // open System Settings → Notifications, and fire a priming banner. Skipped in
  // agent-driven mode (no human to grant it) and when setup didn't succeed.
  // Best-effort — never flips the setup exit code (a permission nudge failing
  // must not make `setup` report failure).
  if (!agent && result.ok && process.platform === "darwin") {
    try {
      const perm = await requestDesktopPermission({
        home: deps.home,
        timeoutMs: deps.timeoutMs,
      });
      console.log("");
      console.log(`  🔔 Desktop notifications: ${perm.message}`);
    } catch (err) {
      // Never let a permission nudge fail the setup — but DO leave a breadcrumb
      // so an unexpected throw here isn't completely invisible to the user.
      console.log("");
      console.log(
        `  🔔 Desktop notifications: couldn't run the permission nudge (${
          err instanceof Error ? err.message : String(err)
        }). Run \`gocode-notify permissions\` manually.`,
      );
    }
  }

  return result.ok ? 0 : 1;
}

/** Injectable dependencies for {@link cmdUninstall} (lets tests stub the runtime layer). */
export interface UninstallCommandDeps extends PathOpts {
  /** Injectable per-runtime uninstallers (defaults to Claude Code + Cursor). */
  uninstallers?: UninstallOptions["uninstallers"];
  /** Sink for `--agent-driven` step lines (defaults to {@link stdoutSink}). */
  sink?: StepSink;
}

/**
 * Handle `gocode-notify uninstall [--agent-driven]`. Removes EXACTLY the entries
 * this tool added to each runtime — our hooks, MCP entry, and rule/skill — while
 * preserving the user's own config (PRD §4.1, §11). Idempotent and never
 * destructive of credentials. In `--agent-driven` mode each step is emitted as
 * one JSON line. Exit 0 when every runtime uninstall succeeded (or was a clean
 * no-op), else 1.
 */
export async function cmdUninstall(
  args: readonly string[],
  deps: UninstallCommandDeps = {},
): Promise<number> {
  const flags = parseFlags(args);
  const agent = isAgentDriven(flags);
  const sink = deps.sink ?? stdoutSink;

  const result = await uninstall({ home: deps.home, uninstallers: deps.uninstallers });

  if (agent) {
    for (const step of result.steps) sink(step);
  } else {
    console.log("gocode-notify uninstall");
    console.log("");
    for (const step of result.steps) {
      console.log(`  ${step.ok ? "✓" : "✗"} ${step.step}: ${step.detail}`);
    }
  }
  return result.ok ? 0 : 1;
}

/**
 * Handle `gocode-notify mcp [--server URL]`. Runs the stdio MCP server (PRD
 * §4.3) until the client disconnects. Resolves to 0 once the connection closes
 * cleanly. Note: this is NOT `--agent-driven`-aware — MCP speaks JSON-RPC on
 * stdout, so the stream must be left untouched for the protocol.
 */
export async function cmdMcp(args: readonly string[], deps: McpDeps = {}): Promise<number> {
  const flags = parseFlags(args);
  await serveStdio({ ...deps, serverFlag: flagString(flags, "server") });
  return 0;
}

/** Injectable dependencies for {@link cmdOnStop} (lets tests stub the dispatcher). */
export interface OnStopCommandDeps extends PathOpts {
  /** Injectable fetch (passed through to settings resolution + send/push). */
  fetchImpl?: typeof fetch;
  /** Timeout override in ms (passed through downstream). */
  timeoutMs?: number;
  /** Timestamp source for log lines (defaults to ISO now). */
  timestamp?: () => string;
  /** Injectable dispatcher (defaults to {@link onStop}). */
  onStopImpl?: (opts: OnStopOptions) => Promise<Awaited<ReturnType<typeof onStop>>>;
  /** Sink for `--agent-driven` step lines (defaults to {@link stdoutSink}). */
  sink?: StepSink;
  /**
   * Raw stdin text from the hook process (T-CUR1 / PRD §8.5). When set, bypasses
   * the real stdin read so tests can stub per-status without touching the TTY.
   * The CLI reads process.stdin automatically when undefined AND stdin is a pipe
   * (not a TTY). Pass an empty string to explicitly suppress reading.
   */
  hookStdin?: string;
  /**
   * Injectable stdin reader (defaults to reading `process.stdin`). Returns the
   * full stdin contents as a string or an empty string on error/timeout. Tests
   * should prefer the `hookStdin` shortcut over providing this function directly.
   */
  readStdin?: () => Promise<string>;
}

/**
 * Handle `gocode-notify on-stop --source S [--dedupe-key D] [--cwd DIR]
 * [--server URL] [--dry-run] [--agent-driven]` (PRD §2.2). The single command
 * the runtime stop hooks call: it resolves settings and either runs the
 * auto-push flow (which sends its own notification) OR fires the plain
 * `finished` ping — never both, so a turn yields exactly one notification.
 *
 * Like every hook entry it follows the PRD §0.5 non-blocking contract: it
 * ALWAYS exits 0, even on a failed push/send, so a slow or failed notification
 * can never block the agent's turn.
 */
export async function cmdOnStop(args: readonly string[], deps: OnStopCommandDeps = {}): Promise<number> {
  const flags = parseFlags(args);
  const agent = isAgentDriven(flags);
  const quiet = flagBool(flags, "quiet");
  const sink = deps.sink ?? stdoutSink;

  // Read the hook's stdin JSON (T-CUR1 / PRD §8.5). The Cursor `stop` hook pipes
  // its event data to the process stdin; we consume it here so on-stop can map
  // the `status` field to the correct notification kind. Best-effort: errors and
  // TTY contexts return an empty string (falls back to `finished` in on_stop.ts).
  //
  // Injection priority: deps.hookStdin (test stub) > deps.readStdin (test reader)
  // > real stdin read. An explicit empty string from deps.hookStdin means "no
  // stdin provided" (do not read from the real process.stdin).
  const hookStdin =
    deps.hookStdin !== undefined
      ? deps.hookStdin
      : await (deps.readStdin ?? readStdinIfPipe)();

  const server = await resolveServerUrl(flagString(flags, "server"), deps);
  const run = deps.onStopImpl ?? onStop;
  const result = await run({
    home: deps.home,
    source: flagString(flags, "source"),
    cwd: flagString(flags, "cwd"),
    dedupeKey: flagString(flags, "dedupe-key"),
    server,
    dryRun: flagBool(flags, "dry-run"),
    fetchImpl: deps.fetchImpl,
    timeoutMs: deps.timeoutMs,
    timestamp: deps.timestamp,
    hookStdin,
  });

  const delivered =
    result.mode === "push"
      ? result.push?.notified === true
      : result.mode === "send"
        ? result.send?.ok === true
        : undefined;
  const fallbackKind = cursorStopStatusToKind(parseCursorStopStatus(hookStdin));
  const detail =
    result.mode === "push"
      ? `auto-push: ${result.push?.outcome ?? "unknown"}${delivered ? " (notified)" : ""}`
      : result.mode === "dry-run-send"
        ? "dry-run: would send finished (auto-push off)"
        : result.mode === "deduped"
          ? "deduped: another source already notified for this run"
          : result.mode === "autopilot-suppressed"
            ? "autopilot-suppressed: an Autopilot loop owns this turn's ping"
            : result.mode === "embedded-claude-suppressed"
              ? "embedded-claude-suppressed: native Cursor hook owns this turn"
              : `${fallbackKind} ${delivered ? "delivered" : "not delivered"}`;

  if (agent) {
    sink({ step: "on-stop", ok: true, detail });
  } else if (!quiet) {
    console.log(`✓ on-stop (${result.mode}): ${detail}`);
  }
  // PRD §0.5 / §4.4: a stop hook must NEVER block the turn — always exit 0.
  return 0;
}

/**
 * Claude Notification types that actually mean the agent is waiting for the
 * user. This defensive payload filter protects users who upgraded the executable
 * to 0.6.6 through `@latest` but have not rerun setup yet, so their installed
 * 0.6.5 Notification group still has no matcher.
 */
export const CLAUDE_INPUT_NOTIFICATION_TYPES = new Set([
  "permission_prompt",
  "idle_prompt",
  "elicitation_dialog",
  "agent_needs_input",
]);

/**
 * Extract Claude Code's notification discriminator. A missing/invalid payload
 * returns undefined so legacy Claude versions (whose Notification stdin did not
 * include `notification_type`) retain the historical awaiting-input behavior.
 */
export function parseClaudeNotificationType(hookStdin: string | undefined): string | undefined {
  if (!hookStdin || hookStdin.trim() === "") return undefined;
  try {
    const parsed = JSON.parse(hookStdin) as unknown;
    if (!parsed || typeof parsed !== "object") return undefined;
    const notificationType = (parsed as Record<string, unknown>).notification_type;
    return typeof notificationType === "string" && notificationType.trim() !== ""
      ? notificationType.trim()
      : undefined;
  } catch {
    return undefined;
  }
}

/**
 * Handle Claude Code's `Notification` hook while avoiding Cursor's third-party
 * import duplicate and non-input notification classes. Standalone Claude input
 * requests are forwarded to the normal awaiting-input send. Known non-input
 * events (`auth_success`, elicitation completion/response, `agent_completed`)
 * are ignored. Cursor-imported payloads carry `cursor_version` and are ignored
 * because Cursor's native question hook is authoritative when available.
 */
export async function cmdOnNotification(
  args: readonly string[],
  deps: SendCommandDeps & {
    hookStdin?: string;
    readStdin?: () => Promise<string>;
    sendCommandImpl?: typeof cmdSend;
  } = {},
): Promise<number> {
  const flags = parseFlags(args);
  const source = flagString(flags, "source") ?? "claude_code";
  const hookStdin =
    deps.hookStdin !== undefined
      ? deps.hookStdin
      : await (deps.readStdin ?? readStdinIfPipe)();
  if (isClaudeHookImportedByCursor(source, hookStdin)) return 0;
  const notificationType = parseClaudeNotificationType(hookStdin);
  if (
    notificationType !== undefined &&
    !CLAUDE_INPUT_NOTIFICATION_TYPES.has(notificationType)
  ) {
    return 0;
  }

  const forwarded = [
    "--kind",
    "awaiting_input",
    "--source",
    source,
    "--title",
    "Agent needs you",
    "--quiet",
  ];
  const dedupeKey = flagString(flags, "dedupe-key");
  if (dedupeKey) forwarded.push("--dedupe-key", dedupeKey);
  const server = flagString(flags, "server");
  if (server) forwarded.push("--server", server);
  return (deps.sendCommandImpl ?? cmdSend)(forwarded, deps);
}

/** Injectable dependencies for {@link cmdLaunch} (lets tests stub fetch/HOME/launch). */
export interface LaunchCommandDeps extends PathOpts {
  /** Injectable fetch (defaults to the global, via {@link launch}). */
  fetchImpl?: typeof fetch;
  /** Request timeout override in ms (defaults to launch's 30s cap). */
  timeoutMs?: number;
  /** Timestamp source for log lines (defaults to ISO now). */
  timestamp?: () => string;
  /** Environment used for IDE detection (defaults to `process.env`, via launch). */
  env?: NodeJS.ProcessEnv;
  /** Injectable launch core (defaults to {@link launch}) — lets tests stub it whole. */
  launchImpl?: (input: LaunchInput, opts: Parameters<typeof launch>[1]) => Promise<LaunchResult>;
  /** Sink for `--agent-driven` step lines (defaults to {@link stdoutSink}). */
  sink?: StepSink;
}

/**
 * Handle `gocode-notify launch "<task>" [--repo owner/repo] [--branch suffix]
 * [--prd-file path.md] [--model "Profile"] [--runner-kind K] [--server URL]
 * [--agent-driven]` (alias `autopilot`). Hands a big, multi-step task off to the
 * user's GoCode server to run as an autonomous Autopilot loop (PRD §4.2).
 *
 * The positional task string maps to `message`; `--prd-file` reads a file and
 * sends it as `prd_markdown` instead — the two are mutually exclusive (a usage
 * error → exit 2, before any network). Unlike the fire-and-forget `send`/`on-stop`
 * hooks, `launch` is an explicit, interactive action: it reports real failures
 * with a NON-zero exit (like `test`) and never queues to the offline outbox.
 */
export async function cmdLaunch(args: readonly string[], deps: LaunchCommandDeps = {}): Promise<number> {
  const flags = parseFlags(args);
  const agent = isAgentDriven(flags);
  const sink = deps.sink ?? stdoutSink;
  const fail = (detail: string, code: number): number => {
    if (agent) sink({ step: "launch", ok: false, detail });
    else console.error(`gocode-notify launch: ${detail}`);
    return code;
  };

  // Drop the `--agent-driven` boolean from positionals so it is never mistaken
  // for the task string; everything else not consumed as a flag value is a task.
  const positionals = collectPositionals(args);
  const task = positionals.length > 0 ? positionals.join(" ") : undefined;
  const prdFile = flagString(flags, "prd-file");

  // Exactly-one-of the two task sources — caught locally before any network so
  // the user gets a clear usage error (the server enforces the same rule, 422).
  if (task !== undefined && prdFile !== undefined) {
    return fail("provide either a task string OR --prd-file, not both", 2);
  }
  if (task === undefined && prdFile === undefined) {
    return fail('a task is required: gocode-notify launch "<task>" (or --prd-file <path>)', 2);
  }

  const input: LaunchInput = {};
  if (prdFile !== undefined) {
    try {
      input.prdMarkdown = await readFile(prdFile, "utf8");
    } catch (err) {
      return fail(`could not read --prd-file ${prdFile}: ${err instanceof Error ? err.message : String(err)}`, 2);
    }
    input.prdFilename = prdFile.split("/").pop() || prdFile;
  } else {
    input.message = task;
  }
  const repo = flagString(flags, "repo");
  if (repo) input.selectedRepository = repo;
  const branch = flagString(flags, "branch");
  if (branch) input.branchSuffix = branch;
  const model = flagString(flags, "model");
  if (model) input.modelOverride = model;
  const runnerKind = flagString(flags, "runner-kind");
  if (runnerKind) input.runnerKind = runnerKind;

  const launchFn = deps.launchImpl ?? launch;
  const result = await launchFn(input, {
    home: deps.home,
    fetchImpl: deps.fetchImpl,
    timeoutMs: deps.timeoutMs,
    timestamp: deps.timestamp,
    env: deps.env,
    serverFlag: flagString(flags, "server"),
  });

  if (!result.ok) {
    // launch()'s error strings are already actionable (re-pair hint, status, etc.).
    return fail(result.error ?? "launch failed", 1);
  }

  const loop = result.loop_id ?? "(id pending)";
  const link = result.deep_link;
  const tail = "Running on your GoCode server — close your laptop; your phone will buzz when it's done.";
  if (agent) {
    const where = link ? ` (${link})` : "";
    sink({ step: "launch", ok: true, detail: `launched loop ${loop}${where}` });
  } else {
    console.log(`✓ Autopilot launched on your GoCode server.`);
    console.log(`  Loop: ${loop}`);
    if (link) console.log(`  Open: ${link}`);
    console.log(`  ${tail}`);
  }
  return 0;
}

/** Synchronous dispatcher: help/version/unknown + not-yet-implemented commands. */
export function run(argv: readonly string[]): number {
  const cmd = argv[0];

  if (cmd === undefined || cmd === "help" || cmd === "--help" || cmd === "-h") {
    printHelp();
    return 0;
  }

  if (cmd === "version" || cmd === "--version" || cmd === "-v") {
    console.log(VERSION);
    return 0;
  }

  if ((COMMANDS as readonly string[]).includes(cmd)) {
    console.error(`gocode-notify: command "${cmd}" is not implemented yet.`);
    return 1;
  }

  console.error(`gocode-notify: unknown command "${cmd}". Run "gocode-notify --help".`);
  return 2;
}

/**
 * Async dispatcher used by the bin entrypoint. Routes commands that perform I/O
 * (currently `login`) to their async handlers and delegates everything else to
 * the synchronous {@link run}.
 */
export async function runAsync(argv: readonly string[]): Promise<number> {
  const cmd = argv[0];
  if (cmd === "login") return cmdLogin(argv.slice(1));
  if (cmd === "send") return cmdSend(argv.slice(1));
  if (cmd === "test") return cmdTest(argv.slice(1));
  if (cmd === "status") return cmdStatus(argv.slice(1));
  if (cmd === "doctor") return cmdDoctor(argv.slice(1));
  if (cmd === "permissions" || cmd === "perms") return cmdPermissions(argv.slice(1));
  if (cmd === "setup") return cmdSetup(argv.slice(1));
  if (cmd === "mcp") return cmdMcp(argv.slice(1));
  if (cmd === "uninstall") return cmdUninstall(argv.slice(1));
  if (cmd === "config") return cmdConfig(argv.slice(1));
  if (cmd === "on-stop") return cmdOnStop(argv.slice(1));
  if (cmd === "on-notification") return cmdOnNotification(argv.slice(1));
  if (cmd === "launch" || cmd === "autopilot") return cmdLaunch(argv.slice(1));
  return run(argv);
}

/**
 * True when this module is the process entrypoint (run as the `gocode-notify`
 * bin), false when imported (e.g. by tests). Resolves symlinks (npm installs
 * the bin as a `.bin/` symlink) and uses `fileURLToPath` so paths with spaces
 * and Windows drive paths compare correctly.
 */
export function isMainModule(): boolean {
  const entry = process.argv[1];
  if (entry === undefined) return false;
  try {
    return realpathSync(entry) === fileURLToPath(import.meta.url);
  } catch {
    return false;
  }
}

// Only run when invoked as a binary, not when imported by tests.
if (isMainModule()) {
  runAsync(process.argv.slice(2)).then(
    (code) => process.exit(code),
    (err) => {
      console.error(`gocode-notify: ${err instanceof Error ? err.message : String(err)}`);
      process.exit(1);
    },
  );
}
