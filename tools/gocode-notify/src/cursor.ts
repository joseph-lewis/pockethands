// Cursor config writer (PRD §5.4, §5.5) — the installer's per-runtime writer for
// Cursor. It does three things, all idempotently and without clobbering the
// user's existing config:
//
//   1. MERGE two fire-and-forget hooks into `~/.cursor/hooks.json`:
//        stop                       → "finished"       (the agent completed a turn)
//        postToolUse(AskQuestion)   → "awaiting_input" (the agent asked a question)
//      The commands shell out to `gocode-notify … || true` so a failed push
//      NEVER blocks the agent's turn (PRD §4.4, §5.4). The file's `version` is
//      preserved (or set to 1 when creating it fresh). The postToolUse question
//      hook is DORMANT until Cursor fixes their AskQuestion tool-hook-skip bug
//      (forum 152230/161836) — installing it now means it auto-activates with no
//      new install once upstream lands. See CURSOR_ASK_QUESTION_COMMAND.
//   2. MERGE an `mcpServers` entry into `~/.cursor/mcp.json` pointing at
//      `npx -y @trygocode/notify mcp`.
//   3. WRITE the on-demand rule to `~/.cursor/rules/gocode-notify.md` (the
//      anti-double-ping rule, PRD §5.5, `alwaysApply: false`).
//
// MERGE, never clobber: the user's own hooks / MCP servers / top-level keys are
// preserved. Re-running converges (idempotent) — our stop entry and MCP entry
// are replaced in place, not duplicated. `uninstallCursorConfig` removes EXACTLY
// our entries and nothing else (PRD §11, the uninstall test).
//
// Our entries are identified by a stable marker (the command contains both
// `gocode-notify` and `--source cursor`) so idempotency and uninstall work even
// across version bumps to the exact command string.
//
// Zero runtime deps — Node built-ins only, matching the package's zero-dep rule.
import { promises as fs } from "node:fs";
import path from "node:path";
import { resolveHome, type PathOpts } from "./creds.js";
import type { RuntimeStatus } from "./detect.js";
import type { ConfigWriteResult } from "./setup.js";
import type { UninstallResult } from "./claude.js";
import {
  buildRuleContent,
  CURSOR_FRONTMATTER,
  CURSOR_HOOK_DESCRIPTION,
} from "./rule-content.js";

/** Display name of the runtime this writer handles (matches the detector). */
export const CURSOR_RUNTIME_NAME = "Cursor";

/** MCP server key written into `~/.cursor/mcp.json` `mcpServers`. */
export const MCP_SERVER_NAME = "gocode-notify";

/** The MCP server entry we register (PRD §4.3, §5.4 invocation form). */
export const MCP_SERVER_ENTRY = {
  command: "npx",
  args: ["-y", "@trygocode/notify", "mcp"],
} as const;

/**
 * The Cursor `stop` hook command (PRD §2.2, §5.4). Calls the `on-stop`
 * DISPATCHER (not `send` directly): on-stop resolves settings and either runs
 * the auto-push flow (which sends its own notification) or fires the plain
 * `finished` ping — exactly one notification per turn. Ends in `|| true` so a
 * notification/push failure can never block the agent's turn, and carries a
 * `--dedupe-key` so overlapping triggers (e.g. Cursor `stop` + Claude `Stop`)
 * coalesce server-side.
 *
 * The pre-T-C6 form was `gocode-notify send --kind finished --source cursor …`;
 * both old and new commands contain the {@link HOOK_MARKERS} tokens, so an old
 * install still upgrades idempotently and uninstalls cleanly (PRD §2.2).
 */
