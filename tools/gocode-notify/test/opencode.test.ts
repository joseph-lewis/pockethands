// Tests for the OpenCode config writer (PRD §0 Phase 0, T-OC1/T-OC2/T-OC3). All
// run against a fresh temp HOME so we never touch the real ~/.config/opencode.
// Cover: fresh install (mcp entry + session.idle plugin), MERGE (preserve the
// user's own mcp servers + unrelated top-level keys), idempotency (re-run does
// not duplicate), surgical uninstall (remove exactly ours), and a malformed
// opencode.json surfacing as a write failure (no clobber). A final setup() test
// asserts all three runtimes (Claude + Cursor + OpenCode) get configured in one
// run when all three fixture dirs exist.
import { test, beforeEach, afterEach } from "node:test";
import assert from "node:assert/strict";
import { promises as fs } from "node:fs";
import os from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";
import {
  writeOpenCodeConfig,
  uninstallOpenCodeConfig,
  opencodeConfigPath,
  opencodePluginPath,
  OPENCODE_RUNTIME_NAME,
  OPENCODE_MCP_ENTRY,
  OPENCODE_STOP_COMMAND,
  OPENCODE_ASK_COMMAND,
  MCP_SERVER_NAME,
} from "../src/opencode.js";
import { defaultConfigWriter, setup } from "../src/setup.js";
import { writeCredentials, type Credentials } from "../src/creds.js";
import { claudeSettingsPath } from "../src/claude.js";
import { cursorHooksPath } from "../src/cursor.js";
import type { RuntimeStatus } from "../src/detect.js";
import type { LoginOptions, LoginResult } from "../src/login.js";

// The final setup() test asserts the DEFAULT "configure every detected runtime"
// behaviour. `setup()` honours GOCODE_NOTIFY_SKIP_RUNTIMES from the ambient
// process env (the duplicate-ping opt-out), so a developer who exports it in
// their shell (e.g. SKIP "Claude Code" on a Cursor-only Mac) would otherwise
// see this test spuriously fail. Neutralise it around every test for hermetic
// runs, restoring the original value afterward.
let _savedSkipRuntimes: string | undefined;
beforeEach(() => {
  _savedSkipRuntimes = process.env.GOCODE_NOTIFY_SKIP_RUNTIMES;
  delete process.env.GOCODE_NOTIFY_SKIP_RUNTIMES;
});
afterEach(() => {
  if (_savedSkipRuntimes === undefined) {
    delete process.env.GOCODE_NOTIFY_SKIP_RUNTIMES;
  } else {
    process.env.GOCODE_NOTIFY_SKIP_RUNTIMES = _savedSkipRuntimes;
  }
});

