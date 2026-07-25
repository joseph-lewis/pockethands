// `gocode-notify doctor` — self-diagnostic checklist (PRD §8.6 R10 / T-COV4).
//
// Prints a human-readable checklist of the installation health so users know
// immediately what is missing and how to fix it.  Checks (in order):
//
//   1. Paired?        credentials exist and are valid.
//   2. Server reachable?  the bound (or default) server answers.
//   3. Runner hooks installed?  Claude Code Stop/Notification + Cursor stop.
//   4. `gocode-notify` on PATH?  resolvable in non-login shells.
//
// Every ✗ check prints the EXACT fix command so users never have to guess.
// Always exits 0 — it is a report, not a gate.
//
// The gather / format split mirrors `status.ts`:
//   `gatherDoctor`  → pure async data collection (injectable deps, fully testable)
//   `formatDoctor`  → pure sync rendering to string lines
//   `cmdDoctor`     → thin CLI wire-up in `cli.ts`
//
// Zero runtime deps — Node built-ins only, matching the package's zero-dep rule.
import { promises as fs } from "node:fs";
import path from "node:path";
import { readCredentials, resolveServerUrl, type PathOpts } from "./creds.js";
import { probeServer, DEFAULT_PROBE_TIMEOUT_MS, UNPAIRED_WARNING } from "./status.js";

// Re-export UNPAIRED_WARNING so existing `from "./doctor.js"` imports keep
// working after the constant moved to status.ts (T-COV1).
export { UNPAIRED_WARNING } from "./status.js";

// ─── Hook markers ──────────────────────────────────────────────────────────
// We detect our hook entries by looking for these stable tokens in the command
// strings.  The same tokens are used by claude.ts / cursor.ts for idempotent
// install / uninstall (kept in sync via the HOOK_SOURCE comments there).

/** Tokens that together identify OUR hook command (not @trygocode/sync). */
const NOTIFY_HOOK_NAME_TOKENS = ["@trygocode/notify", "gocode-notify", "notify send"] as const;
const CLAUDE_HOOK_SOURCE_TOKEN = "--source claude_code";

/** Token that identifies our Cursor stop hook in hooks.json. */
const CURSOR_HOOK_TOKEN = "--source cursor";

/** True only for a GoCode Notify command for the requested runtime source. */
function isNotifyHookCommand(command: string, sourceToken: string): boolean {
  return (
    command.includes(sourceToken) &&
    NOTIFY_HOOK_NAME_TOKENS.some((token) => command.includes(token))
  );
}

// ─── Types ─────────────────────────────────────────────────────────────────

/** One checklist item. */
export interface DoctorCheck {
  /** Short stable key, e.g. "paired", "server", "hook:claude-stop". */
  key: string;
  /** Human-readable label, e.g. "Paired?". */
  label: string;
  /** true = check passes, false = check fails. */
  ok: boolean;
  /** Detail appended after the mark, e.g. "paired as github:1 (MacBook)". */
  detail: string;
  /**
   * Exact fix command to print when ok === false.  Undefined when there is no
   * single-line fix (e.g. "run setup then retry").
   */
  fixCmd?: string;
}

/** Full doctor report. */
export interface DoctorReport {
  checks: DoctorCheck[];
}

/** Options for {@link gatherDoctor}. */
export interface DoctorOptions extends PathOpts {
  /** `--server` flag (highest server-URL precedence). */
  serverFlag?: string;
  /** Injectable fetch for the reachability probe. */
  fetchImpl?: typeof fetch;
  /** Probe timeout override in ms. */
  timeoutMs?: number;
  /** Override `$PATH` for the binary-on-PATH check (lets tests inject a fixture). */
  pathEnv?: string;
}

// ─── Helpers ───────────────────────────────────────────────────────────────

function resolveHomeDir(opts: PathOpts): string {
  return (opts.home as string | undefined) ?? process.env.HOME ?? process.env.USERPROFILE ?? "~";
}

/** Read a JSON file; returns null on any error (absent, bad JSON, bad perms). */
async function readJsonFile(p: string): Promise<unknown | null> {
  try {
    const raw = await fs.readFile(p, "utf8");
    return JSON.parse(raw);
  } catch {
    return null;
  }
}

/** True when `cmd` appears on any entry in `pathEnv` (colon-separated). */
async function commandOnPath(cmd: string, pathEnv: string | undefined): Promise<boolean> {
  if (!pathEnv) return false;
  const names =
    process.platform === "win32" ? [cmd, `${cmd}.exe`, `${cmd}.cmd`, `${cmd}.bat`] : [cmd];
  for (const dir of pathEnv.split(path.delimiter)) {
    if (!dir) continue;
    for (const name of names) {
      try {
        await fs.stat(path.join(dir, name));
        return true;
      } catch {
        // not in this dir — keep looking
      }
    }
  }
  return false;
}

