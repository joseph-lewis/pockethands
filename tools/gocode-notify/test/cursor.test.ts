// Tests for the Cursor config writer (PRD §5.4, §5.5, §11). All run against a
// fresh temp HOME so we never touch the real ~/.cursor. Cover: fresh install
// (stop hook + MCP + rule), MERGE (preserve the user's own entries + version),
// idempotency (re-run does not duplicate), and surgical uninstall (remove
// exactly ours).
import { test } from "node:test";
import assert from "node:assert/strict";
import { promises as fs } from "node:fs";
import os from "node:os";
import path from "node:path";
import {
  writeCursorConfig,
  uninstallCursorConfig,
  cursorHooksPath,
  cursorMcpPath,
  cursorRulePath,
  cursorRulesDir,
  CURSOR_RUNTIME_NAME,
  MCP_SERVER_NAME,
  CURSOR_STOP_COMMAND,
  CURSOR_ASK_QUESTION_COMMAND,
  CURSOR_ASK_QUESTION_MATCHER,
  RULE_CONTENT,
} from "../src/cursor.js";
import { defaultConfigWriter } from "../src/setup.js";
import type { RuntimeStatus } from "../src/detect.js";

async function tempHome(): Promise<{ home: string }> {
  return { home: await fs.mkdtemp(path.join(os.tmpdir(), "gocode-cursor-")) };
}

async function readJson(p: string): Promise<Record<string, any>> {
  return JSON.parse(await fs.readFile(p, "utf8"));
}

async function exists(p: string): Promise<boolean> {
  try {
    await fs.stat(p);
    return true;
  } catch {
    return false;
  }
}

const cursorRuntime: RuntimeStatus = {
  name: CURSOR_RUNTIME_NAME,
  detected: true,
  configPath: "",
  configWritten: false,
};

/** How many of OUR entries the `stop` array holds (matches npx + legacy forms). */
function ourStopCount(arr: unknown[]): number {
  return arr.filter((h) => isOurStopEntry(h)).length;
}

/** True when a single entry is one of our stop hook entries (any command form). */
function isOurStopEntry(h: unknown): boolean {
  if (typeof (h as any)?.command !== "string") return false;
  const cmd = (h as any).command as string;
  return (
    cmd.includes("--source cursor") &&
    (cmd.includes("@trygocode/notify") || cmd.includes("gocode-notify"))
  );
}

test("fresh install writes the stop hook, the MCP entry, and the rule", async () => {
  const home = await tempHome();
  const r = await writeCursorConfig(cursorRuntime, home);

  assert.equal(r.runtime, CURSOR_RUNTIME_NAME);
  assert.equal(r.skipped, false);
  assert.notEqual(r.failed, true);
  assert.deepEqual(r.written, [
    cursorHooksPath(home),
    cursorMcpPath(home),
    cursorRulePath(home),
  ]);

  const hooks = await readJson(cursorHooksPath(home));
  assert.equal(hooks.version, 1, "version set to 1 on fresh file");
  assert.ok(Array.isArray(hooks.hooks.stop));
  assert.equal(ourStopCount(hooks.hooks.stop), 1);
  assert.equal(hooks.hooks.stop[0].command, CURSOR_STOP_COMMAND);

  const mcp = await readJson(cursorMcpPath(home));
  assert.deepEqual(mcp.mcpServers[MCP_SERVER_NAME], {
    command: "npx",
    args: ["-y", "@trygocode/notify", "mcp"],
  });

  const rule = await fs.readFile(cursorRulePath(home), "utf8");
  assert.equal(rule, RULE_CONTENT);
  assert.match(rule, /do NOT double-notify/i);
  assert.match(rule, /alwaysApply: false/);
});

