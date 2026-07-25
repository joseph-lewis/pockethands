// Tests for `gocode-notify doctor` (gatherDoctor / formatDoctor / cmdDoctor):
// PRD §8.6 R10 / T-COV4.  Each check is independently verifiable via injectable
// deps (HOME, PATH, fetch) — no real network or real home dir is touched.
import { test } from "node:test";
import assert from "node:assert/strict";
import { promises as fs } from "node:fs";
import os from "node:os";
import path from "node:path";
import { writeCredentials, type Credentials } from "../src/creds.js";
import {
  gatherDoctor,
  formatDoctor,
  UNPAIRED_WARNING,
  type DoctorReport,
} from "../src/doctor.js";
import { cmdDoctor } from "../src/cli.js";

// ─── Fixtures ────────────────────────────────────────────────────────────────

async function tempHome(): Promise<string> {
  return fs.mkdtemp(path.join(os.tmpdir(), "gocode-doctor-"));
}

async function pair(home: string, server = "https://doctor.invalid"): Promise<void> {
  const creds: Credentials = {
    api_key: "gck_doctortestkey0000000000000000",
    server,
    user_id: "github:42",
    label: "Test Machine",
  };
  await writeCredentials(creds, { home });
}

/** A fetch stub that always resolves with the given status. */
function okFetch(status = 200): typeof fetch {
  return (async () => new Response("", { status })) as unknown as typeof fetch;
}

/** A fetch stub that always rejects (simulates an unreachable host). */
function deadFetch(): typeof fetch {
  return (async () => {
    throw new Error("ECONNREFUSED");
  }) as unknown as typeof fetch;
}

/** Write a minimal Claude settings.json with our Stop hook. */
async function writeClaudeStopHook(home: string): Promise<void> {
  const claudeDir = path.join(home, ".claude");
  await fs.mkdir(claudeDir, { recursive: true });
  const settings = {
    hooks: {
      Stop: [
        {
          matcher: "",
          hooks: [
            {
              type: "command",
              command:
                "npx -y @trygocode/notify on-stop --source claude_code --dedupe-key test || true",
            },
          ],
        },
      ],
    },
  };
  await fs.writeFile(path.join(claudeDir, "settings.json"), JSON.stringify(settings));
}

/** Write a minimal Claude settings.json with our Notification hook. */
async function writeClaudeNotifyHook(home: string): Promise<void> {
  const claudeDir = path.join(home, ".claude");
  await fs.mkdir(claudeDir, { recursive: true });
  const existing = await fs.readFile(path.join(claudeDir, "settings.json"), "utf8").catch(() => "{}");
  const settings = JSON.parse(existing);
  settings.hooks = settings.hooks ?? {};
  settings.hooks.Notification = [
    {
      matcher: "",
      hooks: [
        {
          type: "command",
          command:
            "npx -y @trygocode/notify send --kind awaiting_input --source claude_code || true",
        },
      ],
    },
  ];
  await fs.writeFile(path.join(claudeDir, "settings.json"), JSON.stringify(settings));
}

/** Write a minimal Cursor hooks.json with our stop hook. */
async function writeCursorStopHook(home: string): Promise<void> {
  const cursorDir = path.join(home, ".cursor");
  await fs.mkdir(cursorDir, { recursive: true });
  const hooks = {
    version: 1,
    stop: [
      {
        command:
          "npx -y @trygocode/notify on-stop --source cursor --dedupe-key test || true",
      },
    ],
  };
  await fs.writeFile(path.join(cursorDir, "hooks.json"), JSON.stringify(hooks));
}

/** Build a fake PATH dir containing a `gocode-notify` binary. */
async function makeFakePathDir(home: string): Promise<string> {
  const binDir = path.join(home, "fake-bin");
  await fs.mkdir(binDir, { recursive: true });
  await fs.writeFile(path.join(binDir, "gocode-notify"), "#!/bin/sh\necho ok");
  return binDir;
}

