// Tests for the launch/offload guidance snippet (PRD §4.4, tracker T10). The
// guidance is shipped into the SAME rule/skill file as the notify guidance, from
// the new `buildLaunchGuidance` export in `rule-content.ts`. These tests pin:
//   • The snippet's invariants (trigger phrases + what-it-does + the
//     "fresh server agent, no local file access — pass a self-contained task"
//     guardrail + the gocode_launch_autopilot tool name).
//   • The snippet is written into EACH runtime the setup writers own (Cursor
//     rule, Claude skill); OpenCode has no standalone rule file so it skips
//     gracefully (same as the notify rule).
//   • Re-running setup is idempotent (the rule/skill file is byte-identical).
//   • Uninstall removes ONLY our snippet (the rule/skill file is gone, the user's
//     own files are untouched).
import { test } from "node:test";
import assert from "node:assert/strict";
import { promises as fs } from "node:fs";
import os from "node:os";
import path from "node:path";

import { buildLaunchGuidance } from "../src/rule-content.js";
import {
  writeCursorConfig,
  uninstallCursorConfig,
  cursorRulePath,
  CURSOR_RUNTIME_NAME,
  RULE_CONTENT,
} from "../src/cursor.js";
import {
  writeClaudeConfig,
  uninstallClaudeConfig,
  claudeSkillPath,
  CLAUDE_RUNTIME_NAME,
  SKILL_CONTENT,
} from "../src/claude.js";
import {
  writeOpenCodeConfig,
  opencodePluginPath,
  opencodeConfigPath,
  OPENCODE_RUNTIME_NAME,
} from "../src/opencode.js";
import type { RuntimeStatus } from "../src/detect.js";

async function tempHome(): Promise<{ home: string }> {
  return { home: await fs.mkdtemp(path.join(os.tmpdir(), "gocode-launch-rule-")) };
}

async function exists(p: string): Promise<boolean> {
  try {
    await fs.stat(p);
    return true;
  } catch {
    return false;
  }
}

function runtime(name: string): RuntimeStatus {
  return { name, detected: true, configPath: "", configWritten: false };
}

/** Invariants the launch/offload guidance must satisfy (PRD §4.4). */
function assertLaunchInvariants(content: string): void {
  // Collapse the markdown line-wrapping so a phrase split across a line break
  // (e.g. "run this on\nthe server") still matches.
  const norm = content.replace(/\s+/g, " ");
  // Names the MCP tool the agent actually calls.
  assert.match(norm, /gocode_launch_autopilot/);
  // The trigger phrases that mean "offload".
  assert.match(norm, /run this on the server/);
  assert.match(norm, /do this overnight/);
  assert.match(norm, /hand this off/);
  // Explicit-ask-only + big-tasks-only guardrails.
  assert.match(norm, /Only on an explicit ask/i);
  assert.match(norm, /Big tasks only/i);
  // The CRITICAL guardrail: fresh agent, no local file access, self-contained task.
  assert.match(norm, /Fresh server agent, no local file access/i);
  assert.match(norm, /self-contained task/i);
  // After-launch: relay + stop.
  assert.match(norm, /After launching, stop/i);
}

test("buildLaunchGuidance carries the §4.4 invariants", () => {
  assertLaunchInvariants(buildLaunchGuidance());
});

test("the launch guidance is embedded in the Cursor rule and Claude skill constants", () => {
  // Both shipped constants must CONTAIN the launch guidance verbatim.
  const guidance = buildLaunchGuidance();
  assert.ok(RULE_CONTENT.includes(guidance), "Cursor rule embeds the launch guidance");
  assert.ok(SKILL_CONTENT.includes(guidance), "Claude skill embeds the launch guidance");
  // And the notify guidance still coexists (a single rule/skill carries BOTH).
  assert.match(RULE_CONTENT, /do NOT double-notify/i);
  assert.match(SKILL_CONTENT, /do NOT double-notify/i);
});

test("setup writes the launch snippet into the Cursor rule file", async () => {
  const home = await tempHome();
  const r = await writeCursorConfig(runtime(CURSOR_RUNTIME_NAME), home);
  assert.notEqual(r.failed, true);
  const rule = await fs.readFile(cursorRulePath(home), "utf8");
  assertLaunchInvariants(rule);
});