test("MERGE preserves the user's existing stop hooks, version, MCP servers, and keys", async () => {
  const home = await tempHome();
  await fs.mkdir(path.dirname(cursorHooksPath(home)), { recursive: true });
  await fs.writeFile(
    cursorHooksPath(home),
    JSON.stringify({
      version: 2,
      hooks: {
        stop: [{ command: "echo user-stop" }],
        beforeShell: [{ command: "echo user-before" }],
      },
    }),
  );
  await fs.writeFile(
    cursorMcpPath(home),
    JSON.stringify({ mcpServers: { "user-server": { command: "user-cmd" } } }),
  );

  await writeCursorConfig(cursorRuntime, home);

  const hooks = await readJson(cursorHooksPath(home));
  assert.equal(hooks.version, 2, "existing version preserved");
  assert.ok(hooks.hooks.beforeShell, "unrelated hook event preserved");
  // stop now has BOTH the user's entry and ours.
  assert.equal(hooks.hooks.stop.length, 2);
  assert.equal(hooks.hooks.stop[0].command, "echo user-stop");
  assert.equal(ourStopCount(hooks.hooks.stop), 1);

  const mcp = await readJson(cursorMcpPath(home));
  assert.deepEqual(mcp.mcpServers["user-server"], { command: "user-cmd" });
  assert.ok(mcp.mcpServers[MCP_SERVER_NAME], "our MCP entry added alongside user's");
});

test("install is idempotent: re-running does not duplicate our entries", async () => {
  const home = await tempHome();
  await writeCursorConfig(cursorRuntime, home);
  const hooks1 = await readJson(cursorHooksPath(home));
  const mcp1 = await readJson(cursorMcpPath(home));
  await writeCursorConfig(cursorRuntime, home);
  const hooks2 = await readJson(cursorHooksPath(home));
  const mcp2 = await readJson(cursorMcpPath(home));

  assert.deepEqual(hooks2, hooks1, "hooks.json byte-identical after re-run");
  assert.deepEqual(mcp2, mcp1, "mcp.json byte-identical after re-run");
  assert.equal(hooks2.hooks.stop.length, 1, "no duplicate stop entry");
  assert.equal(Object.keys(mcp2.mcpServers).length, 1);
});

test("uninstall removes EXACTLY our entries and preserves the user's", async () => {
  const home = await tempHome();
  await fs.mkdir(path.dirname(cursorHooksPath(home)), { recursive: true });
  await fs.writeFile(
    cursorHooksPath(home),
    JSON.stringify({
      version: 1,
      hooks: {
        stop: [{ command: "echo user-stop" }],
        beforeShell: [{ command: "echo user-before" }],
      },
    }),
  );
  await fs.writeFile(
    cursorMcpPath(home),
    JSON.stringify({ mcpServers: { "user-server": { command: "user-cmd" } } }),
  );

  await writeCursorConfig(cursorRuntime, home);
  assert.ok(await exists(cursorRulePath(home)), "rule written");

  const u = await uninstallCursorConfig(home);
  assert.ok(u.removed.includes(cursorHooksPath(home)));
  assert.ok(u.removed.includes(cursorMcpPath(home)));
  assert.ok(u.removed.includes(cursorRulePath(home)));

  const hooks = await readJson(cursorHooksPath(home));
  assert.equal(ourStopCount(hooks.hooks.stop), 0, "our stop entry removed");
  assert.equal(hooks.hooks.stop[0].command, "echo user-stop", "user's stop survives");
  assert.ok(hooks.hooks.beforeShell, "unrelated event preserved");
  assert.equal(hooks.version, 1, "version preserved");

  const mcp = await readJson(cursorMcpPath(home));
  assert.equal(mcp.mcpServers[MCP_SERVER_NAME], undefined, "our MCP entry removed");
  assert.deepEqual(mcp.mcpServers["user-server"], { command: "user-cmd" });

  assert.equal(await exists(cursorRulePath(home)), false, "rule file gone");
});

test("uninstall of a stop array that held ONLY our entry deletes the stop key", async () => {
  const home = await tempHome();
  await writeCursorConfig(cursorRuntime, home); // only our entries exist
  await uninstallCursorConfig(home);

  const hooks = await readJson(cursorHooksPath(home));
  assert.equal(hooks.hooks, undefined, "empty hooks object removed");
  assert.equal(hooks.version, 1, "version key remains (user-owned structure)");

  // mcp.json: our-only server removed → mcpServers object dropped.
  const mcp = await readJson(cursorMcpPath(home));
  assert.equal(mcp.mcpServers, undefined, "empty mcpServers object removed");
});

test("uninstall is a clean no-op when nothing was installed", async () => {
  const home = await tempHome();
  const u = await uninstallCursorConfig(home);
  assert.deepEqual(u.removed, []);
  assert.match(u.detail, /no gocode-notify entries/);
});