// ─── check: paired ────────────────────────────────────────────────────────────

test("doctor: paired check fails when no credentials exist", async () => {
  const home = await tempHome();
  const report = await gatherDoctor({ home, fetchImpl: okFetch(), pathEnv: "" });
  const check = report.checks.find((c) => c.key === "paired")!;
  assert.equal(check.ok, false);
  assert.ok(check.fixCmd?.includes("gocode-notify login"), "fix cmd should suggest login");
});

test("doctor: paired check passes when credentials are present", async () => {
  const home = await tempHome();
  await pair(home);
  const report = await gatherDoctor({ home, fetchImpl: okFetch(), pathEnv: "" });
  const check = report.checks.find((c) => c.key === "paired")!;
  assert.equal(check.ok, true);
  assert.match(check.detail, /github:42/);
  assert.equal(check.fixCmd, undefined);
});

// ─── check: server ────────────────────────────────────────────────────────────

test("doctor: server check passes when probe returns any HTTP status", async () => {
  const home = await tempHome();
  const report = await gatherDoctor({ home, fetchImpl: okFetch(404), pathEnv: "" });
  const check = report.checks.find((c) => c.key === "server")!;
  assert.equal(check.ok, true);
});

test("doctor: server check fails when server is unreachable", async () => {
  const home = await tempHome();
  const report = await gatherDoctor({ home, fetchImpl: deadFetch(), pathEnv: "" });
  const check = report.checks.find((c) => c.key === "server")!;
  assert.equal(check.ok, false);
  assert.ok(check.fixCmd, "failing server check must have a fix command");
});

// ─── check: Claude Code hooks ─────────────────────────────────────────────────

test("doctor: claude-stop check fails when settings.json absent", async () => {
  const home = await tempHome();
  const report = await gatherDoctor({ home, fetchImpl: okFetch(), pathEnv: "" });
  const check = report.checks.find((c) => c.key === "hook:claude-stop")!;
  assert.equal(check.ok, false);
  assert.equal(check.fixCmd, "gocode-notify setup");
});

test("doctor: claude-stop check passes when hook is present", async () => {
  const home = await tempHome();
  await writeClaudeStopHook(home);
  const report = await gatherDoctor({ home, fetchImpl: okFetch(), pathEnv: "" });
  const check = report.checks.find((c) => c.key === "hook:claude-stop")!;
  assert.equal(check.ok, true);
  assert.equal(check.fixCmd, undefined);
});

test("doctor: GoCode Sync Stop hook cannot impersonate GoCode Notify", async () => {
  const home = await tempHome();
  const claudeDir = path.join(home, ".claude");
  await fs.mkdir(claudeDir, { recursive: true });
  await fs.writeFile(
    path.join(claudeDir, "settings.json"),
    JSON.stringify({
      hooks: {
        Stop: [
          {
            hooks: [
              {
                type: "command",
                command:
                  'npx -y @trygocode/sync@latest on-sync --source claude_code --session "$CLAUDE_SESSION_ID" --stdin || true',
              },
            ],
          },
        ],
      },
    }),
  );

  const report = await gatherDoctor({ home, fetchImpl: okFetch(), pathEnv: "" });
  assert.equal(
    report.checks.find((c) => c.key === "hook:claude-stop")?.ok,
    false,
    "@trygocode/sync shares the source token but is not a Notify Stop hook",
  );
});

test("doctor: claude-notification check fails when hook absent", async () => {
  const home = await tempHome();
  await writeClaudeStopHook(home); // only stop, not notification
  const report = await gatherDoctor({ home, fetchImpl: okFetch(), pathEnv: "" });
  const check = report.checks.find((c) => c.key === "hook:claude-notification")!;
  assert.equal(check.ok, false);
});

