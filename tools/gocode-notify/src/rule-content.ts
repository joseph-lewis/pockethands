// Shared rule/skill content (PRD §5.5 — anti-double-ping) — the single source of
// truth for the on-demand-notification guidance shipped into BOTH clients:
//
//   • Claude Code → `~/.claude/skills/gocode-notify/SKILL.md`
//   • Cursor      → `~/.cursor/rules/gocode-notify.md`
//
// The body is identical for both clients; only two things differ per client:
//   1. The frontmatter block (Claude SKILL.md `name:`+`description:` vs Cursor
//      rule `description:`+`alwaysApply:`).
//   2. The parenthetical naming WHICH runtime hook owns the automatic pings
//      (Claude fires `Stop`+`Notification`; Cursor fires `stop`).
//
// Centralising the prose here means the anti-double-ping invariant ("the hooks
// own the automatic done/idle/error pings — only call the MCP tool when the user
// EXPLICITLY asks") cannot silently drift between the two clients. `claude.ts`
// and `cursor.ts` build their shipped constants from this module.
//
// Zero runtime deps — pure string assembly.

/** Inputs that differ per client; the prose body is shared. */
export interface RuleContentOpts {
  /**
   * The client-specific YAML frontmatter block, WITHOUT a trailing newline
   * (e.g. `---\nname: gocode-notify\ndescription: …\n---`).
   */
  frontmatter: string;
  /**
   * Human description of the runtime hook(s) that own the automatic pings, as it
   * appears inside the "(… )" in the double-notify warning — e.g.
   * `` "Cursor `stop`" `` or `` "Claude Code `Stop` + …" ``.
   */
  hookDescription: string;
}

/**
 * Build the §5.5 rule/skill Markdown for one client. The body is byte-identical
 * across clients except for the frontmatter and the named hook mechanism, so the
 * anti-double-ping guidance stays in lockstep. The launch/offload guidance
 * ({@link buildLaunchGuidance}, PRD §4.4) is appended verbatim — also client-
 * agnostic — so a single `gocode-notify setup` wires notify + launch guidance
 * together into the same rule/skill file.
 */
export function buildRuleContent({ frontmatter, hookDescription }: RuleContentOpts): string {
  return `${frontmatter}

# gocode-notify — on-demand phone notifications

You have a \`gocode_notify\` MCP tool that sends a push notification to the user's
phone via the GoCode app.

## CRITICAL: do NOT double-notify

Automatic "session done", "agent idle / needs input", and "error" notifications
are ALREADY handled by a runtime hook (${hookDescription}). You MUST NOT call
\`gocode_notify\` for those — the user would get two pings. The hook is
deterministic and always fires.

## When to call gocode_notify

ONLY when the user EXPLICITLY asks to be pinged about a specific thing mid-task,
e.g. "let me know when the build passes", "ping my phone when the migration is
done". Then call it once, at that moment, with a clear \`title\`/\`body\`.

## If it fails

If \`gocode_notify_status\` reports no credentials, tell the user to run
\`npx @trygocode/notify login\` and pair from the GoCode app's "Connect a coding
agent" screen. Do not retry more than twice.

${buildLaunchGuidance()}`;
}

/**
 * Build the launch/offload guidance section (PRD §4.4) shipped into the SAME
 * rule/skill file as the notify guidance above. It teaches the desktop agent
 * *when* and *how* to hand a large task off to the user's GoCode server via the
 * `gocode_launch_autopilot` MCP tool: the trigger phrases that mean "offload",
 * a one-paragraph what-it-does the agent can relay, and the hard guardrails —
 * the most important being **fresh server agent, no local file access — pass a
 * self-contained task** (the server loop is a brand-new agent with NO access to
 * the IDE's open/unsaved files).
 *
 * This is client-agnostic prose (no frontmatter, no hook mention), so it stays
 * byte-identical across Cursor and Claude — keeping the launch guidance in
 * lockstep exactly like the notify body. Exported as the new `rule-content.ts`
 * surface the per-runtime writers ({@link buildRuleContent}) compose in.
 */
export function buildLaunchGuidance(): string {
  return `## Offload a big task to your GoCode server (gocode_launch_autopilot)

You ALSO have a \`gocode_launch_autopilot\` MCP tool that hands a LARGE,
multi-step coding task off to the user's own GoCode server, where it runs as an
autonomous Autopilot loop. The user can close this IDE and shut their laptop; the
loop keeps running server-side in their isolated sandbox, shows up in the GoCode
phone app, and their phone is pinged when it finishes or needs them.

## When to offload (trigger phrases)

Reach for \`gocode_launch_autopilot\` ONLY when the user EXPLICITLY asks to run
the work elsewhere / in the background / after they step away — e.g. "run this on
the server", "do this overnight", "hand this off", "I'm closing my laptop, keep
going", "offload this", "kick this off on GoCode", "fire an Autopilot loop for
this".

## Offload guardrails

- **Only on an explicit ask.** Never silently move a task off this local session —
  a normal task you can do right here STAYS here.
- **Big tasks only.** Offload is for long, multi-step builds, not quick edits.
- **Fresh server agent, no local file access — pass a self-contained task.** The
  server loop is a BRAND-NEW agent with NO access to this IDE's open files or
  unsaved/uncommitted state. Give it a complete, self-contained task description
  (and a repo) it can act on from a clean checkout. If the task depends on local
  uncommitted work, tell the user to commit/push first, then hand it off.
- **After launching, stop.** Relay the loop id + that they can watch it in the
  GoCode phone app + that they'll be pinged when it's done — then STOP. Don't keep
  "working" locally on a task that is now running on the server.
`;
}

/**
 * Claude Code SKILL.md frontmatter (PRD §5.5). The `description` is trigger-y so
 * the skill surfaces on "text me / ping me / notify me when …".
 */
export const CLAUDE_FRONTMATTER = `---
name: gocode-notify
description: On-demand phone notifications via the GoCode app. Use ONLY when the user EXPLICITLY asks to be pinged/notified when something finishes (e.g. "text me when the build is done").
---`;

/** How Claude Code's automatic-ping hooks are named in the double-notify warning. */
export const CLAUDE_HOOK_DESCRIPTION = "Claude Code `Stop` + `Notification`";

/**
 * Cursor rule frontmatter (PRD §5.5). `alwaysApply: false` + a trigger-y
 * description so Cursor surfaces it on "notify me / ping me / let me know when".
 */
export const CURSOR_FRONTMATTER = `---
description: On-demand phone notifications via the GoCode app. Use ONLY when the user EXPLICITLY asks to be pinged/notified when something finishes (e.g. "notify me when the build is done", "ping me", "let me know when").
alwaysApply: false
---`;

/** How Cursor's automatic-ping hook is named in the double-notify warning. */
export const CURSOR_HOOK_DESCRIPTION = "Cursor `stop`";