// `@latest` is REQUIRED, not cosmetic: bare `npx -y @trygocode/notify` caches the
// first-resolved version FOREVER and never picks up a newer publish (documented
// npx behaviour — npm/cli#6664; the whole `clear-npx-cache` package exists for
// this). Without `@latest`, a user who installed an old version would keep
// running it after we ship a fix, with no way to update short of wiping
// ~/.npm/_npx by hand. Pinning `@latest` forces npx to resolve the newest
// version on every turn, so users self-update seamlessly. (Matchers below key on
// the `@trygocode/notify` substring, which `@latest` preserves.)
export const CURSOR_STOP_COMMAND =
  "npx -y @trygocode/notify@latest on-stop --source cursor --dedupe-key cursor-stop || true";

/**
 * The Cursor `postToolUse` question hook (T-CUR3) — the ONLY available signal for
 * "the Cursor agent asked the user a question and is now waiting." It fires a
 * plain `awaiting_input` ping ("Agent needs you"), the SAME kind Claude Code's
 * dedicated `Notification` hook fires, so a real question surfaces as a QUESTION
 * notification on the phone/desktop instead of a misleading `finished`.
 *
 * ⚠️ DORMANT-BY-NECESSITY (2026-06-18): Cursor has a CONFIRMED-OPEN upstream bug
 * where the `AskQuestion` / `AskUserQuestion` tool fires ZERO hooks — `preToolUse`
 * and `postToolUse` are documented to fire "for all tools" but are skipped for
 * this one tool specifically (Cursor staff confirmed, no workaround; forum
 * threads 152230 + 161836). So today this hook will simply never fire, and the
 * `stop`-hook `finished` fallback remains the user's notification. The moment
 * Cursor ships their fix this hook AUTO-ACTIVATES with NO new install — every
 * user already running `@trygocode/notify@latest` gets correct question
 * detection for free. We install it now so we're ahead of the fix.
 *
 * Cursor question detection has no other path: Cursor exposes NO `Notification`
 * event (docs: `Notification | - | No`), and the `stop` hook's
 * `status: completed|aborted|error` cannot distinguish "asked a question" from
 * "finished the work." This dormant tool hook is the best available approximation
 * and becomes a real signal once upstream lands.
 *
 * Ends in `|| true` so a failed push NEVER blocks the turn; carries a distinct
 * `--dedupe-key` so it coalesces with itself but not with the `stop` ping.
 */
export const CURSOR_ASK_QUESTION_COMMAND =
  'npx -y @trygocode/notify@latest send --kind awaiting_input --source cursor --title "Agent needs you" --dedupe-key cursor-ask-question || true';

/**
 * Tool names that mean "the agent is asking the user a question." Used as the
 * `postToolUse` matcher (a regex alternation). Cursor maps Claude Code tool
 * names to Cursor names, and the question tool has shipped under several names
 * across versions/runtimes (`AskQuestion` in the IDE, `AskUserQuestion` in some
 * builds, `ask_question` in the CLI). We match ALL of them so the hook works the
 * instant Cursor wires any of them to `postToolUse`.
 */
export const CURSOR_ASK_QUESTION_TOOLS = [
  "AskQuestion",
  "AskUserQuestion",
  "ask_question",
] as const;

/** The `matcher` regex string written into the `postToolUse` entry. */
export const CURSOR_ASK_QUESTION_MATCHER = `^(${CURSOR_ASK_QUESTION_TOOLS.join("|")})$`;

/**
 * Substrings that together identify a `stop` hook entry as OURS. Used for
 * idempotent merge (replace, don't duplicate) and for surgical uninstall (remove
 * exactly ours). A command must contain BOTH to be considered ours. These tokens
 * are present in BOTH the legacy `send --source cursor` command and the new
 * `on-stop --source cursor` command, so they match old AND new installs (§2.2).
 */
// Match OUR cursor stop hook across ALL historical command forms so upgrades
// replace (never duplicate) and uninstall stays surgical. The `--source cursor`
// token is the stable discriminator; the first token matches whichever invocation
// style produced the entry: the current `npx -y @trygocode/notify …`, the
// published-0.1.2 `npx … notify send …`, or the legacy bare `gocode-notify …`.
// A command is ours if it has `--source cursor` AND any of these name tokens.
const HOOK_NAME_TOKENS = ["@trygocode/notify", "gocode-notify", "notify send"] as const;
const HOOK_SOURCE_TOKEN = "--source cursor";

