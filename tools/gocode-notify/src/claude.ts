// Claude Code config writer (PRD §5.3) — the installer's per-runtime writer for
// Claude Code. It does three things, all idempotently and without clobbering the
// user's existing config:
//
//   1. MERGE two fire-and-forget hooks into `~/.claude/settings.json`:
//        Stop          → "finished"        (the MAIN turn completed)
//        Notification  → "awaiting_input"  (the agent needs the user)
//      Each hook shells out to `gocode-notify … || true` so a failed push
//      NEVER blocks the agent's turn (PRD §4.4, §5.3).
//      NOTE: we deliberately do NOT register a `SubagentStop` hook — a notify
//      should fire only when the MAIN agent finishes its turn, not on every
//      internal subagent completion (that produced noisy "Subagent done" pings).
//      Any prior `SubagentStop` hook of ours is actively stripped on re-setup
//      (see {@link SUBAGENT_STOP_EVENT} + {@link mergeHooks}).
//   2. MERGE an `mcpServers` entry pointing at `npx -y @trygocode/notify mcp`.
//   3. WRITE the on-demand skill to `~/.claude/skills/gocode-notify/SKILL.md`
//      (the anti-double-ping rule, PRD §5.5).
//
// MERGE, never clobber: the user's own hooks / MCP servers / top-level settings
// keys are preserved. Re-running converges (idempotent) — our hook groups and
// MCP entry are replaced in place, not duplicated. `uninstallClaudeConfig`
// removes EXACTLY our entries and nothing else (PRD §11, the uninstall test).
//
// Our entries are identified by a stable marker (the command contains both
// `gocode-notify` and `--source claude_code`) so idempotency and uninstall work
// even across version bumps to the exact command string.
//
// Zero runtime deps — Node built-ins only, matching the package's zero-dep rule.
import { promises as fs } from "node:fs";
import path from "node:path";
import { resolveHome, type PathOpts } from "./creds.js";
import type { RuntimeStatus } from "./detect.js";
import type { ConfigWriteResult } from "./setup.js";
import {
  buildRuleContent,
  CLAUDE_FRONTMATTER,
  CLAUDE_HOOK_DESCRIPTION,
} from "./rule-content.js";

/** Display name of the runtime this writer handles (matches the detector). */
export const CLAUDE_RUNTIME_NAME = "Claude Code";

/** MCP server key written into `~/.claude/settings.json` `mcpServers`. */
export const MCP_SERVER_NAME = "gocode-notify";

/** The MCP server entry we register (PRD §4.3, §5.4 invocation form). */
export const MCP_SERVER_ENTRY = {
  command: "npx",
  args: ["-y", "@trygocode/notify", "mcp"],
} as const;

/**
 * The hook command for each Claude Code event (PRD §2.2, §5.3). Every command
 * ends in `|| true` so a notification failure can never block the agent's turn,
 * and carries a per-session `--dedupe-key` so overlapping triggers (e.g. Cursor
 * `stop` + Claude `Stop`) coalesce server-side.
 *
 * `Stop` calls the `on-stop` DISPATCHER (PRD §2.2): it resolves settings and
 * either runs the auto-push flow (which sends its own notification) or fires the
 * plain `finished` ping — exactly one notification per turn. The pre-T-C6 form
 * was `send --kind finished --source claude_code …`; both old and new commands
 * contain the {@link HOOK_MARKERS} tokens, so old installs upgrade idempotently
 * and uninstall cleanly. `Notification` uses the small `on-notification`
 * dispatcher: standalone Claude questions forward to `awaiting_input`, while a
 * Cursor-imported Claude hook is suppressed using Cursor's stdin marker.
 *
 * We intentionally register ONLY `Stop` + `Notification`. `SubagentStop` is NOT
 * here on purpose — see {@link SUBAGENT_STOP_EVENT}.
 */
