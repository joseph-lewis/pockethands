// OpenCode config writer (PRD §0 Phase 0, T-OC1) — the installer's per-runtime
// writer for OpenCode, at parity with `claude.ts` / `cursor.ts`. It does two
// things, all idempotently and without clobbering the user's existing config:
//
//   1. MERGE our MCP server entry into `opencode.json`'s `mcp` map, using
//      OpenCode's shape (DIFFERENT from Claude/Cursor):
//        "gocode-notify": { "type": "local",
//                           "command": ["npx","-y","@trygocode/notify","mcp"],
//                           "enabled": true }
//      `command` is a single ARRAY (binary + args), plus `type` + `enabled`.
//   2. WRITE an event plugin to `<config-dir>/plugin/gocode-notify.js` that
//      subscribes to TWO event classes:
//        a) END-OF-TURN — `session.idle` (legacy) + `session.status` (modern),
//           the OpenCode equivalent of Cursor `stop` / Claude `Stop`. Fires the
//           SHARED `on-stop` dispatcher → a `finished` ping.
//        b) QUESTION — `permission.asked` (the "asking now" edge), the OpenCode
//           equivalent of Claude's `Notification` hook. Fires a plain
//           `awaiting_input` ping ("Agent needs you") so a real question shows as
//           a QUESTION, not a misleading `finished`. (Cursor has NO such event;
//           OpenCode genuinely exposes it via permission events. We do NOT listen
//           to permission.updated/replied — those also fire after the user
//           answers and would re-ping a resolved question.)
//      Each child is detached + unref'd and errors are swallowed (`|| true`), so a
//      notification/push failure can never block the session.
//
// The on-demand rule/skill (Claude SKILL.md / Cursor rule) is SKIPPED for
// OpenCode: OpenCode has no auto-loaded standalone per-file rule mechanism (the
// equivalent is the shared `AGENTS.md`, which we must NOT clobber), so per the
// T-OC1 spec ("write the on-demand rule/skill if OpenCode supports one, else skip
// gracefully") we skip it. The anti-double-ping invariant is still upheld because
// the `session.idle` plugin owns the single automatic ping.
//
// MERGE, never clobber: the user's own `mcp` servers + top-level `opencode.json`
// keys are preserved. Re-running converges (idempotent) — our `mcp` entry is
// replaced in place (not duplicated) and the plugin file is rewritten
// byte-identically. `uninstallOpenCodeConfig` removes EXACTLY our `mcp` entry +
// our plugin file and nothing else (PRD §A8, the uninstall test).
//
// Our entries are identified by stable markers (the plugin contains both
// `gocode-notify` and `--source opencode`) so idempotency and surgical uninstall
// work even across version bumps to the exact command string.
//
// Zero runtime deps — Node built-ins only, matching the package's zero-dep rule.
import { promises as fs } from "node:fs";
import path from "node:path";
import { resolveHome, type PathOpts } from "./creds.js";
import type { RuntimeStatus } from "./detect.js";
import type { ConfigWriteResult } from "./setup.js";
import type { UninstallResult } from "./claude.js";

/** Display name of the runtime this writer handles (matches the detector). */
export const OPENCODE_RUNTIME_NAME = "OpenCode";

/** MCP server key written into `opencode.json` `mcp`. */
export const MCP_SERVER_NAME = "gocode-notify";

/**
 * Home-relative OpenCode config dirs, in the detector's priority order. The
 * writer resolves to whichever the detector found (or the primary one when
 * creating fresh). Kept in lockstep with `detect.ts`'s OpenCode `detectDirs`.
 */
export const OPENCODE_DETECT_DIRS = [".config/opencode", ".opencode"] as const;

/** Basename of the OpenCode config file we merge into (NOT `mcp.json`). */
export const OPENCODE_CONFIG_BASENAME = "opencode.json";

/**
 * The MCP server entry we register (PRD §0). OpenCode's shape differs from
 * Claude/Cursor: `command` is a single ARRAY (binary + args) and there are
 * `type` + `enabled` fields.
 */
export const OPENCODE_MCP_ENTRY = {
  type: "local",
  command: ["npx", "-y", "@trygocode/notify", "mcp"],
  enabled: true,
} as const;