test("doctor: claude-notification check passes when hook is present", async () => {
  const home = await tempHome();
  await writeClaudeStopHook(home);
  await writeClaudeNotifyHook(home);
  const report = await gatherDoctor({ home, fetchImpl: okFetch(), pathEnv: "" });
  const check = report.checks.find((c) => c.key === "hook:claude-notification")!;
  assert.equal(check.ok, true);
});

// ─── check: Cursor stop hook ──────────────────────────────────────────────────

test("doctor: cursor-stop check fails when hooks.json absent", async () => {
  const home = await tempHome();
  const report = await gatherDoctor({ home, fetchImpl: okFetch(), pathEnv: "" });
  const check = report.checks.find((c) => c.key === "hook:cursor-stop")!;
  assert.equal(check.ok, false);
  assert.equal(check.fixCmd, "gocode-notify setup");
});

test("doctor: cursor-stop check passes when hook is present (top-level stop schema)", async () => {
  const home = await tempHome();
  await writeCursorStopHook(home);
  const report = await gatherDoctor({ home, fetchImpl: okFetch(), pathEnv: "" });
  const check = report.checks.find((c) => c.key === "hook:cursor-stop")!;
  assert.equal(check.ok, true);
  assert.equal(check.fixCmd, undefined);
});

test("doctor: cursor-stop check passes with the REAL nested { hooks: { stop } } schema", async () => {
  // Regression for the 2026-06-20 false-negative: Cursor's actual hooks.json
  // nests events under a top-level `hooks` key, but the doctor used to read
  // `cursorHooks.stop` at the top level → reported "hook not found" even when
  // the hook was correctly installed. This writes the real nested shape.
  const home = await tempHome();
  const cursorDir = path.join(home, ".cursor");
  await fs.mkdir(cursorDir, { recursive: true });
  const hooks = {
    version: 1,
    hooks: {
      stop: [
        { command: "./hooks/goal-stop.sh", loop_limit: 100 },
        {
          command:
            "npx -y @trygocode/notify@latest on-stop --source cursor --dedupe-key cursor-stop || true",
        },
      ],
    },
  };
  await fs.writeFile(path.join(cursorDir, "hooks.json"), JSON.stringify(hooks));

  const report = await gatherDoctor({ home, fetchImpl: okFetch(), pathEnv: "" });
  const check = report.checks.find((c) => c.key === "hook:cursor-stop")!;
  assert.equal(check.ok, true, "nested hooks.stop schema must be detected");
  assert.equal(check.fixCmd, undefined);
});

test("doctor: cursor-stop check passes with a MIXED config (top-level stop + nested hooks)", async () => {
  // Mixed config: a nested `hooks` object exists for OTHER events, but the
  // notify stop hook lives at the top-level `stop`. The detector must scan
  // BOTH locations so this isn't a false negative.
  const home = await tempHome();
  const cursorDir = path.join(home, ".cursor");
  await fs.mkdir(cursorDir, { recursive: true });
  const hooks = {
    version: 1,
    hooks: {
      sessionStart: [{ command: "./hooks/goal-session-start.sh" }],
    },
    stop: [
      {
        command:
          "npx -y @trygocode/notify@latest on-stop --source cursor --dedupe-key cursor-stop || true",
      },
    ],
  };
  await fs.writeFile(path.join(cursorDir, "hooks.json"), JSON.stringify(hooks));

  const report = await gatherDoctor({ home, fetchImpl: okFetch(), pathEnv: "" });
  const check = report.checks.find((c) => c.key === "hook:cursor-stop")!;
  assert.equal(check.ok, true, "top-level stop must be detected even with a nested hooks object");
  assert.equal(check.fixCmd, undefined);
});

// ─── check: PATH ──────────────────────────────────────────────────────────────

test("doctor: path check fails when gocode-notify not on PATH", async () => {
  const home = await tempHome();
  const report = await gatherDoctor({ home, fetchImpl: okFetch(), pathEnv: "" });
  const check = report.checks.find((c) => c.key === "path")!;
  assert.equal(check.ok, false);
  assert.ok(check.fixCmd, "PATH fix command must be present");
});