// `@latest` is REQUIRED: bare `npx -y @trygocode/notify` caches the
// first-resolved version forever and never auto-updates (npm/cli#6664). Pinning
// `@latest` makes every hook fire the newest published version, so users get our
// fixes without ever clearing their npx cache by hand. Matchers below key on the
// `@trygocode/notify` substring, which `@latest` preserves.
export const CLAUDE_HOOK_COMMANDS: Readonly<Record<string, string>> = {
  Stop: 'npx -y @trygocode/notify@latest on-stop --source claude_code --dedupe-key "$CLAUDE_SESSION_ID-stop" --quiet || true',
  Notification:
    'npx -y @trygocode/notify@latest on-notification --source claude_code --dedupe-key "$CLAUDE_SESSION_ID-notify" --quiet || true',
};

/**
 * Claude `Notification` types that genuinely require the user's attention. The
 * dispatcher independently applies the same values as a defensive payload check
 * for existing 0.6.5 installs whose matcher stays empty until setup reruns.
 *
 * Deliberately excluded: `auth_success`, `elicitation_complete`,
 * `elicitation_response`, and `agent_completed`.
 */
export const CLAUDE_NOTIFICATION_MATCHER =
  "permission_prompt|idle_prompt|elicitation_dialog|agent_needs_input";

/**
 * The Claude event we DELIBERATELY do not register and actively scrub on every
 * setup. We used to fire a `finished` push on `SubagentStop` ("Subagent done"),
 * but a notification should only land when the MAIN agent finishes its turn —
 * not for each internal subagent. `mergeHooks` strips any prior copy of OUR
 * command from this event so existing installs are migrated clean on re-setup,
 * and `uninstallClaudeConfig` also covers it (the uninstall strip is event-set
 * agnostic). Kept as a named constant so the scrub list is single-sourced.
 */
export const SUBAGENT_STOP_EVENT = "SubagentStop" as const;

/**
 * Events we make sure carry NONE of our hooks after a merge — events we no
 * longer install but may have written in a prior version. `mergeHooks` walks
 * this set and strips our commands from each, so re-running `setup` migrates an
 * old install (with a stale "Subagent done" hook) to the current clean shape.
 */
const DEPRECATED_HOOK_EVENTS: readonly string[] = [SUBAGENT_STOP_EVENT];

/**
 * Substrings that together identify a hook command as OURS. Used for idempotent
 * merge (replace, don't duplicate) and for surgical uninstall (remove exactly
 * ours). A command must contain BOTH to be considered ours. These tokens are
 * present in BOTH the legacy `send --source claude_code` commands and the new
 * `on-stop --source claude_code` Stop command, so they match old AND new
 * installs (PRD §2.2).
 */
// Match OUR claude hook commands across ALL historical forms (current
// `npx -y @trygocode/notify …`, published-0.1.2 `npx … notify send …`, and legacy
// bare `gocode-notify …`). `--source claude_code` is the stable discriminator;
// the name token matches whichever invocation style produced the entry.
const HOOK_NAME_TOKENS = ["@trygocode/notify", "gocode-notify", "notify send"] as const;
const HOOK_SOURCE_TOKEN = "--source claude_code";

/**
 * The on-demand skill written to `~/.claude/skills/gocode-notify/SKILL.md`
 * (PRD §5.5). The crucial content is the anti-double-ping rule: the automatic
 * pings are owned by the runtime hooks, so the agent must only call the MCP tool
 * when the user EXPLICITLY asks. Built from the shared {@link buildRuleContent}
 * so the body stays in lockstep with the Cursor rule.
 */
export const SKILL_CONTENT = buildRuleContent({
  frontmatter: CLAUDE_FRONTMATTER,
  hookDescription: CLAUDE_HOOK_DESCRIPTION,
});

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function errMessage(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}

/** `~/.claude/` directory for the given (optional) HOME override. */
function claudeDir(opts?: PathOpts): string {
  return path.join(resolveHome(opts), ".claude");
}

/** Absolute path to Claude Code's `settings.json`. */
export function claudeSettingsPath(opts?: PathOpts): string {
  return path.join(claudeDir(opts), "settings.json");
}

/** Absolute path to the directory holding our skill. */
export function claudeSkillDir(opts?: PathOpts): string {
  return path.join(claudeDir(opts), "skills", "gocode-notify");
}