/**
 * Recursively extract all `command` strings from a Claude/Cursor hooks value.
 *
 * Claude settings.json hook events have this shape:
 *   hooks.Stop = [ { matcher: string, hooks: [ { type: "command", command: string } ] } ]
 *
 * Cursor hooks.json stop entries have this shape:
 *   stop = [ { command: string } ]
 *
 * This walks the structure recursively so both formats are handled without
 * needing a per-runtime parser.
 */
function extractCommands(value: unknown): string[] {
  if (!value) return [];
  if (typeof value === "string") return [value];
  if (Array.isArray(value)) {
    const cmds: string[] = [];
    for (const item of value) cmds.push(...extractCommands(item));
    return cmds;
  }
  if (typeof value === "object") {
    const obj = value as Record<string, unknown>;
    const cmds: string[] = [];
    // If this object has a `command` string field, it's a hook entry.
    if (typeof obj.command === "string") cmds.push(obj.command);
    // Recurse into `hooks` sub-array (Claude Code's two-level nesting).
    if (obj.hooks) cmds.push(...extractCommands(obj.hooks));
    return cmds;
  }
  return [];
}

/** Extract all hook command strings from a hooks event value (array or object). */
function flattenHookCommands(hooksValue: unknown): string[] {
  return extractCommands(hooksValue);
}

// ─── Core gather ────────────────────────────────────────────────────────────

/**
 * Collect the full {@link DoctorReport}. Never throws — errors are surfaced as
 * failing checks with actionable fix commands.
 */