/**
 * The shell command the `session.idle` plugin shells out to (PRD §0). Calls the
 * shared `on-stop` DISPATCHER (NOT `send` directly): on-stop resolves settings
 * and either runs the auto-push flow (which sends its own notification) or fires
 * the plain `finished` ping — exactly one notification per idle, in lockstep with
 * Claude/Cursor. Ends in `|| true` so a failure can never block the session, and
 * carries a `--dedupe-key` so overlapping triggers coalesce server-side.
 */
// `@latest` is REQUIRED: bare `npx -y @trygocode/notify` caches the first
// resolved version forever and never auto-updates (npm/cli#6664). Pinning
// `@latest` makes the hook always fetch the newest publish so users self-update.
export const OPENCODE_STOP_COMMAND =
  "npx -y @trygocode/notify@latest on-stop --source opencode --dedupe-key opencode-idle || true";

/**
 * The shell command the plugin fires when OpenCode raises a PERMISSION request —
 * the OpenCode equivalent of "the agent needs the user" (Claude's `Notification`
 * hook / the Cursor AskQuestion hook). Unlike Cursor, OpenCode genuinely exposes
 * this signal: the `permission.asked` event fires the instant the agent pauses to
 * ask the user to approve/answer something. We map it to a plain `awaiting_input`
 * ping ("Agent needs you") — the SAME kind Claude Code fires — so a real question
 * surfaces as a QUESTION notification, not a misleading `finished`. (We listen to
 * `permission.asked` ONLY, never `permission.updated`/`permission.replied`, which
 * also fire AFTER the user answers and would re-ping a resolved question.)
 *
 * Ends in `|| true` so a failed push can never block the session; carries a
 * distinct `--dedupe-key` so it coalesces with itself but not with the idle ping.
 */
export const OPENCODE_ASK_COMMAND =
  'npx -y @trygocode/notify@latest send --kind awaiting_input --source opencode --title "Agent needs you" --dedupe-key opencode-permission || true';

/**
 * Substrings that together identify our plugin file as OURS. Used to keep
 * uninstall surgical: we only delete the plugin file when BOTH markers are
 * present, so a user-authored file that happens to share the name is never
 * removed. Present in {@link OPENCODE_PLUGIN_CONTENT}.
 */
const PLUGIN_MARKERS = ["gocode-notify", "--source opencode"] as const;

/**
 * Best-effort predicate: does an OpenCode `session.status` payload's `status`
 * value mean "the agent finished this turn"?
 *
 * The `status` value has shifted shape across OpenCode versions — a bare string
 * (`"idle"`) and an object (`{ type | state | status: "idle" }`). We normalise
 * to a lowercase string and treat any idle/done/complete/finish word as
 * end-of-turn, while explicitly REJECTING busy/working/running/active/stream/
 * pending states so we never ping mid-turn.
 *
 * Exported so the generated plugin's behaviour is unit-testable in isolation
 * (the plugin body inlines the identical logic — keep the two in lockstep; the
 * `opencode.test.ts` "statusIsIdle parity" test guards against drift).
 */
export function opencodeStatusIsIdle(status: unknown): boolean {
  if (status == null) return false;
  const raw =
    typeof status === "string"
      ? status
      : isRecord(status)
        ? (status.type ?? status.state ?? status.status ?? "")
        : "";
  const s = String(raw).toLowerCase();
  if (!s) return false;
  if (
    s.includes("busy") ||
    s.includes("work") ||
    s.includes("run") ||
    s.includes("active") ||
    s.includes("stream") ||
    s.includes("pending")
  ) {
    return false;
  }
  return (
    s.includes("idle") ||
    s.includes("done") ||
    s.includes("complete") ||
    s.includes("finish")
  );
}