async function tempHome(): Promise<{ home: string }> {
  return { home: await fs.mkdtemp(path.join(os.tmpdir(), "gocode-opencode-")) };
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

// A runtime with an empty configPath so the writer resolves the dir from HOME —
// keeping it in lockstep with uninstall (which also resolves from HOME).
const opencodeRuntime: RuntimeStatus = {
  name: OPENCODE_RUNTIME_NAME,
  detected: true,
  configPath: "",
  configWritten: false,
};

test("fresh install writes the mcp entry (OpenCode shape) and the session.idle plugin", async () => {
  const home = await tempHome();
  const r = await writeOpenCodeConfig(opencodeRuntime, home);

  assert.equal(r.runtime, OPENCODE_RUNTIME_NAME);
  assert.equal(r.skipped, false);
  assert.notEqual(r.failed, true);

  const configFile = await opencodeConfigPath(undefined, home);
  const pluginFile = await opencodePluginPath(undefined, home);
  assert.deepEqual(r.written, [configFile, pluginFile]);

  // opencode.json carries our entry in OpenCode's distinct shape: a `type`,
  // a single `command` ARRAY (binary + args), and `enabled`.
  const config = await readJson(configFile);
  assert.deepEqual(config.mcp[MCP_SERVER_NAME], {
    type: "local",
    command: ["npx", "-y", "@trygocode/notify", "mcp"],
    enabled: true,
  });
  // It must NOT use the Claude/Cursor `{ command, args }` shape (the deepEqual
  // above already proves the exact key set — no `args`).
  assert.equal("args" in config.mcp[MCP_SERVER_NAME], false);

  // The plugin subscribes to session.idle AND session.status (the modern,
  // non-deprecated end-of-turn signal) and fires `on-stop --source opencode`.
  const plugin = await fs.readFile(pluginFile, "utf8");
  assert.match(plugin, /session\.idle/);
  assert.match(plugin, /session\.status/,
    "plugin must also listen to session.status (session.idle is deprecated in newer OpenCode)");
  assert.match(plugin, /on-stop --source opencode/);
  assert.ok(plugin.includes(OPENCODE_STOP_COMMAND), "plugin shells out to the stop command");
  assert.match(plugin, /\|\| true/, "command is fire-and-forget");
  // REGRESSION (2026-06-04): the plugin must invoke the CLI through
  // `npx -y @trygocode/notify …`, NEVER a bare `gocode-notify` binary. OpenCode
  // spawns the plugin from a detached child that doesn't inherit a login PATH,
  // so a bare binary fails "command not found" and the phone ping is silently
  // lost — exactly the bug fixed in @trygocode/sync. The literal string
  // `gocode-notify` still appears in the file HEADER (managed-by comment), so we
  // assert specifically on the COMMAND, not the whole file.
  // `@latest` REQUIRED so the plugin self-updates (bare npx caches forever —
  // npm/cli#6664).
  assert.match(
    OPENCODE_STOP_COMMAND,
    /^npx -y @trygocode\/notify@latest on-stop --source opencode/,
    "OpenCode plugin must call the CLI via npx @latest, not a bare/unpinned binary",
  );
  assert.ok(
    !/(^|\s)gocode-notify\s/.test(OPENCODE_STOP_COMMAND),
    "OpenCode stop command must not invoke a bare gocode-notify binary",
  );
});

test("MERGE preserves the user's existing mcp servers and unrelated top-level keys", async () => {
  const home = await tempHome();
  const configFile = await opencodeConfigPath(undefined, home);
  await fs.mkdir(path.dirname(configFile), { recursive: true });
  await fs.writeFile(
    configFile,
    JSON.stringify({
      $schema: "https://opencode.ai/config.json",
      theme: "tokyonight",
      mcp: {
        "user-server": { type: "local", command: ["user-cmd"], enabled: true },
      },
    }),
  );

  await writeOpenCodeConfig(opencodeRuntime, home);

  const config = await readJson(configFile);
  assert.equal(config.$schema, "https://opencode.ai/config.json", "unrelated key preserved");
  assert.equal(config.theme, "tokyonight", "unrelated key preserved");
  assert.deepEqual(
    config.mcp["user-server"],
    { type: "local", command: ["user-cmd"], enabled: true },
    "user's own mcp server preserved",
  );
  assert.ok(config.mcp[MCP_SERVER_NAME], "our mcp entry added alongside the user's");
});

test("install is idempotent: re-running does not duplicate our entries", async () => {
  const home = await tempHome();
  const configFile = await opencodeConfigPath(undefined, home);
  const pluginFile = await opencodePluginPath(undefined, home);

  await writeOpenCodeConfig(opencodeRuntime, home);
  const config1 = await readJson(configFile);
  const plugin1 = await fs.readFile(pluginFile, "utf8");
  await writeOpenCodeConfig(opencodeRuntime, home);
  const config2 = await readJson(configFile);
  const plugin2 = await fs.readFile(pluginFile, "utf8");

  assert.deepEqual(config2, config1, "opencode.json byte-identical after re-run");
  assert.equal(plugin2, plugin1, "plugin byte-identical after re-run");
  assert.equal(Object.keys(config2.mcp).length, 1, "exactly one mcp server (ours)");
});

test("uninstall removes EXACTLY our mcp entry and our plugin file, preserving the user's", async () => {
  const home = await tempHome();
  const configFile = await opencodeConfigPath(undefined, home);
  const pluginFile = await opencodePluginPath(undefined, home);
  await fs.mkdir(path.dirname(configFile), { recursive: true });
  await fs.writeFile(
    configFile,
    JSON.stringify({
      theme: "tokyonight",
      mcp: { "user-server": { type: "local", command: ["user-cmd"], enabled: true } },
    }),
  );
  // A user-authored plugin file that must NOT be touched.
  const userPlugin = path.join(path.dirname(pluginFile), "user-plugin.js");
  await fs.mkdir(path.dirname(pluginFile), { recursive: true });
  await fs.writeFile(userPlugin, "export const Mine = async () => ({});\n");

  await writeOpenCodeConfig(opencodeRuntime, home);
  assert.ok(await exists(pluginFile), "our plugin written");

  const u = await uninstallOpenCodeConfig(home);
  assert.ok(u.removed.includes(configFile), "opencode.json edited");
  assert.ok(u.removed.includes(pluginFile), "our plugin removed");

  const config = await readJson(configFile);
  assert.equal(config.mcp[MCP_SERVER_NAME], undefined, "our mcp entry removed");
  assert.deepEqual(
    config.mcp["user-server"],
    { type: "local", command: ["user-cmd"], enabled: true },
    "user's mcp server survives",
  );
  assert.equal(config.theme, "tokyonight", "unrelated key preserved");

  assert.equal(await exists(pluginFile), false, "our plugin file gone");
  assert.ok(await exists(userPlugin), "user's plugin file untouched");
});

test("uninstall of a config that held ONLY our mcp entry drops the mcp object", async () => {
  const home = await tempHome();
  const configFile = await opencodeConfigPath(undefined, home);
  await writeOpenCodeConfig(opencodeRuntime, home); // only our entry exists
  await uninstallOpenCodeConfig(home);

  const config = await readJson(configFile);
  assert.equal(config.mcp, undefined, "empty mcp object removed");
});

test("uninstall is a clean no-op when nothing was installed", async () => {
  const home = await tempHome();
  const u = await uninstallOpenCodeConfig(home);
  assert.deepEqual(u.removed, []);
  assert.notEqual(u.failed, true);
  assert.match(u.detail, /no gocode-notify entries/);
});

test("uninstall is idempotent (second run finds nothing left to remove)", async () => {
  const home = await tempHome();
  await writeOpenCodeConfig(opencodeRuntime, home);
  await uninstallOpenCodeConfig(home);
  const second = await uninstallOpenCodeConfig(home);
  assert.deepEqual(second.removed, []);
});

test("a malformed opencode.json surfaces as a write failure (no clobber)", async () => {
  const home = await tempHome();
  const configFile = await opencodeConfigPath(undefined, home);
  await fs.mkdir(path.dirname(configFile), { recursive: true });
  await fs.writeFile(configFile, "{not valid json");

  const r = await writeOpenCodeConfig(opencodeRuntime, home);
  assert.equal(r.failed, true);
  assert.deepEqual(r.written, [], "nothing written when the parse fails");
  // The user's (broken) file is left untouched rather than overwritten.
  assert.equal(await fs.readFile(configFile, "utf8"), "{not valid json");
});

test("defaultConfigWriter routes OpenCode to writeOpenCodeConfig", async () => {
  const home = await tempHome();
  const r = await defaultConfigWriter(opencodeRuntime, home);
  assert.equal(r.runtime, OPENCODE_RUNTIME_NAME);
  assert.equal(r.skipped, false);
  assert.ok(r.written.length >= 2, "opencode.json + plugin written");
  assert.ok(await exists(await opencodeConfigPath(undefined, home)));
  assert.ok(await exists(await opencodePluginPath(undefined, home)));
});

// ── setup() integration: all three runtimes configured in one run ────────────

function spyPair(result: LoginResult): {
  impl: (o: LoginOptions) => Promise<LoginResult>;
} {
  return { impl: async () => result };
}

const okPair: LoginResult = {
  ok: true,
  credentials: {
    api_key: "gck_freshkey000000000000000000000",
    server: "https://oh.jeltechsolutions.com",
    user_id: "github:999",
    label: "fresh",
  },
};

test("setup() configures Claude + Cursor + OpenCode when all three dirs exist", async () => {
  const home = await tempHome();
  // Pre-pair so setup skips the network, and create the three runtime dirs so the
  // REAL detector finds all three (no detect stub — exercise the real wiring).
  const creds: Credentials = {
    api_key: "gck_testkey0000000000000000000000",
    server: "https://creds.invalid",
    user_id: "github:123",
    label: "test",
  };
  await writeCredentials(creds, home);
  await fs.mkdir(path.join(home.home, ".claude"), { recursive: true });
  await fs.mkdir(path.join(home.home, ".cursor"), { recursive: true });
  await fs.mkdir(path.join(home.home, ".config", "opencode"), { recursive: true });

  const result = await setup({
    home: home.home,
    pairImpl: spyPair(okPair).impl,
    // no detectImpl, no writeConfig → real detector + real defaultConfigWriter.
  });

  assert.equal(result.ok, true);
  const configured = result.configs.filter((c) => !c.failed && !c.skipped).map((c) => c.runtime);
  for (const name of ["Claude Code", "Cursor", OPENCODE_RUNTIME_NAME]) {
    assert.ok(configured.includes(name), `${name} configured in one setup() run`);
  }

  // All three runtimes actually wrote their config files under the temp HOME.
  assert.ok(await exists(claudeSettingsPath(home)), "Claude settings.json written");
  assert.ok(await exists(cursorHooksPath(home)), "Cursor hooks.json written");
  const opencodeConfig = await readJson(await opencodeConfigPath(undefined, home));
  assert.ok(opencodeConfig.mcp[MCP_SERVER_NAME], "OpenCode mcp.gocode-notify written");
  assert.ok(await exists(await opencodePluginPath(undefined, home)), "OpenCode plugin written");
});

// Reference OPENCODE_MCP_ENTRY so a drift in its shape is caught at compile time.
test("OPENCODE_MCP_ENTRY is the documented OpenCode shape", () => {
  assert.equal(OPENCODE_MCP_ENTRY.type, "local");
  assert.deepEqual([...OPENCODE_MCP_ENTRY.command], ["npx", "-y", "@trygocode/notify", "mcp"]);
  assert.equal(OPENCODE_MCP_ENTRY.enabled, true);
});

// ── Behavioural: the GENERATED plugin loads + fires on the right events ───────
//
// The "Cursor pings me, OpenCode doesn't" bug was an EVENT problem: the plugin
// only listened to `session.idle`, which newer OpenCode deprecated/stopped
// emitting in the GUI. We can't easily intercept the plugin's
// `import { spawn } from "node:child_process"` (node --test has no module-mock
// without an experimental flag we don't want to flip for the whole suite), so
// we prove the FIX two complementary ways:
//   1. Unit-test the exported `opencodeStatusIsIdle` predicate directly (the
//      decision that decides whether a `session.status` means end-of-turn).
//   2. Load the generated plugin for real and drive its handler — `spawn` runs
//      the real (harmless, `|| true`) command but we only assert that the
//      handler is callable and never throws on the relevant events. The
//      "did it FIRE" decision is fully covered by (1) + the debounce test that
//      counts via a real spawn whose command we make a no-op.

import { opencodeStatusIsIdle } from "../src/opencode.js";

test("opencodeStatusIsIdle: string idle/done/complete/finish → true", () => {
  for (const s of ["idle", "Idle", "DONE", "complete", "finished", "task done"]) {
    assert.equal(opencodeStatusIsIdle(s), true, `${s} should be idle`);
  }
});

test("opencodeStatusIsIdle: busy/working/running/active/streaming/pending → false", () => {
  for (const s of ["busy", "working", "running", "active", "streaming", "pending"]) {
    assert.equal(opencodeStatusIsIdle(s), false, `${s} must NOT be idle`);
  }
});

test("opencodeStatusIsIdle: object shapes {type|state|status} are read", () => {
  assert.equal(opencodeStatusIsIdle({ type: "idle" }), true);
  assert.equal(opencodeStatusIsIdle({ state: "done" }), true);
  assert.equal(opencodeStatusIsIdle({ status: "complete" }), true);
  assert.equal(opencodeStatusIsIdle({ type: "busy" }), false);
  assert.equal(opencodeStatusIsIdle({ state: "working" }), false);
});

test("opencodeStatusIsIdle: null/empty/unknown → false (never a false ping)", () => {
  assert.equal(opencodeStatusIsIdle(null), false);
  assert.equal(opencodeStatusIsIdle(undefined), false);
  assert.equal(opencodeStatusIsIdle(""), false);
  assert.equal(opencodeStatusIsIdle({}), false);
  assert.equal(opencodeStatusIsIdle(42), false);
});

test("generated plugin inlines the SAME idle keywords as opencodeStatusIsIdle (parity)", async () => {
  const home = await tempHome();
  const pluginFile = await opencodePluginPath(undefined, home);
  await writeOpenCodeConfig(opencodeRuntime, home);
  const plugin = await fs.readFile(pluginFile, "utf8");
  // The plugin must reject busy-ish states and accept idle-ish ones — the same
  // contract opencodeStatusIsIdle enforces. Guards against the two drifting.
  for (const kw of ["busy", "work", "run", "idle", "done", "complete", "finish"]) {
    assert.ok(plugin.includes(kw), `plugin statusIsIdle must reference "${kw}"`);
  }
  // And it must debounce (so idle+status for one turn don't double-fire).
  assert.match(plugin, /DEDUPE_MS/, "plugin must debounce duplicate end-of-turn events");
  assert.match(plugin, /lastFiredAt/, "plugin must track per-session last-fire");
});

test("generated plugin loads as a module and its handler tolerates every event without throwing", async () => {
  const home = await tempHome();
  const pluginFile = await opencodePluginPath(undefined, home);
  await writeOpenCodeConfig(opencodeRuntime, home);
  const url = `${pathToFileURL(pluginFile).href}?t=${Date.now()}-${Math.random()}`;
  const mod: any = await import(url);
  const plugin = await mod.GocodeNotify();
  assert.equal(typeof plugin.event, "function", "plugin exports an event handler");
  // Drive only NON-firing events here so the test never spawns a real
  // `npx … on-stop` (which would attempt a live notification). The firing
  // DECISION is covered by the opencodeStatusIsIdle unit tests; this test just
  // proves the generated module imports cleanly and its handler is defensive.
  const nonFiringEvents = [
    { type: "session.status", properties: { sessionID: "z2", status: "busy" } },
    { type: "session.status", properties: { sessionID: "z3", status: { state: "working" } } },
    { type: "message.updated", properties: {} },
    { type: "file.edited", properties: { file: "x" } },
    { type: "session.error", properties: { error: {} } },
    { type: "session.status", properties: {} }, // missing status → no fire
    null, // defensive: a null event must not crash the handler
    {}, // defensive: an event with no type
  ];
  for (const event of nonFiringEvents) {
    await assert.doesNotReject(async () => plugin.event({ event }));
  }
});

// ── QUESTION detection: permission.asked / permission.updated → awaiting_input ──
//
// OpenCode (unlike Cursor) genuinely exposes a "the agent needs the user" signal
// via permission events. The plugin must map those to a `awaiting_input` ping so
// a real question surfaces as a QUESTION, not a misleading `finished`.

test("OPENCODE_ASK_COMMAND fires the QUESTION kind via npx @latest, fire-and-forget", () => {
  assert.match(OPENCODE_ASK_COMMAND, /--kind awaiting_input/, "fires the question kind");
  assert.match(OPENCODE_ASK_COMMAND, /--source opencode/);
  assert.match(OPENCODE_ASK_COMMAND, /Agent needs you/, "uses the standard question title");
  assert.match(
    OPENCODE_ASK_COMMAND,
    /^npx -y @trygocode\/notify@latest send --kind awaiting_input --source opencode/,
    "question command must call the CLI via npx @latest, not a bare binary",
  );
  assert.match(OPENCODE_ASK_COMMAND, /\|\| true/, "question command is fire-and-forget");
  assert.ok(
    !/(^|\s)gocode-notify\s/.test(OPENCODE_ASK_COMMAND),
    "question command must not invoke a bare gocode-notify binary",
  );
  // Distinct dedupe-key so the question ping never collides with the idle ping.
  assert.match(OPENCODE_ASK_COMMAND, /--dedupe-key opencode-permission/);
});

test("generated plugin fires the ASK command ONLY on permission.asked (the asking edge)", async () => {
  const home = await tempHome();
  const pluginFile = await opencodePluginPath(undefined, home);
  await writeOpenCodeConfig(opencodeRuntime, home);
  const plugin = await fs.readFile(pluginFile, "utf8");
  // It must FIRE on permission.asked (the moment the agent raises a request).
  assert.match(plugin, /event\.type === "permission\.asked"/, "plugin fires on permission.asked");
  // It must NOT fire on permission.updated / permission.replied — those also fire
  // AFTER the user answers and would re-ping a resolved question (Sentinel finding
  // trca5kuh: false post-answer 'Agent needs you'). We assert there is no
  // event-type CHECK for them (the names may still appear in explanatory comments).
  assert.ok(
    !/event\.type\s*===\s*["']permission\.updated["']/.test(plugin),
    "plugin must NOT have an event-type check for permission.updated (fires after the user answers)",
  );
  assert.ok(
    !/event\.type\s*===\s*["']permission\.replied["']/.test(plugin),
    "plugin must NOT have an event-type check for permission.replied (post-answer)",
  );
  // The command is embedded via JSON.stringify (it contains quotes around the
  // title), so the verbatim string is the JSON-encoded form.
  assert.ok(
    plugin.includes(JSON.stringify(OPENCODE_ASK_COMMAND)),
    "plugin shells out to the awaiting_input question command",
  );
  // Question events use a SEPARATE per-session debounce so a permission request
  // is not suppressed by a recent end-of-turn ping (different event class).
  assert.match(plugin, /lastAskedAt/, "plugin tracks question events separately from idle");
});

test("generated plugin handler tolerates NON-firing permission events without throwing", async () => {
  const home = await tempHome();
  const pluginFile = await opencodePluginPath(undefined, home);
  await writeOpenCodeConfig(opencodeRuntime, home);
  const url = `${pathToFileURL(pluginFile).href}?t=${Date.now()}-${Math.random()}`;
  const mod: any = await import(url);
  const plugin = await mod.GocodeNotify();
  // We deliberately drive ONLY events the handler does NOT fire on, so the test
  // never spawns a live `npx … send` notification. `permission.updated` /
  // `permission.replied` / `permission.created` are NOT in our fire set (only
  // `permission.asked` is); the FIRING path is proven by the string-level
  // assertions above (command + debounce wiring), matching how the end-of-turn
  // firing decision is covered by opencodeStatusIsIdle rather than a live spawn.
  const nonFiringEvents = [
    { type: "permission.updated", properties: { sessionID: "p0" } },
    { type: "permission.replied", properties: { sessionID: "p1" } },
    { type: "permission.created", properties: { sessionID: "p2" } },
  ];
  for (const event of nonFiringEvents) {
    await assert.doesNotReject(async () => plugin.event({ event }));
  }
});