test("doctor: path check passes when gocode-notify is on PATH", async () => {
  const home = await tempHome();
  const binDir = await makeFakePathDir(home);
  const report = await gatherDoctor({ home, fetchImpl: okFetch(), pathEnv: binDir });
  const check = report.checks.find((c) => c.key === "path")!;
  assert.equal(check.ok, true);
  assert.equal(check.fixCmd, undefined);
});

// ─── formatDoctor ──────────────────────────────────────────────────────────────

test("doctor: formatDoctor renders check marks and labels", () => {
  const report: DoctorReport = {
    checks: [
      { key: "paired", label: "Paired?", ok: true, detail: "paired as github:1 (Lbl)" },
      { key: "server", label: "Server reachable?", ok: false, detail: "timeout", fixCmd: "# fix" },
    ],
  };
  const out = formatDoctor(report).join("\n");
  assert.match(out, /✓ Paired\?/);
  assert.match(out, /✗ Server reachable\?/);
  assert.match(out, /Fix: # fix/);
});

test("doctor: formatDoctor surfaces UNPAIRED_WARNING when not paired (T-COV1)", () => {
  const report: DoctorReport = {
    checks: [
      { key: "paired", label: "Paired?", ok: false, detail: "not paired", fixCmd: "gocode-notify login" },
    ],
  };
  const out = formatDoctor(report).join("\n");
  assert.ok(
    out.includes(UNPAIRED_WARNING),
    `formatDoctor must include the unpaired warning:\n  expected: ${UNPAIRED_WARNING}\n  got: ${out}`,
  );
});

test("doctor: formatDoctor does NOT show UNPAIRED_WARNING when paired", () => {
  const report: DoctorReport = {
    checks: [
      { key: "paired", label: "Paired?", ok: true, detail: "paired as github:1 (Lbl)" },
    ],
  };
  const out = formatDoctor(report).join("\n");
  assert.ok(!out.includes(UNPAIRED_WARNING), "warning must not appear when paired");
});

test("doctor: formatDoctor shows 'All checks passed' when all ok", () => {
  const report: DoctorReport = {
    checks: [
      { key: "paired", label: "Paired?", ok: true, detail: "ok" },
    ],
  };
  const out = formatDoctor(report).join("\n");
  assert.match(out, /All checks passed/);
});

test("doctor: formatDoctor shows failure summary when any check fails", () => {
  const report: DoctorReport = {
    checks: [
      { key: "paired", label: "Paired?", ok: false, detail: "not paired", fixCmd: "gocode-notify login" },
    ],
  };
  const out = formatDoctor(report).join("\n");
  assert.match(out, /Some checks failed/);
});

// ─── cmdDoctor ─────────────────────────────────────────────────────────────────

test("doctor: cmdDoctor always exits 0 (informational — never a gate)", async () => {
  const home = await tempHome();
  // Silence console.log for this test
  const origLog = console.log;
  console.log = () => {};
  try {
    const code = await cmdDoctor([], { home, fetchImpl: deadFetch(), pathEnv: "" });
    assert.equal(code, 0, "doctor must always exit 0");
  } finally {
    console.log = origLog;
  }
});

test("doctor: cmdDoctor report contains all 5 expected check keys", async () => {
  const home = await tempHome();
  const report = await gatherDoctor({ home, fetchImpl: okFetch(), pathEnv: "" });
  const keys = report.checks.map((c) => c.key);
  assert.ok(keys.includes("paired"), "must have 'paired' check");
  assert.ok(keys.includes("server"), "must have 'server' check");
  assert.ok(keys.includes("hook:claude-stop"), "must have 'hook:claude-stop' check");
  assert.ok(keys.includes("hook:claude-notification"), "must have 'hook:claude-notification' check");
  assert.ok(keys.includes("hook:cursor-stop"), "must have 'hook:cursor-stop' check");
  assert.ok(keys.includes("path"), "must have 'path' check");
});