/**
 * The end-of-turn plugin written to `<config-dir>/plugin/gocode-notify.js`.
 *
 * An OpenCode plugin exports an async factory returning `{ event }`; we fire the
 * shared `on-stop` dispatcher fire-and-forget when a session finishes a turn.
 *
 * IMPORTANT — why we listen to TWO events:
 *   - `session.idle` is the original "turn finished" signal, but as of recent
 *     OpenCode builds (≥ ~1.14) it is **deprecated** and no longer reliably
 *     emitted in the GUI (upstream moved to `session.status`). Riding it alone
 *     meant "Cursor pings me, OpenCode doesn't".
 *   - `session.status` (payload `{ sessionID, status }`) is the modern signal.
 *     It fires on EVERY status change, so we only treat it as end-of-turn when
 *     the status is the idle/finished state (best-effort shape detection — the
 *     `status` value has been a string and an object across versions).
 *
 * We subscribe to BOTH so the plugin works on old AND new OpenCode. A small
 * per-session debounce (DEDUPE_MS) coalesces the idle+status pair for the same
 * turn so we never spawn `on-stop` twice; the server's `--dedupe-key` is the
 * second line of defence. The child is detached + unref'd with stdio ignored so
 * it NEVER blocks the session, and any spawn error is swallowed (belt-and-braces
 * with the command's own `|| true`).
 */