test("setup writes the launch snippet into the Claude skill file", async () => {
  const home = await tempHome();
  const r = await writeClaudeConfig(runtime(CLAUDE_RUNTIME_NAME), home);
  assert.notEqual(r.failed, true);
  const skill = await fs.readFile(claudeSkillPath(home), "utf8");
  assertLaunchInvariants(skill);
});

test("OpenCode has no standalone rule file — the snippet skips gracefully (no crash)", async () => {
  const home = await tempHome();
  const r = await writeOpenCodeConfig(runtime(OPENCODE_RUNTIME_NAME), home);
  assert.notEqual(r.failed, true);
  // OpenCode writes only its MCP entry + plugin; there is NO rule/skill file to
  // carry the launch snippet (the equivalent is the shared AGENTS.md we must not
  // clobber). The plugin file is notify-only and must NOT carry launch prose.
  const plugin = await fs.readFile(await opencodePluginPath(runtime(OPENCODE_RUNTIME_NAME), home), "utf8");
  assert.doesNotMatch(plugin, /gocode_launch_autopilot/);
  // And the config file is JSON config, not rule prose.
  assert.ok(await exists(await opencodeConfigPath(runtime(OPENCODE_RUNTIME_NAME), home)));
});

test("re-running setup is idempotent — the launch snippet is byte-identical", async () => {
  const home = await tempHome();
  await writeCursorConfig(runtime(CURSOR_RUNTIME_NAME), home);
  const first = await fs.readFile(cursorRulePath(home), "utf8");
  await writeCursorConfig(runtime(CURSOR_RUNTIME_NAME), home);
  const second = await fs.readFile(cursorRulePath(home), "utf8");
  assert.equal(second, first, "Cursor rule byte-identical after re-run");
  assertLaunchInvariants(second);

  await writeClaudeConfig(runtime(CLAUDE_RUNTIME_NAME), home);
  const c1 = await fs.readFile(claudeSkillPath(home), "utf8");
  await writeClaudeConfig(runtime(CLAUDE_RUNTIME_NAME), home);
  const c2 = await fs.readFile(claudeSkillPath(home), "utf8");
  assert.equal(c2, c1, "Claude skill byte-identical after re-run");
});

test("uninstall removes ONLY our snippet — the rule/skill file is gone, user files untouched", async () => {
  const home = await tempHome();

  // A user-authored rule/skill that must survive uninstall.
  const userCursorRule = path.join(home.home, ".cursor", "rules", "my-own-rule.md");
  await fs.mkdir(path.dirname(userCursorRule), { recursive: true });
  await fs.writeFile(userCursorRule, "# my own cursor rule — keep me\n");
  const userClaudeSkill = path.join(home.home, ".claude", "skills", "my-own", "SKILL.md");
  await fs.mkdir(path.dirname(userClaudeSkill), { recursive: true });
  await fs.writeFile(userClaudeSkill, "# my own claude skill — keep me\n");

  await writeCursorConfig(runtime(CURSOR_RUNTIME_NAME), home);
  await writeClaudeConfig(runtime(CLAUDE_RUNTIME_NAME), home);
  assert.match(await fs.readFile(cursorRulePath(home), "utf8"), /gocode_launch_autopilot/);
  assert.match(await fs.readFile(claudeSkillPath(home), "utf8"), /gocode_launch_autopilot/);

  await uninstallCursorConfig(home);
  await uninstallClaudeConfig(home);

  // Our snippet (which carries the launch guidance) is gone…
  assert.equal(await exists(cursorRulePath(home)), false, "our Cursor rule removed");
  assert.equal(await exists(claudeSkillPath(home)), false, "our Claude skill removed");
  // …and the user's own rule/skill survive untouched.
  assert.equal(await fs.readFile(userCursorRule, "utf8"), "# my own cursor rule — keep me\n");
  assert.equal(await fs.readFile(userClaudeSkill, "utf8"), "# my own claude skill — keep me\n");
});