test("uninstall is idempotent (second run finds nothing left to remove)", async () => {
  const home = await tempHome();
  await writeCursorConfig(cursorRuntime, home);
  await uninstallCursorConfig(home);
  const second = await uninstallCursorConfig(home);
  assert.deepEqual(second.removed, []);
});

test("a malformed hooks.json fails gracefully (no clobber, failed:true)", async () => {
  const home = await tempHome();
  await fs.mkdir(path.dirname(cursorHooksPath(home)), { recursive: true });
  await fs.writeFile(cursorHooksPath(home), "{not valid json");
  const r = await writeCursorConfig(cursorRuntime, home);
  assert.equal(r.failed, true);
  assert.deepEqual(r.written, []);
  // The user's (broken) file is left untouched rather than overwritten.
  assert.equal(await fs.readFile(cursorHooksPath(home), "utf8"), "{not valid json");
});

test("a mid-way failure reports the paths already written (rule mkdir fails after hooks+mcp)", async () => {
  const home = await tempHome();
  // Make `rules` a FILE so mkdir of rules/ fails AFTER hooks.json + mcp.json land.
  await fs.mkdir(path.join(home.home, ".cursor"), { recursive: true });
  await fs.writeFile(path.join(home.home, ".cursor", "rules"), "not a dir");
  const r = await writeCursorConfig(cursorRuntime, home);
  assert.equal(r.failed, true);
  assert.deepEqual(
    r.written,
    [cursorHooksPath(home), cursorMcpPath(home)],
    "hooks + mcp counted, rule not",
  );
});

test("defaultConfigWriter routes Cursor to writeCursorConfig", async () => {
  const home = await tempHome();
  const r = await defaultConfigWriter(cursorRuntime, home);
  assert.equal(r.runtime, CURSOR_RUNTIME_NAME);
  assert.equal(r.skipped, false);
  assert.ok(r.written.length >= 3);
  assert.ok(await exists(cursorHooksPath(home)));
  assert.ok(await exists(cursorMcpPath(home)));
  assert.ok(await exists(cursorRulesDir(home)));
});

// ── T-CUR2: stop hook forwards stdin + updated on-stop command is in hooks.json ──

test("T-CUR2: CURSOR_STOP_COMMAND uses the on-stop dispatcher (not the old send form)", () => {
  // After T-CUR1, the stop hook must call `on-stop` so the Cursor hook's stdin
  // JSON (status: completed|aborted|error) is inherited by the subprocess and
  // consumed by cmdOnStop via readStdinIfPipe(). No explicit --from-hook flag is
  // needed — stdin is forwarded implicitly by the shell.
  assert.ok(
    CURSOR_STOP_COMMAND.includes("on-stop"),
    `CURSOR_STOP_COMMAND should include 'on-stop'; got: ${CURSOR_STOP_COMMAND}`,
  );
  assert.ok(
    CURSOR_STOP_COMMAND.includes("--source cursor"),
    "CURSOR_STOP_COMMAND should include '--source cursor'",
  );
  // Must NOT use the old `send --kind finished` form that always emits `finished`
  // regardless of the Cursor stop status.
  assert.ok(
    !CURSOR_STOP_COMMAND.includes("send --kind finished"),
    "CURSOR_STOP_COMMAND must not use the pre-T-CUR1 'send --kind finished' form",
  );
  // Must be fire-and-forget (ends with || true).
  assert.ok(
    CURSOR_STOP_COMMAND.trim().endsWith("|| true"),
    "CURSOR_STOP_COMMAND must end with '|| true' so a push failure never blocks the agent",
  );
});

test("T-CUR2: merged hooks.json contains exactly our updated on-stop stop entry", async () => {
  const home = await tempHome();
  await writeCursorConfig(cursorRuntime, home);

  const hooks = await readJson(cursorHooksPath(home));
  assert.ok(Array.isArray(hooks.hooks.stop), "stop array written");
  assert.equal(ourStopCount(hooks.hooks.stop), 1, "exactly one of our stop entries");
  const entry = hooks.hooks.stop.find((h: any) => isOurStopEntry(h));
  assert.ok(entry, "our stop entry present");
  assert.ok(
    entry.command.includes("on-stop"),
    `stop entry should use on-stop; got: ${entry.command}`,
  );
});