export const OPENCODE_PLUGIN_CONTENT = `// gocode-notify — OpenCode end-of-turn plugin (auto-generated by @trygocode/notify).
// Fires exactly one fire-and-forget phone notification when an OpenCode session
// finishes a turn (the OpenCode equivalent of Claude \`Stop\` / Cursor \`stop\`) by
// shelling out to the shared gocode-notify \`on-stop\` dispatcher. It NEVER blocks
// the session: the child is detached + unref'd, stdio ignored, errors swallowed.
//
// Listens to BOTH \`session.idle\` (legacy, deprecated in newer OpenCode) and
// \`session.status\` (modern end-of-turn signal). A per-session debounce stops the
// two from double-firing for the same turn. See tools/gocode-notify/src/opencode.ts.
//
// Stable markers (do not edit): gocode-notify --source opencode
// Managed by @trygocode/notify — \`npx @trygocode/notify uninstall\` removes this file.
import { spawn } from "node:child_process";

// Per-session last-fire timestamps so idle+status for the SAME turn coalesce.
const lastFiredAt = new Map();
const DEDUPE_MS = 4000;
// Separate per-session debounce for permission/question events so a rapid burst
// of permission.asked events for one prompt coalesces into a single ping, while
// staying INDEPENDENT of the end-of-turn debounce (a question must not be
// suppressed by a recent finished ping — different event class).
const lastAskedAt = new Map();

function fire(command) {
  try {
    const child = spawn(command, { shell: true, detached: true, stdio: "ignore" });
    child.unref();
  } catch {
    // never block the session on a notification failure
  }
}

// Best-effort: does this \`session.status\` payload mean "the agent finished"?
// The status value has been a bare string ("idle") and an object ({type|state|
// status: "idle"}) across OpenCode versions; treat any of those idle-ish shapes
// as end-of-turn, and explicitly IGNORE busy/working/running states.
function statusIsIdle(status) {
  if (status == null) return false;
  const s = (typeof status === "string"
    ? status
    : (status.type ?? status.state ?? status.status ?? "")
  ).toString().toLowerCase();
  if (!s) return false;
  if (s.includes("busy") || s.includes("work") || s.includes("run") ||
      s.includes("active") || s.includes("stream") || s.includes("pending")) {
    return false;
  }
  return s.includes("idle") || s.includes("done") ||
         s.includes("complete") || s.includes("finish");
}

function maybeFire(sessionID) {
  const key = sessionID || "_";
  const now = Date.now();
  const prev = lastFiredAt.get(key) ?? 0;
  if (now - prev < DEDUPE_MS) return; // coalesce idle+status for one turn
  lastFiredAt.set(key, now);
  fire(${JSON.stringify(OPENCODE_STOP_COMMAND)});
}

// The agent paused to ask the user (permission.asked). Fire an "Agent needs
// you" question ping. Debounced separately from the end-of-turn ping so a burst
// of asks for one prompt coalesces into one.
function maybeAsk(sessionID) {
  const key = sessionID || "_";
  const now = Date.now();
  const prev = lastAskedAt.get(key) ?? 0;
  if (now - prev < DEDUPE_MS) return;
  lastAskedAt.set(key, now);
  fire(${JSON.stringify(OPENCODE_ASK_COMMAND)});
}

export const GocodeNotify = async () => ({
  event: async ({ event }) => {
    if (!event) return;
    const props = event.properties ?? {};
    // QUESTION signal — the agent is waiting on the user (OpenCode's real
    // "needs you" event; Cursor has no equivalent). Fired BEFORE the idle/status
    // checks so a permission request is never misread as a plain end-of-turn.
    //
    // We listen ONLY to \`permission.asked\` — the moment the agent RAISES a
    // request. We deliberately do NOT listen to \`permission.updated\` /
    // \`permission.replied\`: those are state transitions that ALSO fire AFTER the
    // user answers, which would re-emit "Agent needs you" once the question is
    // already resolved — exactly the false-notification class this fix exists to
    // avoid. \`permission.asked\` is the unambiguous "asking now" edge.
    if (event.type === "permission.asked") {
      maybeAsk(props.sessionID);
      return;
    }
    if (event.type === "session.idle") {
      maybeFire(props.sessionID);
      return;
    }
    if (event.type === "session.status") {
      if (statusIsIdle(props.status)) maybeFire(props.sessionID);
      return;
    }
  },
});
`;

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function errMessage(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

/**
 * Resolve the OpenCode config directory. Prefers the dir the detector already
 * settled on (`runtime.configPath`'s parent) so the writer and detector agree;
 * otherwise probes {@link OPENCODE_DETECT_DIRS} under HOME, falling back to the
 * primary dir when neither exists (fresh install). Never throws.
 */
export async function resolveOpenCodeDir(
  runtime?: RuntimeStatus,
  opts?: PathOpts,
): Promise<string> {
  if (runtime?.configPath) return path.dirname(runtime.configPath);
  const home = resolveHome(opts);
  for (const rel of OPENCODE_DETECT_DIRS) {
    const dir = path.join(home, rel);
    try {
      await fs.stat(dir);
      return dir;
    } catch {
      // keep probing
    }
  }
  return path.join(home, OPENCODE_DETECT_DIRS[0]);
}

/** Absolute path to OpenCode's `opencode.json` for the resolved config dir. */
export async function opencodeConfigPath(
  runtime?: RuntimeStatus,
  opts?: PathOpts,
): Promise<string> {
  return path.join(await resolveOpenCodeDir(runtime, opts), OPENCODE_CONFIG_BASENAME);
}

/** Absolute path to the OpenCode plugin directory (canonical singular `plugin/`). */
export async function opencodePluginDir(
  runtime?: RuntimeStatus,
  opts?: PathOpts,
): Promise<string> {
  return path.join(await resolveOpenCodeDir(runtime, opts), "plugin");
}

/** Absolute path to our `session.idle` plugin file. */
export async function opencodePluginPath(
  runtime?: RuntimeStatus,
  opts?: PathOpts,
): Promise<string> {
  return path.join(await opencodePluginDir(runtime, opts), "gocode-notify.js");
}

/**
 * Read a JSON object from `file`. Returns null when the file does not exist.
 * Throws when it exists but is not a JSON object — so we never silently clobber
 * a file we failed to parse (the caller surfaces it as a write failure).
 */
async function readJsonObject(file: string): Promise<Record<string, unknown> | null> {
  let raw: string;
  try {
    raw = await fs.readFile(file, "utf8");
  } catch (err) {
    if ((err as NodeJS.ErrnoException).code === "ENOENT") return null;
    throw err;
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    throw new Error(`gocode-notify: ${file} contains invalid JSON`);
  }
  if (!isRecord(parsed)) {
    throw new Error(`gocode-notify: ${file} is not a JSON object`);
  }
  return parsed;
}

/** Write a JSON object with 2-space indent + trailing newline (matches creds). */
async function writeJsonFile(file: string, value: unknown): Promise<void> {
  await fs.mkdir(path.dirname(file), { recursive: true });
  await fs.writeFile(file, JSON.stringify(value, null, 2) + "\n");
}

/**
 * Merge our MCP server entry into `config.mcp`, preserving the user's other
 * `mcp` servers and top-level keys. Replaces OUR entry in place (idempotent).
 * Mutates `config` in place. A fresh copy of the entry is written each time so
 * the constant is never aliased into the user's config.
 */
function mergeMcp(config: Record<string, unknown>): void {
  const mcp = isRecord(config.mcp) ? config.mcp : {};
  mcp[MCP_SERVER_NAME] = {
    type: OPENCODE_MCP_ENTRY.type,
    command: [...OPENCODE_MCP_ENTRY.command],
    enabled: OPENCODE_MCP_ENTRY.enabled,
  };
  config.mcp = mcp;
}

/** True when a plugin file's content is one we wrote (BOTH markers present). */
function isOurPlugin(content: string): boolean {
  return PLUGIN_MARKERS.every((m) => content.includes(m));
}

/**
 * Install OpenCode config (PRD §0): merge the MCP entry into `opencode.json` and
 * write the `session.idle` plugin. A {@link RuntimeConfigWriter}-shaped function —
 * never throws; returns a {@link ConfigWriteResult}. Idempotent: re-running
 * converges without duplicating our entries.
 */
export async function writeOpenCodeConfig(
  runtime?: RuntimeStatus,
  opts?: PathOpts,
): Promise<ConfigWriteResult> {
  const name = runtime?.name ?? OPENCODE_RUNTIME_NAME;
  // Track paths as they land so a mid-way failure reports what WAS actually
  // written rather than claiming nothing changed.
  const written: string[] = [];
  try {
    const dir = await resolveOpenCodeDir(runtime, opts);
    await fs.mkdir(dir, { recursive: true });

    const configFile = path.join(dir, OPENCODE_CONFIG_BASENAME);
    const config = (await readJsonObject(configFile)) ?? {};
    mergeMcp(config);
    await writeJsonFile(configFile, config);
    written.push(configFile);

    const pluginDir = path.join(dir, "plugin");
    await fs.mkdir(pluginDir, { recursive: true });
    const pluginFile = path.join(pluginDir, "gocode-notify.js");
    await fs.writeFile(pluginFile, OPENCODE_PLUGIN_CONTENT);
    written.push(pluginFile);

    return {
      runtime: name,
      written,
      skipped: false,
      detail: "merged mcp.gocode-notify entry; wrote end-of-turn + permission(question) plugin (rule skipped — OpenCode has no standalone rule file)",
    };
  } catch (err) {
    return {
      runtime: name,
      written,
      skipped: false,
      failed: true,
      detail: `OpenCode config write failed: ${errMessage(err)}`,
    };
  }
}

/**
 * Remove EXACTLY the entries this writer added (PRD §A8): our `mcp` entry and our
 * plugin file. The user's own `mcp` servers, top-level `opencode.json` keys, and
 * other plugins are preserved untouched. The plugin file is only deleted when it
 * carries OUR markers, so a user file sharing the name is never removed.
 * Idempotent — a second run (or a run when nothing was installed) is a clean
 * no-op. Never throws.
 */
export async function uninstallOpenCodeConfig(opts?: PathOpts): Promise<UninstallResult> {
  const removed: string[] = [];
  try {
    const dir = await resolveOpenCodeDir(undefined, opts);

    // opencode.json — remove our mcp entry only.
    const configFile = path.join(dir, OPENCODE_CONFIG_BASENAME);
    const config = await readJsonObject(configFile);
    if (config && isRecord(config.mcp) && MCP_SERVER_NAME in config.mcp) {
      delete config.mcp[MCP_SERVER_NAME];
      if (Object.keys(config.mcp).length === 0) delete config.mcp;
      await writeJsonFile(configFile, config);
      removed.push(configFile);
    }

    // plugin/gocode-notify.js — remove only OUR plugin file (marker-checked).
    const pluginFile = path.join(dir, "plugin", "gocode-notify.js");
    let pluginContent: string | null = null;
    try {
      pluginContent = await fs.readFile(pluginFile, "utf8");
    } catch (err) {
      // Only ENOENT means "not installed". A permission/IO error must surface as
      // a failure, not be silently reported as a clean uninstall.
      if ((err as NodeJS.ErrnoException).code !== "ENOENT") throw err;
      pluginContent = null;
    }
    if (pluginContent !== null && isOurPlugin(pluginContent)) {
      await fs.rm(pluginFile, { force: true });
      removed.push(pluginFile);
    }

    return {
      removed,
      detail:
        removed.length > 0
          ? `removed gocode-notify entries (${removed.length} path${removed.length === 1 ? "" : "s"})`
          : "no gocode-notify entries found",
    };
  } catch (err) {
    return { removed, failed: true, detail: `OpenCode uninstall failed: ${errMessage(err)}` };
  }
}