export async function gatherDoctor(opts: DoctorOptions = {}): Promise<DoctorReport> {
  const checks: DoctorCheck[] = [];
  const home = resolveHomeDir(opts);

  // ── 1. Paired? ─────────────────────────────────────────────────────────
  let pairedOk = false;
  let pairedDetail = "not paired";
  try {
    const creds = await readCredentials({ home: opts.home });
    if (creds) {
      pairedOk = true;
      pairedDetail = `paired as ${creds.user_id} (${creds.label})`;
    }
  } catch {
    pairedDetail = "credentials file unreadable";
  }
  checks.push({
    key: "paired",
    label: "Paired?",
    ok: pairedOk,
    detail: pairedDetail,
    fixCmd: pairedOk ? undefined : "gocode-notify login",
  });

  // ── 2. Server reachable? ───────────────────────────────────────────────
  const serverUrl = await resolveServerUrl(opts.serverFlag, { home: opts.home });
  const probe = await probeServer(serverUrl, {
    fetchImpl: opts.fetchImpl,
    timeoutMs: opts.timeoutMs ?? DEFAULT_PROBE_TIMEOUT_MS,
  });
  checks.push({
    key: "server",
    label: "Server reachable?",
    ok: probe.reachable,
    detail: `${serverUrl} (${probe.detail})`,
    fixCmd: probe.reachable
      ? undefined
      : "# Check your network or run: gocode-notify login --server <url>",
  });

  // ── 3a. Claude Code Stop hook ──────────────────────────────────────────
  const claudeSettingsPath = path.join(home, ".claude", "settings.json");
  const claudeSettings = await readJsonFile(claudeSettingsPath);
  const claudeHooks =
    claudeSettings &&
    typeof claudeSettings === "object" &&
    "hooks" in (claudeSettings as object)
      ? (claudeSettings as Record<string, unknown>).hooks
      : null;
  const claudeStopCommands = flattenHookCommands(
    claudeHooks &&
      typeof claudeHooks === "object" &&
      "Stop" in (claudeHooks as object)
      ? (claudeHooks as Record<string, unknown>).Stop
      : null,
  );
  const claudeStopInstalled = claudeStopCommands.some((c) =>
    isNotifyHookCommand(c, CLAUDE_HOOK_SOURCE_TOKEN),
  );

  checks.push({
    key: "hook:claude-stop",
    label: "Claude Code Stop hook installed?",
    ok: claudeStopInstalled,
    detail: claudeStopInstalled
      ? `found in ${claudeSettingsPath}`
      : claudeHooks === null
        ? "~/.claude/settings.json not found or no hooks"
        : "hook not found",
    fixCmd: claudeStopInstalled ? undefined : "gocode-notify setup",
  });

  // ── 3b. Claude Code Notification hook ──────────────────────────────────
  const claudeNotifyCommands = flattenHookCommands(
    claudeHooks &&
      typeof claudeHooks === "object" &&
      "Notification" in (claudeHooks as object)
      ? (claudeHooks as Record<string, unknown>).Notification
      : null,
  );
  const claudeNotifyInstalled = claudeNotifyCommands.some((c) =>
    isNotifyHookCommand(c, CLAUDE_HOOK_SOURCE_TOKEN),
  );

  checks.push({
    key: "hook:claude-notification",
    label: "Claude Code Notification hook installed?",
    ok: claudeNotifyInstalled,
    detail: claudeNotifyInstalled
      ? `found in ${claudeSettingsPath}`
      : "hook not found",
    fixCmd: claudeNotifyInstalled ? undefined : "gocode-notify setup",
  });

  // ── 3c. Cursor stop hook ───────────────────────────────────────────────
  const cursorHooksPath = path.join(home, ".cursor", "hooks.json");
  const cursorHooks = await readJsonFile(cursorHooksPath);
  // Cursor's hooks.json nests the events under a top-level `hooks` key:
  //   { "version": 1, "hooks": { "stop": [ { "command": ... } ] } }
  // Older/loose configs put `stop` at the top level. Scan `stop` from BOTH
  // locations (combining their commands) so the doctor doesn't false-negative
  // on the real nested schema — that bug made it report "hook not found" even
  // when the hook was correctly installed (2026-06-20) — AND so a mixed config
  // carrying a top-level `stop` is still detected even when a nested `hooks`
  // object exists for other events.
  const cursorRoot =
    cursorHooks && typeof cursorHooks === "object"
      ? (cursorHooks as Record<string, unknown>)
      : null;
  const cursorNestedHooks =
    cursorRoot &&
    "hooks" in cursorRoot &&
    cursorRoot.hooks &&
    typeof cursorRoot.hooks === "object"
      ? (cursorRoot.hooks as Record<string, unknown>)
      : null;
  const cursorStopEntries = [
    // Nested `hooks.stop` (current Cursor schema).
    ...(cursorNestedHooks && "stop" in cursorNestedHooks
      ? flattenHookCommands(cursorNestedHooks.stop)
      : []),
    // Top-level `stop` (older/loose schema).
    ...(cursorRoot && "stop" in cursorRoot
      ? flattenHookCommands(cursorRoot.stop)
      : []),
  ];
  const cursorStopInstalled = cursorStopEntries.some((c) =>
    isNotifyHookCommand(c, CURSOR_HOOK_TOKEN),
  );

  checks.push({
    key: "hook:cursor-stop",
    label: "Cursor stop hook installed?",
    ok: cursorStopInstalled,
    detail: cursorStopInstalled
      ? `found in ${cursorHooksPath}`
      : cursorHooks === null
        ? "~/.cursor/hooks.json not found"
        : "hook not found",
    fixCmd: cursorStopInstalled ? undefined : "gocode-notify setup",
  });

  // ── 4. gocode-notify on PATH? ──────────────────────────────────────────
  const pathEnv = opts.pathEnv ?? process.env.PATH;
  const onPath = await commandOnPath("gocode-notify", pathEnv);
  checks.push({
    key: "path",
    label: "gocode-notify on PATH (non-login shells)?",
    ok: onPath,
    detail: onPath
      ? "gocode-notify is resolvable"
      : "not found on PATH — hooks may fail in non-login shells",
    fixCmd: onPath
      ? undefined
      : "# Add npm global bin to PATH, e.g.:\n  echo 'export PATH=\"$(npm root -g)/../.bin:$PATH\"' >> ~/.bashrc",
  });

  return { checks };
}

// ─── Formatting ─────────────────────────────────────────────────────────────

function mark(ok: boolean): string {
  return ok ? "✓" : "✗";
}

// UNPAIRED_WARNING is defined in status.ts and re-exported above (T-COV1).

/**
 * Render a {@link DoctorReport} as human-readable lines. Each failing check
 * includes the exact fix command. Always friendly — never emits an error tone
 * for passing checks.
 */
export function formatDoctor(report: DoctorReport): string[] {
  const lines: string[] = ["gocode-notify doctor", ""];

  for (const check of report.checks) {
    lines.push(`${mark(check.ok)} ${check.label}`);
    lines.push(`    ${check.detail}`);
    if (!check.ok && check.fixCmd) {
      lines.push(`    Fix: ${check.fixCmd}`);
    }
    lines.push("");
  }

  // Surface the unpaired warning loudly (T-COV1 requirement: "surface ⚠️ loop
  // completion pushes will NOT reach your phone" when not paired).
  const pairedCheck = report.checks.find((c) => c.key === "paired");
  if (pairedCheck && !pairedCheck.ok) {
    lines.push(UNPAIRED_WARNING);
    lines.push("");
  }

  const allOk = report.checks.every((c) => c.ok);
  lines.push(allOk ? "All checks passed." : "Some checks failed — see fix commands above.");

  return lines;
}