/** Absolute path to our `SKILL.md`. */
export function claudeSkillPath(opts?: PathOpts): string {
  return path.join(claudeSkillDir(opts), "SKILL.md");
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

/** True when a single hook ENTRY (`{ type, command }`) is one we wrote. */
function isOurHookCommand(h: unknown): boolean {
  if (!isRecord(h) || typeof h.command !== "string") return false;
  const cmd = h.command;
  return cmd.includes(HOOK_SOURCE_TOKEN) && HOOK_NAME_TOKENS.some((t) => cmd.includes(t));
}

/**
 * Strip OUR hook entries out of an event's group array, operating at the
 * individual-command level (NOT the whole group): a user group that happens to
 * also contain one of our commands keeps its other commands. Any group left with
 * no commands is dropped. Returns the cleaned array plus whether anything of ours
 * was removed (so callers can detect a real change). Never mutates the input.
 */
function stripOurHooks(groups: unknown[]): { groups: unknown[]; removed: boolean } {
  let removed = false;
  const out: unknown[] = [];
  for (const group of groups) {
    if (!isRecord(group) || !Array.isArray(group.hooks)) {
      out.push(group); // unexpected shape → leave the user's data untouched
      continue;
    }
    const kept = group.hooks.filter((h) => !isOurHookCommand(h));
    if (kept.length !== group.hooks.length) removed = true;
    if (kept.length === 0) continue; // group held only our command(s) → drop it
    out.push(kept.length === group.hooks.length ? group : { ...group, hooks: kept });
  }
  return { groups: out, removed };
}

/** Build the hook group we add for a single event. */
function ourHookGroup(event: string, command: string): Record<string, unknown> {
  const group: Record<string, unknown> = {
    hooks: [{ type: "command", command }],
  };
  if (event === "Notification") group.matcher = CLAUDE_NOTIFICATION_MATCHER;
  return group;
}

/**
 * Merge our three hook events into `settings.hooks`, preserving the user's own
 * hooks. For each event we strip any prior copy of OUR command (idempotent /
 * version-safe) — at the command level, so a user command sharing a group with
 * ours survives — then append a single fresh group. Mutates `settings` in place.
 */
function mergeHooks(settings: Record<string, unknown>): void {
  const hooks = isRecord(settings.hooks) ? settings.hooks : {};
  // Install (or refresh) the events we DO want.
  for (const [event, command] of Object.entries(CLAUDE_HOOK_COMMANDS)) {
    const existing = Array.isArray(hooks[event]) ? (hooks[event] as unknown[]) : [];
    const preserved = stripOurHooks(existing).groups;
    preserved.push(ourHookGroup(event, command));
    hooks[event] = preserved;
  }
  // Migrate old installs: strip OUR command from any event we no longer install
  // (e.g. the retired `SubagentStop` "Subagent done" ping). We only remove our
  // own entries — a user's own hook on the same event is preserved. An event
  // left with no groups is deleted so we don't leave an empty array behind.
  for (const event of DEPRECATED_HOOK_EVENTS) {
    if (!Array.isArray(hooks[event])) continue;
    const cleaned = stripOurHooks(hooks[event] as unknown[]).groups;
    if (cleaned.length === 0) {
      delete (hooks as Record<string, unknown>)[event];
    } else {
      hooks[event] = cleaned;
    }
  }
  settings.hooks = hooks;
}

/** Merge our MCP server entry into `settings.mcpServers`. Mutates in place. */
function mergeMcp(settings: Record<string, unknown>): void {
  const servers = isRecord(settings.mcpServers) ? settings.mcpServers : {};
  servers[MCP_SERVER_NAME] = { ...MCP_SERVER_ENTRY, args: [...MCP_SERVER_ENTRY.args] };
  settings.mcpServers = servers;
}

/**
 * Install Claude Code config (PRD §5.3): merge hooks + MCP entry into
 * `settings.json` and write the skill. A {@link RuntimeConfigWriter} — never
 * throws; returns a {@link ConfigWriteResult}. Idempotent: re-running converges
 * without duplicating our entries.
 */
export async function writeClaudeConfig(
  runtime?: RuntimeStatus,
  opts?: PathOpts,
): Promise<ConfigWriteResult> {
  const name = runtime?.name ?? CLAUDE_RUNTIME_NAME;
  // Track paths as they land so a mid-way failure (e.g. settings written but the
  // skill write fails) reports what WAS actually written rather than claiming
  // nothing changed.
  const written: string[] = [];
  try {
    await fs.mkdir(claudeDir(opts), { recursive: true });

    const settingsPath = claudeSettingsPath(opts);
    const settings = (await readJsonObject(settingsPath)) ?? {};
    mergeHooks(settings);
    mergeMcp(settings);
    await writeJsonFile(settingsPath, settings);
    written.push(settingsPath);

    const skillPath = claudeSkillPath(opts);
    await fs.mkdir(claudeSkillDir(opts), { recursive: true });
    await fs.writeFile(skillPath, SKILL_CONTENT);
    written.push(skillPath);

    return {
      runtime: name,
      written,
      skipped: false,
      detail: "merged Stop/Notification hooks + MCP entry; wrote skill",
    };
  } catch (err) {
    return {
      runtime: name,
      written,
      skipped: false,
      failed: true,
      detail: `Claude Code config write failed: ${errMessage(err)}`,
    };
  }
}

/** What a per-runtime uninstaller removed. */
export interface UninstallResult {
  /** Absolute paths we modified or removed. */
  removed: string[];
  /** True when the uninstall errored out (a real IO/permission error, not a no-op). */
  failed?: boolean;
  /** Human-readable outcome detail. */
  detail: string;
}

/**
 * Remove EXACTLY the entries this writer added (PRD §11): our three hook groups,
 * our MCP server entry, and our skill directory. The user's own hooks, MCP
 * servers, and other settings keys are preserved untouched. Idempotent — a
 * second run (or a run when nothing was installed) is a clean no-op. Never
 * throws.
 */
export async function uninstallClaudeConfig(opts?: PathOpts): Promise<UninstallResult> {
  const removed: string[] = [];
  try {
    const settingsPath = claudeSettingsPath(opts);
    const settings = await readJsonObject(settingsPath);
    if (settings) {
      let changed = false;

      if (isRecord(settings.hooks)) {
        const hooks = settings.hooks;
        // Scrub our hooks from the events we install AND from deprecated events
        // we no longer install but may have written in a prior version (e.g. the
        // retired `SubagentStop` ping) — otherwise an uninstall would orphan it.
        const eventsToScrub = [
          ...Object.keys(CLAUDE_HOOK_COMMANDS),
          ...DEPRECATED_HOOK_EVENTS,
        ];
        for (const event of eventsToScrub) {
          if (!Array.isArray(hooks[event])) continue;
          const { groups: kept, removed } = stripOurHooks(hooks[event] as unknown[]);
          if (removed) changed = true;
          if (kept.length > 0) hooks[event] = kept;
          else delete hooks[event];
        }
        if (Object.keys(hooks).length === 0) delete settings.hooks;
      }

      if (isRecord(settings.mcpServers) && MCP_SERVER_NAME in settings.mcpServers) {
        delete settings.mcpServers[MCP_SERVER_NAME];
        changed = true;
        if (Object.keys(settings.mcpServers).length === 0) delete settings.mcpServers;
      }

      if (changed) {
        await writeJsonFile(settingsPath, settings);
        removed.push(settingsPath);
      }
    }

    // Remove only OUR skill dir, never the whole `skills/` tree. Stat first so
    // we report it in `removed` only when it actually existed.
    const skillDir = claudeSkillDir(opts);
    let skillExisted = false;
    try {
      await fs.stat(skillDir);
      skillExisted = true;
    } catch (err) {
      // Only ENOENT means "not installed". A permission/IO error must surface as
      // a failure, not be silently reported as a clean uninstall.
      if ((err as NodeJS.ErrnoException).code !== "ENOENT") throw err;
      skillExisted = false;
    }
    if (skillExisted) {
      await fs.rm(skillDir, { recursive: true, force: true });
      removed.push(skillDir);
    }

    return {
      removed,
      detail:
        removed.length > 0
          ? `removed gocode-notify entries (${removed.length} path${removed.length === 1 ? "" : "s"})`
          : "no gocode-notify entries found",
    };
  } catch (err) {
    return { removed, failed: true, detail: `Claude Code uninstall failed: ${errMessage(err)}` };
  }
}