/**
 * The on-demand rule written to `~/.cursor/rules/gocode-notify.md` (PRD §5.5).
 * The crucial content is the anti-double-ping rule: the automatic pings are
 * owned by the Cursor `stop` hook, so the agent must only call the MCP tool when
 * the user EXPLICITLY asks. `alwaysApply: false` + a trigger-y description so
 * Cursor surfaces it on "notify me / ping me / let me know when". Built from the
 * shared {@link buildRuleContent} so the body stays in lockstep with the Claude
 * Code skill.
 */
export const RULE_CONTENT = buildRuleContent({
  frontmatter: CURSOR_FRONTMATTER,
  hookDescription: CURSOR_HOOK_DESCRIPTION,
});

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function errMessage(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

/** `~/.cursor/` directory for the given (optional) HOME override. */
function cursorDir(opts?: PathOpts): string {
  return path.join(resolveHome(opts), ".cursor");
}

/** Absolute path to Cursor's `hooks.json`. */
export function cursorHooksPath(opts?: PathOpts): string {
  return path.join(cursorDir(opts), "hooks.json");
}

/** Absolute path to Cursor's `mcp.json`. */
export function cursorMcpPath(opts?: PathOpts): string {
  return path.join(cursorDir(opts), "mcp.json");
}

/** Absolute path to the directory holding Cursor rules. */
export function cursorRulesDir(opts?: PathOpts): string {
  return path.join(cursorDir(opts), "rules");
}

/** Absolute path to our rule file. */
export function cursorRulePath(opts?: PathOpts): string {
  return path.join(cursorRulesDir(opts), "gocode-notify.md");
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

/** True when a command string is one of ours (BOTH a name token AND the source). */
function isOurCommand(cmd: string): boolean {
  return cmd.includes(HOOK_SOURCE_TOKEN) && HOOK_NAME_TOKENS.some((t) => cmd.includes(t));
}

/** True when a single `stop` hook entry (`{ command }`) is one we wrote. */
function isOurStopHook(h: unknown): boolean {
  if (!isRecord(h) || typeof h.command !== "string") return false;
  return isOurCommand(h.command);
}

/**
 * True when a `postToolUse` group (`{ matcher?, hooks: [{ command }] }`) is one
 * we wrote — its `hooks` array contains a command carrying OUR markers. Cursor's
 * tool-hook shape nests commands one level deeper than the flat `stop` array, so
 * we look inside `hooks[].command`.
 */
function isOurToolHookGroup(g: unknown): boolean {
  if (!isRecord(g) || !Array.isArray(g.hooks)) return false;
  return (g.hooks as unknown[]).some(
    (h) => isRecord(h) && typeof h.command === "string" && isOurCommand(h.command),
  );
}

/**
 * Strip OUR groups out of a `postToolUse` array. Returns the cleaned array plus
 * whether anything of ours was removed. Never mutates the input.
 */
function stripOurToolHooks(entries: unknown[]): { entries: unknown[]; removed: boolean } {
  const kept = entries.filter((g) => !isOurToolHookGroup(g));
  return { entries: kept, removed: kept.length !== entries.length };
}

/**
 * Strip OUR entries out of the `stop` array. Returns the cleaned array plus
 * whether anything of ours was removed (so callers can detect a real change).
 * Never mutates the input.
 */
function stripOurStopHooks(entries: unknown[]): { entries: unknown[]; removed: boolean } {
  const kept = entries.filter((h) => !isOurStopHook(h));
  return { entries: kept, removed: kept.length !== entries.length };
}

/**
 * Merge our `stop` hook into the hooks config, preserving the user's own stop
 * entries and `version`. Strips any prior copy of OUR command (idempotent /
 * version-safe) then appends a single fresh entry. Mutates `config` in place.
 * A fresh file gets `version: 1` (PRD §5.4); an existing `version` is preserved.
 */
function mergeStopHook(config: Record<string, unknown>): void {
  if (typeof config.version !== "number") config.version = 1;
  const hooks = isRecord(config.hooks) ? config.hooks : {};
  const existing = Array.isArray(hooks.stop) ? (hooks.stop as unknown[]) : [];
  const preserved = stripOurStopHooks(existing).entries;
  preserved.push({ command: CURSOR_STOP_COMMAND });
  hooks.stop = preserved;
  config.hooks = hooks;
}

/**
 * Merge our `postToolUse` AskQuestion hook into the hooks config (T-CUR3),
 * preserving the user's own `postToolUse` groups. Strips any prior copy of OUR
 * group (idempotent / version-safe) then appends a single fresh group scoped to
 * the question tools via {@link CURSOR_ASK_QUESTION_MATCHER}. Mutates `config` in
 * place. Cursor's tool-hook shape is `{ matcher, hooks: [{ type, command }] }`.
 *
 * This hook is dormant until Cursor fixes the AskQuestion tool-hook-skip bug (see
 * {@link CURSOR_ASK_QUESTION_COMMAND}) — installing it now means it auto-activates
 * with no new install once upstream lands.
 */
function mergeAskQuestionHook(config: Record<string, unknown>): void {
  if (typeof config.version !== "number") config.version = 1;
  const hooks = isRecord(config.hooks) ? config.hooks : {};
  const existing = Array.isArray(hooks.postToolUse) ? (hooks.postToolUse as unknown[]) : [];
  const preserved = stripOurToolHooks(existing).entries;
  preserved.push({
    matcher: CURSOR_ASK_QUESTION_MATCHER,
    hooks: [{ type: "command", command: CURSOR_ASK_QUESTION_COMMAND }],
  });
  hooks.postToolUse = preserved;
  config.hooks = hooks;
}

/** Merge our MCP server entry into `mcp.mcpServers`. Mutates in place. */
function mergeMcp(mcp: Record<string, unknown>): void {
  const servers = isRecord(mcp.mcpServers) ? mcp.mcpServers : {};
  servers[MCP_SERVER_NAME] = { ...MCP_SERVER_ENTRY, args: [...MCP_SERVER_ENTRY.args] };
  mcp.mcpServers = servers;
}

/**
 * Install Cursor config (PRD §5.4): merge the `stop` hook into `hooks.json`,
 * merge the MCP entry into `mcp.json`, and write the rule. A
 * {@link RuntimeConfigWriter} — never throws; returns a {@link ConfigWriteResult}.
 * Idempotent: re-running converges without duplicating our entries.
 */
export async function writeCursorConfig(
  runtime?: RuntimeStatus,
  opts?: PathOpts,
): Promise<ConfigWriteResult> {
  const name = runtime?.name ?? CURSOR_RUNTIME_NAME;
  // Track paths as they land so a mid-way failure reports what WAS actually
  // written rather than claiming nothing changed.
  const written: string[] = [];
  try {
    await fs.mkdir(cursorDir(opts), { recursive: true });

    const hooksPath = cursorHooksPath(opts);
    const hooksConfig = (await readJsonObject(hooksPath)) ?? {};
    mergeStopHook(hooksConfig);
    mergeAskQuestionHook(hooksConfig);
    await writeJsonFile(hooksPath, hooksConfig);
    written.push(hooksPath);

    const mcpPath = cursorMcpPath(opts);
    const mcpConfig = (await readJsonObject(mcpPath)) ?? {};
    mergeMcp(mcpConfig);
    await writeJsonFile(mcpPath, mcpConfig);
    written.push(mcpPath);

    const rulePath = cursorRulePath(opts);
    await fs.mkdir(cursorRulesDir(opts), { recursive: true });
    await fs.writeFile(rulePath, RULE_CONTENT);
    written.push(rulePath);

    return {
      runtime: name,
      written,
      skipped: false,
      detail:
        "merged stop + postToolUse(AskQuestion) hooks + MCP entry; wrote rule. " +
        "NOTE: the AskQuestion question hook is DORMANT — Cursor currently fires no " +
        "hooks for the AskQuestion tool (upstream bug), so question notifications " +
        "fall back to 'finished' until Cursor ships their fix (auto-activates then).",
    };
  } catch (err) {
    return {
      runtime: name,
      written,
      skipped: false,
      failed: true,
      detail: `Cursor config write failed: ${errMessage(err)}`,
    };
  }
}

/**
 * Remove EXACTLY the entries this writer added (PRD §11): our `stop` hook entry,
 * our MCP server entry, and our rule file. The user's own hooks, MCP servers,
 * `version`, and other keys are preserved untouched. Idempotent — a second run
 * (or a run when nothing was installed) is a clean no-op. Never throws.
 */
export async function uninstallCursorConfig(opts?: PathOpts): Promise<UninstallResult> {
  const removed: string[] = [];
  try {
    // hooks.json — strip our stop entry (command-level, preserving the user's).
    const hooksPath = cursorHooksPath(opts);
    const hooksConfig = await readJsonObject(hooksPath);
    if (hooksConfig && isRecord(hooksConfig.hooks)) {
      const hooks = hooksConfig.hooks;
      let changed = false;
      if (Array.isArray(hooks.stop)) {
        const { entries: kept, removed: r } = stripOurStopHooks(hooks.stop as unknown[]);
        if (r) {
          changed = true;
          if (kept.length > 0) hooks.stop = kept;
          else delete hooks.stop;
        }
      }
      if (Array.isArray(hooks.postToolUse)) {
        const { entries: kept, removed: r } = stripOurToolHooks(hooks.postToolUse as unknown[]);
        if (r) {
          changed = true;
          if (kept.length > 0) hooks.postToolUse = kept;
          else delete hooks.postToolUse;
        }
      }
      if (Object.keys(hooks).length === 0) delete hooksConfig.hooks;
      if (changed) {
        await writeJsonFile(hooksPath, hooksConfig);
        removed.push(hooksPath);
      }
    }

    // mcp.json — remove our server entry only.
    const mcpPath = cursorMcpPath(opts);
    const mcpConfig = await readJsonObject(mcpPath);
    if (mcpConfig && isRecord(mcpConfig.mcpServers) && MCP_SERVER_NAME in mcpConfig.mcpServers) {
      delete mcpConfig.mcpServers[MCP_SERVER_NAME];
      if (Object.keys(mcpConfig.mcpServers).length === 0) delete mcpConfig.mcpServers;
      await writeJsonFile(mcpPath, mcpConfig);
      removed.push(mcpPath);
    }

    // rules/gocode-notify.md — remove only OUR rule file, never the rules dir.
    const rulePath = cursorRulePath(opts);
    let ruleExisted = false;
    try {
      await fs.stat(rulePath);
      ruleExisted = true;
    } catch (err) {
      // Only ENOENT means "not installed". A permission/IO error must surface as
      // a failure, not be silently reported as a clean uninstall.
      if ((err as NodeJS.ErrnoException).code !== "ENOENT") throw err;
      ruleExisted = false;
    }
    if (ruleExisted) {
      await fs.rm(rulePath, { force: true });
      removed.push(rulePath);
    }

    return {
      removed,
      detail:
        removed.length > 0
          ? `removed gocode-notify entries (${removed.length} path${removed.length === 1 ? "" : "s"})`
          : "no gocode-notify entries found",
    };
  } catch (err) {
    return { removed, failed: true, detail: `Cursor uninstall failed: ${errMessage(err)}` };
  }
}