test("T-CUR2: legacy send --source cursor entry is replaced by on-stop on re-merge (setup --force path)", async () => {
  // Simulate a pre-T-CUR1 install that wrote the old 'send --source cursor' form.
  const home = await tempHome();
  const legacyCommand = "npx -y @trygocode/notify send --kind finished --source cursor || true";
  await fs.mkdir(path.dirname(cursorHooksPath(home)), { recursive: true });
  await fs.writeFile(
    cursorHooksPath(home),
    JSON.stringify({
      version: 1,
      hooks: { stop: [{ command: legacyCommand }] },
    }),
  );

  // Re-merge (simulates `setup --force`).
  await writeCursorConfig(cursorRuntime, home);

  const hooks = await readJson(cursorHooksPath(home));
  assert.equal(ourStopCount(hooks.hooks.stop), 1, "exactly one of our entries after upgrade");
  const entry = hooks.hooks.stop.find((h: any) => isOurStopEntry(h));
  assert.ok(entry, "our stop entry present after upgrade");
  assert.ok(
    entry.command.includes("on-stop"),
    `upgraded entry should use on-stop; got: ${entry.command}`,
  );
  // The legacy entry must be gone.
  assert.ok(
    !hooks.hooks.stop.some((h: any) => h.command === legacyCommand),
    "legacy send --source cursor entry removed",
  );
});

test("T-CUR2: uninstall strips the updated on-stop stop entry", async () => {
  const home = await tempHome();
  await writeCursorConfig(cursorRuntime, home);
  // Confirm our entry is there.
  const hooksBefore = await readJson(cursorHooksPath(home));
  assert.equal(ourStopCount(hooksBefore.hooks.stop), 1);

  const u = await uninstallCursorConfig(home);
  assert.ok(u.removed.includes(cursorHooksPath(home)), "hooks.json listed in removed");

  const hooksAfter = await readJson(cursorHooksPath(home));
  assert.equal(
    ourStopCount(hooksAfter?.hooks?.stop ?? []),
    0,
    "our on-stop entry stripped by uninstall",
  );
});

// ── T-CUR3: postToolUse AskQuestion hook → awaiting_input (dormant until Cursor
//    fixes the tool-hook-skip bug; installed now so it auto-activates upstream) ──

/** True when a direct postToolUse entry is OUR AskQuestion question hook. */
function isOurAskEntry(entry: unknown): boolean {
  const hook = entry as any;
  return (
    typeof hook?.command === "string" &&
    hook.command.includes("--source cursor") &&
    hook.command.includes("@trygocode/notify") &&
    hook.command.includes("awaiting_input")
  );
}

test("T-CUR3: fresh install writes the postToolUse AskQuestion question hook", async () => {
  const home = await tempHome();
  await writeCursorConfig(cursorRuntime, home);

  const hooks = await readJson(cursorHooksPath(home));
  assert.ok(Array.isArray(hooks.hooks.postToolUse), "postToolUse array written");
  const ours = hooks.hooks.postToolUse.filter(isOurAskEntry);
  assert.equal(ours.length, 1, "exactly one of our AskQuestion entries");
  assert.equal(ours[0].matcher, CURSOR_ASK_QUESTION_MATCHER, "scoped to question tools");
  assert.equal(ours[0].command, CURSOR_ASK_QUESTION_COMMAND);
  assert.equal(
    ours[0].hooks,
    undefined,
    "Cursor entries must use direct {command, matcher}; Claude-style nesting invalidates the file",
  );
  // The matcher must cover every name the question tool has shipped under.
  assert.match(CURSOR_ASK_QUESTION_MATCHER, /AskQuestion/);
  assert.match(CURSOR_ASK_QUESTION_MATCHER, /AskUserQuestion/);
  assert.match(CURSOR_ASK_QUESTION_MATCHER, /ask_question/);
  // It fires the QUESTION kind, not finished.
  assert.match(CURSOR_ASK_QUESTION_COMMAND, /--kind awaiting_input/);
});

test("T-CUR3: MERGE preserves the user's own postToolUse groups", async () => {
  const home = await tempHome();
  await fs.mkdir(path.dirname(cursorHooksPath(home)), { recursive: true });
  await fs.writeFile(
    cursorHooksPath(home),
    JSON.stringify({
      version: 1,
      hooks: {
        postToolUse: [{ matcher: "Shell", command: "echo user-audit" }],
      },
    }),
  );
  await writeCursorConfig(cursorRuntime, home);

  const hooks = await readJson(cursorHooksPath(home));
  assert.equal(hooks.hooks.postToolUse.length, 2, "user group + our group");
  const userGroup = hooks.hooks.postToolUse.find((g: any) => g.matcher === "Shell");
  assert.ok(userGroup, "user's Shell group survives");
  assert.equal(userGroup.command, "echo user-audit");
  assert.equal(hooks.hooks.postToolUse.filter(isOurAskEntry).length, 1);
});

test("T-CUR3: idempotent — re-run does not duplicate the question hook", async () => {
  const home = await tempHome();
  await writeCursorConfig(cursorRuntime, home);
  await writeCursorConfig(cursorRuntime, home);
  const hooks = await readJson(cursorHooksPath(home));
  assert.equal(
    hooks.hooks.postToolUse.filter(isOurAskEntry).length,
    1,
    "no duplicate AskQuestion group after re-run",
  );
});

test("T-CUR3: uninstall strips the question hook but keeps user postToolUse groups", async () => {
  const home = await tempHome();
  await fs.mkdir(path.dirname(cursorHooksPath(home)), { recursive: true });
  await fs.writeFile(
    cursorHooksPath(home),
    JSON.stringify({
      version: 1,
      hooks: {
        postToolUse: [{ matcher: "Shell", command: "echo user-audit" }],
      },
    }),
  );
  await writeCursorConfig(cursorRuntime, home);
  await uninstallCursorConfig(home);

  const hooks = await readJson(cursorHooksPath(home));
  assert.equal(
    (hooks?.hooks?.postToolUse ?? []).filter(isOurAskEntry).length,
    0,
    "our AskQuestion group removed",
  );
  const userGroup = (hooks?.hooks?.postToolUse ?? []).find((g: any) => g.matcher === "Shell");
  assert.ok(userGroup, "user's Shell group survives uninstall");
});

test("T-CUR3 regression: re-setup migrates the malformed pre-0.6.5 nested question entry", async () => {
  const home = await tempHome();
  await fs.mkdir(path.dirname(cursorHooksPath(home)), { recursive: true });
  await fs.writeFile(
    cursorHooksPath(home),
    JSON.stringify({
      version: 1,
      hooks: {
        stop: [{ command: CURSOR_STOP_COMMAND }],
        postToolUse: [
          {
            matcher: CURSOR_ASK_QUESTION_MATCHER,
            hooks: [{ type: "command", command: CURSOR_ASK_QUESTION_COMMAND }],
          },
          { matcher: "Shell", command: "echo user-audit" },
        ],
      },
    }),
  );

  await writeCursorConfig(cursorRuntime, home);
  const hooks = await readJson(cursorHooksPath(home));
  assert.equal(hooks.hooks.postToolUse.filter(isOurAskEntry).length, 1);
  assert.equal(
    hooks.hooks.postToolUse.some((entry: any) =>
      Array.isArray(entry?.hooks) &&
      entry.hooks.some((hook: any) => hook?.command === CURSOR_ASK_QUESTION_COMMAND),
    ),
    false,
    "invalid nested legacy entry removed",
  );
  assert.ok(
    hooks.hooks.postToolUse.some((entry: any) => entry.command === "echo user-audit"),
    "unrelated direct user hook preserved",
  );
});

test("T-CUR3: uninstall with ONLY our hooks removes postToolUse cleanly", async () => {
  const home = await tempHome();
  await writeCursorConfig(cursorRuntime, home);
  await uninstallCursorConfig(home);
  const hooks = await readJson(cursorHooksPath(home));
  // Both stop and postToolUse arrays should be gone (only ours were present).
  assert.equal(hooks?.hooks?.postToolUse, undefined, "empty postToolUse removed");
  assert.equal(hooks?.hooks?.stop, undefined, "empty stop removed");
});
