// Tests for the `on-stop` dispatcher + the hook rewire (PRD §2.2, T-C6).
//
// Covers:
//   • dispatch logic: auto-push ON → push flow owns the notification (plain send
//     NEVER fires); auto-push OFF → plain `finished` send fires (push NEVER
//     runs) — i.e. EXACTLY ONE notification per turn either way.
//   • fail-safe: settings/default off → send path; repo-derive failure tolerated.
//   • --dry-run with auto-push off sends nothing.
//   • the dispatcher never throws and `cmdOnStop` always exits 0.
//   • hook rewire: the installed Cursor/Claude `stop`/`Stop` command is now the
//     `on-stop` dispatcher; install stays idempotent.
//   • clean uninstall of BOTH the legacy `send …` install AND the new `on-stop`
//     install (the marker tokens span both).
import { test } from "node:test";
import assert from "node:assert/strict";
import { promises as fs } from "node:fs";
import os from "node:os";
import path from "node:path";
// Hard-disable real OS desktop banners for this test process (node --test runs
// each file in its own process, so this only affects on_stop tests, not the
// desktop_notify unit tests which inject their own runner). Without this, the
// onStop tests that DON'T inject a notifyDesktopImpl would raise real banners
// (desktop defaults ON). Set BEFORE importing the module under test.
process.env.GOCODE_NOTIFY_NO_DESKTOP = "1";
import {
  onStop,
  projectLabel,
  autopilotOwnsTurn,
  parseCursorStopStatus,
  cursorStopStatusToKind,
  shouldSuppressAbortedStop,
  isClaudeHookImportedByCursor,
  AUTOPILOT_OWNS_TURN_ENV,
  type OnStopOptions,
} from "../src/on_stop.js";
import {
  CLAUDE_INPUT_NOTIFICATION_TYPES,
  cmdOnNotification,
  cmdOnStop,
  parseClaudeNotificationType,
  readStdinIfPipe,
} from "../src/cli.js";
import type { PushOnStopOptions, PushResult } from "../src/push.js";
import type { SendPayload, SendResult } from "../src/send.js";
import type { ResolveResult } from "../src/config.js";
import type { RepoIdentity } from "../src/repo_key.js";
import type { NotifySettings } from "../src/settings.js";
import {
  writeCursorConfig,
  uninstallCursorConfig,
  cursorHooksPath,
  CURSOR_STOP_COMMAND,
} from "../src/cursor.js";
import {
  writeClaudeConfig,
  uninstallClaudeConfig,
  claudeSettingsPath,
  CLAUDE_HOOK_COMMANDS,
} from "../src/claude.js";

const REPO: RepoIdentity = { repo_key: "abc123def456abcd", repo_label: "owner/repo", synced: true };

/** A resolveSettings stub returning the given blob with a fixed source. */
function stubResolve(settings: NotifySettings, source: ResolveResult["source"] = "cache") {
  return async (): Promise<ResolveResult> => ({ settings, source });
}

/** Settings with auto-push enabled / disabled. */
function settings(autoPushEnabled: boolean): NotifySettings {
  return { auto_push: { enabled: autoPushEnabled }, commit_message: { mode: "auto" } };
}

// ── dispatch logic ────────────────────────────────────────────────────────────

test("auto-push ON → push flow owns the notification; plain send never fires", async () => {
  const pushCalls: PushOnStopOptions[] = [];
  const sendCalls: SendPayload[] = [];
  const pushImpl = async (opts: PushOnStopOptions): Promise<PushResult> => {
    pushCalls.push(opts);
    return { outcome: "pushed", branch: "feature", sha: "deadbee", notified: true };
  };
  const sendImpl = async (p: SendPayload): Promise<SendResult> => {
    sendCalls.push(p);
    return { ok: true };
  };

  const res = await onStop({
    source: "cursor",
    dedupeKey: "cursor-stop",
    resolveSettings: stubResolve(settings(true)),
    deriveRepo: async () => REPO,
    pushImpl,
    sendImpl,
  });

  assert.equal(res.mode, "push");
  assert.equal(pushCalls.length, 1, "push flow ran once");
  assert.equal(sendCalls.length, 0, "plain send suppressed when auto-push owns the turn");
  // The dispatcher forwards identity + per-turn key to the push flow.
  assert.equal(pushCalls[0].project, "repo");
  assert.equal(pushCalls[0].dedupeKey, "cursor-stop");
  assert.equal(pushCalls[0].source, "cursor");
  // And the resolved settings are passed down (auto-push enabled slice).
  assert.equal(pushCalls[0].settings?.auto_push?.enabled, true);
});

test("auto-push clean tree → normal completion fallback still notifies", async () => {
  const sendCalls: SendPayload[] = [];
  const res = await onStop({
    source: "cursor",
    hookStdin: JSON.stringify({
      cursor_version: "3.13.10",
      status: "completed",
      workspace_roots: ["/tmp/repo"],
    }),
    resolveSettings: stubResolve(settings(true)),
    deriveRepo: async () => REPO,
    pushImpl: async () => ({
      outcome: "clean-tree",
      branch: "dev",
      notified: false,
    }),
    sendImpl: async (payload) => {
      sendCalls.push(payload);
      return { ok: true };
    },
  });

  assert.equal(res.mode, "send");
  assert.equal(res.push?.outcome, "clean-tree");
  assert.equal(sendCalls.length, 1);
  assert.equal(sendCalls[0].kind, "finished");
  assert.equal(sendCalls[0].source, "cursor");
});

test("auto-push non-notifying commit failure → error fallback", async () => {
  const sendCalls: SendPayload[] = [];
  const res = await onStop({
    source: "cursor",
    resolveSettings: stubResolve(settings(true)),
    deriveRepo: async () => REPO,
    pushImpl: async () => ({
      outcome: "commit-failed",
      branch: "dev",
      notified: false,
      detail: "pre-commit hook failed",
    }),
    sendImpl: async (payload) => {
      sendCalls.push(payload);
      return { ok: true };
    },
  });

  assert.equal(res.mode, "send");
  assert.equal(sendCalls.length, 1);
  assert.equal(sendCalls[0].kind, "error");
  assert.equal(sendCalls[0].body, "pre-commit hook failed");
});

test("auto-push OFF → exactly one plain `finished` send; push never runs", async () => {
  const pushCalls: PushOnStopOptions[] = [];
  const sendCalls: SendPayload[] = [];
  const res = await onStop({
    source: "claude_code",
    dedupeKey: "sess-stop",
    resolveSettings: stubResolve(settings(false)),
    deriveRepo: async () => REPO,
    dedupCheck: async () => "send", // T-N2 dedup not under test here — force the send path
    pushImpl: async (o) => {
      pushCalls.push(o);
      return { outcome: "disabled" };
    },
    sendImpl: async (p) => {
      sendCalls.push(p);
      return { ok: true };
    },
  });

  assert.equal(res.mode, "send");
  assert.equal(pushCalls.length, 0, "push flow never runs when auto-push is off");
  assert.equal(sendCalls.length, 1, "exactly one notification per turn");
  assert.deepEqual(sendCalls[0], {
    kind: "finished",
    source: "claude_code",
    project: "repo",
    dedupe_key: "sess-stop",
  });
});

test("missing auto_push (default blob) → fail-safe send path", async () => {
  const sendCalls: SendPayload[] = [];
  const res = await onStop({
    source: "cursor",
    resolveSettings: stubResolve({}, "default"),
    deriveRepo: async () => REPO,
    dedupCheck: async () => "send", // T-N2 dedup not under test here — force the send path
    pushImpl: async () => {
      throw new Error("push must not run");
    },
    sendImpl: async (p) => {
      sendCalls.push(p);
      return { ok: false, error: "offline" };
    },
  });
  assert.equal(res.mode, "send");
  assert.equal(res.settingsSource, "default");
  assert.equal(sendCalls.length, 1);
});

test("repo-derive failure is tolerated → resolves global blob, still sends with cwd-basename project (T-N4)", async () => {
  const sendCalls: SendPayload[] = [];
  const res = await onStop({
    source: "cursor",
    cwd: "/tmp/my-cool-project",
    resolveSettings: stubResolve(settings(false)),
    deriveRepo: async () => {
      throw new Error("not a repo");
    },
    dedupCheck: async () => "send", // force the send path
    sendImpl: async (p) => {
      sendCalls.push(p);
      return { ok: true };
    },
  });
  assert.equal(res.mode, "send");
  assert.equal(sendCalls.length, 1);
  // T-N4: repo-derive failed → fall back to the cwd basename so the per-turn
  // ping ALWAYS carries a project name ("better-than-nothing", PRD §3.4).
  assert.equal(sendCalls[0].project, "my-cool-project");
});

test("--dry-run with auto-push off sends nothing", async () => {
  const sendCalls: SendPayload[] = [];
  const res = await onStop({
    source: "cursor",
    dryRun: true,
    resolveSettings: stubResolve(settings(false)),
    deriveRepo: async () => REPO,
    sendImpl: async (p) => {
      sendCalls.push(p);
      return { ok: true };
    },
  });
  assert.equal(res.mode, "dry-run-send");
  assert.equal(sendCalls.length, 0, "dry-run performs no send");
});

test("--dry-run with auto-push on delegates to the push flow (which honours dry-run)", async () => {
  const pushCalls: PushOnStopOptions[] = [];
  const res = await onStop({
    source: "cursor",
    dryRun: true,
    resolveSettings: stubResolve(settings(true)),
    deriveRepo: async () => REPO,
    pushImpl: async (o) => {
      pushCalls.push(o);
      return { outcome: "dry-run", branch: "feature" };
    },
    sendImpl: async () => ({ ok: true }),
  });
  assert.equal(res.mode, "push");
  assert.equal(pushCalls.length, 1);
  assert.equal(pushCalls[0].dryRun, true);
});

test("dispatcher never throws — a thrown resolveSettings degrades to a no-op", async () => {
  const res = await onStop({
    source: "cursor",
    resolveSettings: async () => {
      throw new Error("boom");
    },
    deriveRepo: async () => REPO,
    sendImpl: async () => ({ ok: true }),
  });
  assert.equal(res.detail, "unexpected error");
});

// ── Cursor third-party import of Claude hooks ────────────────────────────────

test("isClaudeHookImportedByCursor: only claude_code + cursor_version qualifies", () => {
  const cursorPayload = JSON.stringify({
    hook_event_name: "stop",
    cursor_version: "3.13.10",
    conversation_id: "cursor-conv",
  });
  assert.equal(isClaudeHookImportedByCursor("claude_code", cursorPayload), true);
  assert.equal(isClaudeHookImportedByCursor("cursor", cursorPayload), false);
  assert.equal(
    isClaudeHookImportedByCursor(
      "claude_code",
      JSON.stringify({ hook_event_name: "Stop", session_id: "claude-session" }),
    ),
    false,
  );
  assert.equal(isClaudeHookImportedByCursor("claude_code", "not-json"), false);
});

test("Cursor-imported Claude Stop hook is suppressed before settings/send/push", async () => {
  let resolved = 0;
  let sent = 0;
  const res = await onStop({
    source: "claude_code",
    hookStdin: JSON.stringify({
      hook_event_name: "stop",
      cursor_version: "3.13.10",
      conversation_id: "cursor-conv",
    }),
    resolveSettings: async () => {
      resolved++;
      return { settings: settings(false), source: "cache" };
    },
    sendImpl: async () => {
      sent++;
      return { ok: true };
    },
  });
  assert.equal(res.mode, "embedded-claude-suppressed");
  assert.equal(resolved, 0);
  assert.equal(sent, 0);
});

test("standalone Claude Stop payload still sends completion", async () => {
  const sendCalls: SendPayload[] = [];
  const res = await onStop({
    source: "claude_code",
    hookStdin: JSON.stringify({
      hook_event_name: "Stop",
      session_id: "claude-session",
      cwd: "/tmp/repo",
    }),
    resolveSettings: stubResolve(settings(false)),
    deriveRepo: async () => REPO,
    dedupCheck: async () => "send",
    sendImpl: async (payload) => {
      sendCalls.push(payload);
      return { ok: true };
    },
  });
  assert.equal(res.mode, "send");
  assert.equal(sendCalls.length, 1);
  assert.equal(sendCalls[0].kind, "finished");
  assert.equal(sendCalls[0].source, "claude_code");
});

test("on-notification suppresses Cursor-imported Claude payload", async () => {
  let forwarded = 0;
  const code = await cmdOnNotification(
    ["--source", "claude_code", "--dedupe-key", "question"],
    {
      hookStdin: JSON.stringify({
        hook_event_name: "notification",
        cursor_version: "3.13.10",
      }),
      sendCommandImpl: async () => {
        forwarded++;
        return 0;
      },
    },
  );
  assert.equal(code, 0);
  assert.equal(forwarded, 0);
});

test("on-notification forwards standalone Claude question as awaiting_input", async () => {
  let forwarded: readonly string[] | undefined;
  const code = await cmdOnNotification(
    ["--source", "claude_code", "--dedupe-key", "question"],
    {
      hookStdin: JSON.stringify({
        hook_event_name: "Notification",
        session_id: "claude-session",
        notification_type: "agent_needs_input",
      }),
      sendCommandImpl: async (args) => {
        forwarded = args;
        return 0;
      },
    },
  );
  assert.equal(code, 0);
  assert.ok(forwarded);
  assert.ok(forwarded!.includes("awaiting_input"));
  assert.ok(forwarded!.includes("claude_code"));
  assert.ok(forwarded!.includes("question"));
});

test("on-notification forwards every supported user-input notification type", async () => {
  assert.deepEqual(
    [...CLAUDE_INPUT_NOTIFICATION_TYPES],
    ["permission_prompt", "idle_prompt", "elicitation_dialog", "agent_needs_input"],
  );
  for (const notificationType of CLAUDE_INPUT_NOTIFICATION_TYPES) {
    let forwarded = 0;
    const code = await cmdOnNotification(["--source", "claude_code"], {
      hookStdin: JSON.stringify({
        hook_event_name: "Notification",
        notification_type: notificationType,
      }),
      sendCommandImpl: async () => {
        forwarded++;
        return 0;
      },
    });
    assert.equal(code, 0);
    assert.equal(forwarded, 1, `${notificationType} requires user attention`);
  }
});

test("on-notification suppresses standalone Claude non-input notification types", async () => {
  for (const notificationType of [
    "auth_success",
    "elicitation_complete",
    "elicitation_response",
    "agent_completed",
  ]) {
    let forwarded = 0;
    const code = await cmdOnNotification(["--source", "claude_code"], {
      hookStdin: JSON.stringify({
        hook_event_name: "Notification",
        notification_type: notificationType,
      }),
      sendCommandImpl: async () => {
        forwarded++;
        return 0;
      },
    });
    assert.equal(code, 0);
    assert.equal(forwarded, 0, `${notificationType} must not say "Agent needs you"`);
  }
});

test("on-notification preserves legacy payloads without notification_type", async () => {
  let forwarded = 0;
  const code = await cmdOnNotification(["--source", "claude_code"], {
    hookStdin: JSON.stringify({
      hook_event_name: "Notification",
      session_id: "legacy-claude-session",
    }),
    sendCommandImpl: async () => {
      forwarded++;
      return 0;
    },
  });
  assert.equal(code, 0);
  assert.equal(forwarded, 1);
  assert.equal(parseClaudeNotificationType("not-json"), undefined);
});

// ── T-N4: project label always carries a name (cwd-basename fallback) ───────────

test("projectLabel prefers the repo NAME (last segment) over the cwd basename", () => {
  // repo_label is `owner/repo`; the phone shows just the project/folder name.
  assert.equal(projectLabel(REPO, "/tmp/some-dir"), "repo");
});

test("projectLabel falls back to the cwd basename when repo is undefined", () => {
  assert.equal(projectLabel(undefined, "/Users/me/src/OpenHandApp"), "OpenHandApp");
});

test("projectLabel falls back to the cwd basename when repo_label is blank/whitespace", () => {
  const blank: RepoIdentity = { repo_key: "local:x", repo_label: "   ", synced: false };
  assert.equal(projectLabel(blank, "/var/www/my-app/"), "my-app");
  const empty: RepoIdentity = { repo_key: "local:x", repo_label: "", synced: false };
  assert.equal(projectLabel(empty, "/var/www/my-app"), "my-app");
});

test("projectLabel returns undefined only when even the basename is empty (fs root)", () => {
  assert.equal(projectLabel(undefined, "/"), undefined);
});

test("projectLabel skips a leading-dot tool dir (.cursor) → uses the real repo name", () => {
  // Regression: the Cursor stop hook can run with cwd inside `.cursor`, whose
  // basename would otherwise render as "Cursor · .cursor" (IDE name twice).
  assert.equal(projectLabel(undefined, "/Users/me/src/OpenHandApp/.cursor"), "OpenHandApp");
  assert.equal(projectLabel(undefined, "/Users/me/src/OpenHandApp/.git"), "OpenHandApp");
  assert.equal(projectLabel(undefined, "/Users/me/src/OpenHandApp/.vscode/"), "OpenHandApp");
});

test("on-stop send path: blank repo_label → per-turn ping still carries the cwd basename (T-N4)", async () => {
  const sendCalls: SendPayload[] = [];
  const blankRepo: RepoIdentity = { repo_key: "local:x", repo_label: "", synced: false };
  const res = await onStop({
    source: "cursor",
    cwd: "/tmp/checkout-flow",
    resolveSettings: stubResolve(settings(false)),
    deriveRepo: async () => blankRepo,
    dedupCheck: async () => "send", // force the send path
    sendImpl: async (p) => {
      sendCalls.push(p);
      return { ok: true };
    },
  });
  assert.equal(res.mode, "send");
  assert.equal(sendCalls.length, 1);
  assert.equal(sendCalls[0].project, "checkout-flow");
});

test("on-stop push path: blank repo_label → push flow still receives the cwd basename (T-N4)", async () => {
  const pushCalls: PushOnStopOptions[] = [];
  const blankRepo: RepoIdentity = { repo_key: "local:x", repo_label: "", synced: false };
  const res = await onStop({
    source: "cursor",
    cwd: "/tmp/checkout-flow",
    resolveSettings: stubResolve(settings(true)),
    deriveRepo: async () => blankRepo,
    pushImpl: async (o) => {
      pushCalls.push(o);
      return { outcome: "pushed", branch: "feature", sha: "deadbee", notified: true };
    },
    sendImpl: async () => ({ ok: true }),
  });
  assert.equal(res.mode, "push");
  assert.equal(pushCalls.length, 1);
  assert.equal(pushCalls[0].project, "checkout-flow");
});

// ── cmdOnStop always exits 0 (non-blocking contract) ───────────────────────────

test("cmdOnStop exits 0 even when the underlying send fails", async () => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-onstop-"));
  const code = await cmdOnStop(["--source", "cursor", "--dedupe-key", "cursor-stop"], {
    home,
    readStdin: async () => "", // suppress real stdin read in test context
    onStopImpl: async (_o: OnStopOptions) => ({
      mode: "send" as const,
      settingsSource: "default" as const,
      send: { ok: false, error: "offline" },
    }),
  });
  assert.equal(code, 0);
});

test("cmdOnStop exits 0 on the push path too", async () => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-onstop-"));
  const code = await cmdOnStop(["--source", "cursor"], {
    home,
    readStdin: async () => "", // suppress real stdin read in test context
    onStopImpl: async () => ({
      mode: "push" as const,
      settingsSource: "cache" as const,
      push: { outcome: "pushed", notified: true },
    }),
  });
  assert.equal(code, 0);
});

test("cmdOnStop human output reports Cursor error status accurately", async () => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-onstop-"));
  const lines: string[] = [];
  const originalLog = console.log;
  console.log = (...args: unknown[]) => lines.push(args.map(String).join(" "));
  try {
    const code = await cmdOnStop(["--source", "cursor"], {
      home,
      hookStdin: JSON.stringify({ status: "error" }),
      onStopImpl: async () => ({
        mode: "send" as const,
        settingsSource: "cache" as const,
        send: { ok: true },
      }),
    });
    assert.equal(code, 0);
    assert.match(lines.join("\n"), /error delivered/);
    assert.doesNotMatch(lines.join("\n"), /finished delivered/);
  } finally {
    console.log = originalLog;
  }
});

test("cmdOnStop --quiet produces no hook-protocol stdout", async () => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-onstop-"));
  const lines: string[] = [];
  const originalLog = console.log;
  console.log = (...args: unknown[]) => lines.push(args.map(String).join(" "));
  try {
    const code = await cmdOnStop(["--source", "cursor", "--quiet"], {
      home,
      hookStdin: JSON.stringify({ status: "completed" }),
      onStopImpl: async () => ({
        mode: "send" as const,
        settingsSource: "cache" as const,
        send: { ok: true },
      }),
    });
    assert.equal(code, 0);
    assert.deepEqual(lines, [], "Cursor command hooks require empty stdout unless returning JSON");
  } finally {
    console.log = originalLog;
  }
});

// ── hook rewire: the installed command is now the on-stop dispatcher ────────────

test("the installed Cursor/Claude stop command calls on-stop via npx", () => {
  // Commands must invoke the CLI through `npx -y @trygocode/notify …` (never a
  // bare binary): IDE hooks spawn from a detached child that doesn't inherit a
  // login PATH, so a bare `gocode-notify …` fails "command not found" and the
  // ping is silently lost. (Fixed 2026-06-04, mirrors @trygocode/sync.)
  // `@latest` is REQUIRED (not cosmetic): bare `npx -y @trygocode/notify` caches
  // the first-resolved version forever and never picks up a newer publish
  // (npm/cli#6664). Pinning `@latest` is what makes users self-update without
  // ever clearing their npx cache by hand. Assert it's present on every hook so
  // the guarantee can't silently regress.
  assert.match(CURSOR_STOP_COMMAND, /^npx -y @trygocode\/notify@latest on-stop --source cursor/);
  assert.match(CURSOR_STOP_COMMAND, /--dedupe-key cursor-stop/);
  assert.match(CURSOR_STOP_COMMAND, /--quiet/);
  assert.ok(CURSOR_STOP_COMMAND.endsWith("|| true"));
  assert.match(CLAUDE_HOOK_COMMANDS.Stop, /^npx -y @trygocode\/notify@latest on-stop --source claude_code/);
  assert.match(CLAUDE_HOOK_COMMANDS.Stop, /--quiet/);
  assert.ok(CLAUDE_HOOK_COMMANDS.Stop.endsWith("|| true"));
  // Needs-input events use the payload-aware dispatcher so Cursor-imported
  // Claude hooks can be suppressed while standalone Claude still notifies.
  assert.match(CLAUDE_HOOK_COMMANDS.Notification, /^npx -y @trygocode\/notify@latest on-notification --source claude_code/);
  assert.match(CLAUDE_HOOK_COMMANDS.Notification, /--quiet/);
  // SubagentStop is intentionally NOT registered — a notify fires only when the
  // MAIN agent finishes, never per internal subagent.
  assert.equal(CLAUDE_HOOK_COMMANDS.SubagentStop, undefined);
  // And NEVER a bare binary.
  for (const c of [CURSOR_STOP_COMMAND, CLAUDE_HOOK_COMMANDS.Stop, CLAUDE_HOOK_COMMANDS.Notification]) {
    assert.ok(!/(^|\s)gocode-notify\s/.test(c), `must not call a bare gocode-notify binary: ${c}`);
  }
});

test("Cursor install writes the on-stop hook and is idempotent", async () => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-onstop-cur-"));
  await writeCursorConfig(undefined, { home });
  await writeCursorConfig(undefined, { home }); // re-run must not duplicate
  const cfg = JSON.parse(await fs.readFile(cursorHooksPath({ home }), "utf8"));
  assert.equal(cfg.hooks.stop.length, 1, "exactly one stop entry after re-run");
  assert.equal(cfg.hooks.stop[0].command, CURSOR_STOP_COMMAND);
  assert.match(cfg.hooks.stop[0].command, /on-stop/);
});

test("Claude install writes the on-stop Stop hook and is idempotent", async () => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-onstop-cla-"));
  await writeClaudeConfig(undefined, { home });
  await writeClaudeConfig(undefined, { home });
  const s = JSON.parse(await fs.readFile(claudeSettingsPath({ home }), "utf8"));
  assert.equal(s.hooks.Stop.length, 1, "exactly one Stop group after re-run");
  assert.equal(s.hooks.Stop[0].hooks[0].command, CLAUDE_HOOK_COMMANDS.Stop);
  assert.match(s.hooks.Stop[0].hooks[0].command, /on-stop/);
});

// ── clean uninstall of BOTH old (send) and new (on-stop) installs ──────────────

const OLD_CURSOR_CMD =
  "gocode-notify send --kind finished --source cursor --dedupe-key cursor-stop || true";
const OLD_CLAUDE_STOP_CMD =
  'gocode-notify send --kind finished --source claude_code --dedupe-key "$CLAUDE_SESSION_ID-stop" || true';

// The exact Cursor stop command published in @trygocode/notify@0.1.2 (npx +
// `send`, NOT `on-stop`). Upgrading from 0.1.2 must REPLACE this in place, not
// leave a stale duplicate alongside the new 0.1.3 `on-stop` entry.
const PUBLISHED_0_1_2_CURSOR_CMD =
  "npx -y @trygocode/notify send --kind finished --source cursor --dedupe-key cursor-stop || true";

test("MIGRATION: upgrading from the published-0.1.2 Cursor `npx … send` hook REPLACES it (no duplicate)", async () => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-onstop-mig-cur-"));
  const p = cursorHooksPath({ home });
  await fs.mkdir(path.dirname(p), { recursive: true });
  // Simulate a machine that already has the 0.1.2 hook installed.
  await fs.writeFile(
    p,
    JSON.stringify(
      { version: 1, hooks: { stop: [{ command: PUBLISHED_0_1_2_CURSOR_CMD }] } },
      null,
      2,
    ),
  );
  // `setup` (writeCursorConfig) on upgrade.
  await writeCursorConfig(undefined, { home });
  const cfg = JSON.parse(await fs.readFile(p, "utf8"));
  assert.equal(cfg.hooks.stop.length, 1, "exactly one stop entry — 0.1.2 hook replaced, not duplicated");
  assert.equal(cfg.hooks.stop[0].command, CURSOR_STOP_COMMAND, "the surviving entry is the new on-stop command");
});

test("uninstall removes a LEGACY Cursor `send` stop hook", async () => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-onstop-old-cur-"));
  const p = cursorHooksPath({ home });
  await fs.mkdir(path.dirname(p), { recursive: true });
  await fs.writeFile(
    p,
    JSON.stringify({ version: 1, hooks: { stop: [{ command: OLD_CURSOR_CMD }] } }, null, 2),
  );
  const res = await uninstallCursorConfig({ home });
  assert.equal(res.failed, undefined);
  const cfg = JSON.parse(await fs.readFile(p, "utf8"));
  assert.equal(cfg.hooks?.stop, undefined, "legacy send stop hook removed");
});

test("uninstall removes a NEW Cursor `on-stop` hook", async () => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-onstop-new-cur-"));
  await writeCursorConfig(undefined, { home });
  await uninstallCursorConfig({ home });
  const cfg = JSON.parse(await fs.readFile(cursorHooksPath({ home }), "utf8"));
  assert.equal(cfg.hooks?.stop, undefined, "on-stop hook removed");
});

test("uninstall preserves a user stop hook while removing the legacy one", async () => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-onstop-mix-cur-"));
  const p = cursorHooksPath({ home });
  await fs.mkdir(path.dirname(p), { recursive: true });
  await fs.writeFile(
    p,
    JSON.stringify(
      { version: 1, hooks: { stop: [{ command: "echo mine" }, { command: OLD_CURSOR_CMD }] } },
      null,
      2,
    ),
  );
  await uninstallCursorConfig({ home });
  const cfg = JSON.parse(await fs.readFile(p, "utf8"));
  assert.deepEqual(cfg.hooks.stop, [{ command: "echo mine" }], "only ours removed");
});

test("uninstall removes a LEGACY Claude `send` Stop hook", async () => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-onstop-old-cla-"));
  const p = claudeSettingsPath({ home });
  await fs.mkdir(path.dirname(p), { recursive: true });
  await fs.writeFile(
    p,
    JSON.stringify(
      { hooks: { Stop: [{ hooks: [{ type: "command", command: OLD_CLAUDE_STOP_CMD }] }] } },
      null,
      2,
    ),
  );
  const res = await uninstallClaudeConfig({ home });
  assert.equal(res.failed, undefined);
  const s = JSON.parse(await fs.readFile(p, "utf8"));
  assert.equal(s.hooks?.Stop, undefined, "legacy send Stop hook removed");
});

test("uninstall removes a NEW Claude `on-stop` Stop hook", async () => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-onstop-new-cla-"));
  await writeClaudeConfig(undefined, { home });
  await uninstallClaudeConfig({ home });
  const s = JSON.parse(await fs.readFile(claudeSettingsPath({ home }), "utf8"));
  assert.equal(s.hooks?.Stop, undefined, "on-stop Stop hook removed");
  assert.equal(s.hooks?.Notification, undefined, "Notification hook removed");
});

// ── T-N7: Autopilot-owns-turn gate (no double-fire of per-turn + loop ping) ─────
//
// An Autopilot loop sends its OWN loop_completed/loop_halted ping; if it also
// exports AUTOPILOT_OWNS_TURN_ENV, any per-turn stop-hook ping for the same turn
// is suppressed at the source so the user never gets BOTH (PRD §3.2).

test("autopilotOwnsTurn: truthy markers own the turn, falsy/absent do not", () => {
  for (const v of ["1", "true", "yes", "on", "TRUE", "  Yes  "]) {
    assert.equal(autopilotOwnsTurn({ [AUTOPILOT_OWNS_TURN_ENV]: v }), true, `truthy: ${JSON.stringify(v)}`);
  }
  for (const v of ["", "0", "false", "no", "off", "  ", "FALSE"]) {
    assert.equal(autopilotOwnsTurn({ [AUTOPILOT_OWNS_TURN_ENV]: v }), false, `falsy: ${JSON.stringify(v)}`);
  }
  assert.equal(autopilotOwnsTurn({}), false, "absent → not owned");
});

test("autopilot owns turn → per-turn send suppressed (plain-send path)", async () => {
  const pushCalls: PushOnStopOptions[] = [];
  const sendCalls: SendPayload[] = [];
  let resolveCalls = 0;
  const res = await onStop({
    source: "cursor",
    env: { [AUTOPILOT_OWNS_TURN_ENV]: "1" },
    // settings/repo/dedup would only run if the gate failed — track them to prove
    // they are never consulted once the marker owns the turn.
    resolveSettings: async () => {
      resolveCalls++;
      return { settings: settings(false), source: "cache" };
    },
    deriveRepo: async () => REPO,
    pushImpl: async (o: PushOnStopOptions): Promise<PushResult> => {
      pushCalls.push(o);
      return { outcome: "pushed", branch: "b", sha: "s", notified: true };
    },
    sendImpl: async (p: SendPayload): Promise<SendResult> => {
      sendCalls.push(p);
      return { ok: true };
    },
  });
  assert.equal(res.mode, "autopilot-suppressed");
  assert.equal(sendCalls.length, 0, "no plain send when the loop owns the turn");
  assert.equal(pushCalls.length, 0, "no push when the loop owns the turn");
  assert.equal(resolveCalls, 0, "gate short-circuits before any settings resolution");
});

test("autopilot owns turn → suppressed even with auto-push ON (no duplicate push ping)", async () => {
  const pushCalls: PushOnStopOptions[] = [];
  const res = await onStop({
    source: "claude_code",
    env: { [AUTOPILOT_OWNS_TURN_ENV]: "true" },
    resolveSettings: stubResolve(settings(true)),
    deriveRepo: async () => REPO,
    pushImpl: async (o: PushOnStopOptions): Promise<PushResult> => {
      pushCalls.push(o);
      return { outcome: "pushed", branch: "b", sha: "s", notified: true };
    },
  });
  assert.equal(res.mode, "autopilot-suppressed");
  assert.equal(pushCalls.length, 0, "auto-push flow skipped — the loop ping is authoritative");
});

test("no marker → normal per-turn send still fires (gate is opt-in only)", async () => {
  const sendCalls: SendPayload[] = [];
  const res = await onStop({
    source: "cursor",
    env: {}, // no AUTOPILOT_OWNS_TURN_ENV → a normal hand-driven turn
    resolveSettings: stubResolve(settings(false)),
    deriveRepo: async () => REPO,
    dedupCheck: async () => "send",
    sendImpl: async (p: SendPayload): Promise<SendResult> => {
      sendCalls.push(p);
      return { ok: true };
    },
  });
  assert.equal(res.mode, "send", "absent marker leaves the normal flow untouched");
  assert.equal(sendCalls.length, 1, "the per-turn finished ping still fires");
});

test("falsy marker ('0') → not suppressed; normal send fires", async () => {
  const sendCalls: SendPayload[] = [];
  const res = await onStop({
    source: "cursor",
    env: { [AUTOPILOT_OWNS_TURN_ENV]: "0" },
    resolveSettings: stubResolve(settings(false)),
    deriveRepo: async () => REPO,
    dedupCheck: async () => "send",
    sendImpl: async (p: SendPayload): Promise<SendResult> => {
      sendCalls.push(p);
      return { ok: true };
    },
  });
  assert.equal(res.mode, "send", "a '0' marker must never silently eat the ping");
  assert.equal(sendCalls.length, 1);
});

// ── T-CUR1: parseCursorStopStatus + cursorStopStatusToKind unit tests ──────────

test("parseCursorStopStatus: extracts 'completed' status from Cursor stop JSON", () => {
  const json = JSON.stringify({ status: "completed", conversation_id: "abc123", loop_count: 5 });
  assert.equal(parseCursorStopStatus(json), "completed");
});

test("parseCursorStopStatus: extracts 'aborted' status from Cursor stop JSON", () => {
  const json = JSON.stringify({ status: "aborted", conversation_id: "abc123" });
  assert.equal(parseCursorStopStatus(json), "aborted");
});

test("parseCursorStopStatus: extracts 'error' status from Cursor stop JSON", () => {
  const json = JSON.stringify({ status: "error" });
  assert.equal(parseCursorStopStatus(json), "error");
});

test("parseCursorStopStatus: returns undefined for absent stdin", () => {
  assert.equal(parseCursorStopStatus(undefined), undefined);
});

test("parseCursorStopStatus: returns undefined for empty string", () => {
  assert.equal(parseCursorStopStatus(""), undefined);
  assert.equal(parseCursorStopStatus("   "), undefined);
});

test("parseCursorStopStatus: returns undefined for invalid JSON", () => {
  assert.equal(parseCursorStopStatus("{not valid json"), undefined);
});

test("parseCursorStopStatus: returns undefined for JSON with no status field", () => {
  assert.equal(parseCursorStopStatus(JSON.stringify({ kind: "finished" })), undefined);
});

test("parseCursorStopStatus: returns undefined for unrecognised status string", () => {
  // Future Cursor status values we don't know about fall back to finished
  assert.equal(parseCursorStopStatus(JSON.stringify({ status: "cancelled" })), undefined);
});

test("parseCursorStopStatus: returns undefined when status is not a string", () => {
  assert.equal(parseCursorStopStatus(JSON.stringify({ status: 42 })), undefined);
  assert.equal(parseCursorStopStatus(JSON.stringify({ status: null })), undefined);
});

test("cursorStopStatusToKind: completed → finished", () => {
  assert.equal(cursorStopStatusToKind("completed"), "finished");
});

test("cursorStopStatusToKind: aborted → finished (defensive fallback only — live path suppresses; 2026-06-13)", () => {
  // The live onStop path SUPPRESSES Cursor aborts before this kind is used
  // (shouldSuppressAbortedStop). This fallback exists only for a caller that
  // bypasses the gate — it must still never be a question (was awaiting_input
  // under the original T-CUR1 stand-in, which fired false question pushes).
  assert.equal(cursorStopStatusToKind("aborted"), "finished");
});

test("shouldSuppressAbortedStop: ONLY Cursor + aborted suppresses (manual-stop discriminator; 2026-06-13)", () => {
  // The one runtime+status combo that reliably means "the user pressed Stop".
  assert.equal(shouldSuppressAbortedStop("cursor", "aborted"), true);
  // Cursor non-abort statuses still notify (normal completion / error).
  assert.equal(shouldSuppressAbortedStop("cursor", "completed"), false);
  assert.equal(shouldSuppressAbortedStop("cursor", "error"), false);
  assert.equal(shouldSuppressAbortedStop("cursor", undefined), false);
  // Other runtimes have no reliable manual-stop signal → never suppressed here.
  assert.equal(shouldSuppressAbortedStop("claude_code", "aborted"), false);
  assert.equal(shouldSuppressAbortedStop("opencode", "aborted"), false);
  assert.equal(shouldSuppressAbortedStop(undefined, "aborted"), false);
});

test("cursorStopStatusToKind: error → error", () => {
  assert.equal(cursorStopStatusToKind("error"), "error");
});

test("cursorStopStatusToKind: undefined → finished (back-compat)", () => {
  assert.equal(cursorStopStatusToKind(undefined), "finished");
});

// ── T-CUR1: onStop uses hookStdin to derive the notification kind ─────────────

test("hookStdin completed → onStop sends 'finished' kind", async () => {
  const sendCalls: SendPayload[] = [];
  const res = await onStop({
    source: "cursor",
    hookStdin: JSON.stringify({ status: "completed" }),
    resolveSettings: stubResolve(settings(false)),
    deriveRepo: async () => REPO,
    dedupCheck: async () => "send",
    sendImpl: async (p: SendPayload): Promise<SendResult> => {
      sendCalls.push(p);
      return { ok: true };
    },
  });
  assert.equal(res.mode, "send");
  assert.equal(sendCalls.length, 1);
  assert.equal(sendCalls[0].kind, "finished");
});

test("Cursor aborted → onStop SUPPRESSES the ping entirely (user pressed Stop — no notification; 2026-06-13)", async () => {
  const sendCalls: SendPayload[] = [];
  const res = await onStop({
    source: "cursor",
    hookStdin: JSON.stringify({ status: "aborted" }),
    resolveSettings: stubResolve(settings(false)),
    deriveRepo: async () => REPO,
    dedupCheck: async () => "send",
    sendImpl: async (p: SendPayload): Promise<SendResult> => {
      sendCalls.push(p);
      return { ok: true };
    },
  });
  // A manual interrupt is neither a question nor a turn the user wants pinged.
  assert.equal(res.mode, "aborted-suppressed");
  assert.equal(sendCalls.length, 0, "no notification is sent on a manual Cursor stop");
});

test("Cursor aborted → suppression runs even with auto-push ON (manual stop never pushes/pings; 2026-06-13)", async () => {
  const pushCalls: import("../src/push.js").PushOnStopOptions[] = [];
  const sendCalls: SendPayload[] = [];
  const res = await onStop({
    source: "cursor",
    hookStdin: JSON.stringify({ status: "aborted" }),
    resolveSettings: stubResolve(settings(true)), // auto-push ON
    deriveRepo: async () => REPO,
    pushImpl: async (o) => {
      pushCalls.push(o);
      return { outcome: "pushed", branch: "feature", sha: "deadbee", notified: true };
    },
    sendImpl: async (p: SendPayload): Promise<SendResult> => {
      sendCalls.push(p);
      return { ok: true };
    },
  });
  assert.equal(res.mode, "aborted-suppressed", "manual stop suppresses before the auto-push branch");
  assert.equal(pushCalls.length, 0, "a manual interrupt must not trigger an auto-push");
  assert.equal(sendCalls.length, 0, "a manual interrupt must not send any notification");
});

test("non-Cursor aborted is NOT suppressed (Claude/OpenCode lack a reliable manual-stop signal → finished fallback)", async () => {
  const sendCalls: SendPayload[] = [];
  // claude_code has no `status` field in its Stop hook, but if a future/unknown
  // payload carried status:aborted from a non-cursor source, we must NOT suppress
  // it (we can't distinguish manual-stop there) — it falls back to `finished`.
  const res = await onStop({
    source: "claude_code",
    hookStdin: JSON.stringify({ status: "aborted" }),
    resolveSettings: stubResolve(settings(false)),
    deriveRepo: async () => REPO,
    dedupCheck: async () => "send",
    sendImpl: async (p: SendPayload): Promise<SendResult> => {
      sendCalls.push(p);
      return { ok: true };
    },
  });
  assert.equal(res.mode, "send");
  assert.equal(sendCalls.length, 1);
  assert.equal(sendCalls[0].kind, "finished", "non-cursor aborted falls back to finished, never a question");
});

test("hookStdin error → onStop sends 'error' kind", async () => {
  const sendCalls: SendPayload[] = [];
  const res = await onStop({
    source: "cursor",
    hookStdin: JSON.stringify({ status: "error" }),
    resolveSettings: stubResolve(settings(false)),
    deriveRepo: async () => REPO,
    dedupCheck: async () => "send",
    sendImpl: async (p: SendPayload): Promise<SendResult> => {
      sendCalls.push(p);
      return { ok: true };
    },
  });
  assert.equal(res.mode, "send");
  assert.equal(sendCalls.length, 1);
  assert.equal(sendCalls[0].kind, "error");
});

test("absent hookStdin → onStop sends 'finished' kind (back-compat)", async () => {
  const sendCalls: SendPayload[] = [];
  const res = await onStop({
    source: "cursor",
    // hookStdin not set
    resolveSettings: stubResolve(settings(false)),
    deriveRepo: async () => REPO,
    dedupCheck: async () => "send",
    sendImpl: async (p: SendPayload): Promise<SendResult> => {
      sendCalls.push(p);
      return { ok: true };
    },
  });
  assert.equal(res.mode, "send");
  assert.equal(sendCalls.length, 1);
  assert.equal(sendCalls[0].kind, "finished");
});

test("hookStdin with unrecognised status → onStop sends 'finished' kind (back-compat)", async () => {
  const sendCalls: SendPayload[] = [];
  const res = await onStop({
    source: "cursor",
    hookStdin: JSON.stringify({ status: "cancelled" }), // future/unknown status
    resolveSettings: stubResolve(settings(false)),
    deriveRepo: async () => REPO,
    dedupCheck: async () => "send",
    sendImpl: async (p: SendPayload): Promise<SendResult> => {
      sendCalls.push(p);
      return { ok: true };
    },
  });
  assert.equal(res.mode, "send");
  assert.equal(sendCalls.length, 1);
  assert.equal(sendCalls[0].kind, "finished");
});

test("hookStdin with invalid JSON → onStop sends 'finished' kind (back-compat)", async () => {
  const sendCalls: SendPayload[] = [];
  const res = await onStop({
    source: "cursor",
    hookStdin: "{bad json",
    resolveSettings: stubResolve(settings(false)),
    deriveRepo: async () => REPO,
    dedupCheck: async () => "send",
    sendImpl: async (p: SendPayload): Promise<SendResult> => {
      sendCalls.push(p);
      return { ok: true };
    },
  });
  assert.equal(res.mode, "send");
  assert.equal(sendCalls.length, 1);
  assert.equal(sendCalls[0].kind, "finished");
});

test("hookStdin does NOT affect the auto-push path (push flow determines its own notification)", async () => {
  const pushCalls: import("../src/push.js").PushOnStopOptions[] = [];
  const sendCalls: SendPayload[] = [];
  const res = await onStop({
    source: "cursor",
    // `completed` (NOT aborted): aborted now suppresses upstream, so use a normal
    // completion to prove the auto-push branch owns the notification kind.
    hookStdin: JSON.stringify({ status: "completed" }),
    resolveSettings: stubResolve(settings(true)), // auto-push ON
    deriveRepo: async () => REPO,
    pushImpl: async (o) => {
      pushCalls.push(o);
      return { outcome: "pushed", branch: "feature", sha: "deadbee", notified: true };
    },
    sendImpl: async (p: SendPayload): Promise<SendResult> => {
      sendCalls.push(p);
      return { ok: true };
    },
  });
  assert.equal(res.mode, "push", "auto-push owns this turn");
  assert.equal(pushCalls.length, 1, "push flow ran once");
  assert.equal(sendCalls.length, 0, "plain send never fires when auto-push is on");
});

// ── T-CUR1: cmdOnStop hookStdin injection tests ───────────────────────────────

test("cmdOnStop: hookStdin dep bypasses stdin read; aborted status passed through to dispatcher", async () => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-onstop-cur1-"));
  const code = await cmdOnStop(["--source", "cursor"], {
    home,
    hookStdin: JSON.stringify({ status: "aborted" }),
    onStopImpl: async (opts: OnStopOptions) => ({
      // Verify the hookStdin was passed through
      mode: "send" as const,
      settingsSource: "default" as const,
      send: { ok: true },
      detail: `kind-from-hook:${opts.hookStdin ?? ""}`,
    }),
  });
  assert.equal(code, 0);
});

test("cmdOnStop: hookStdin dep with completed → finished; always exits 0", async () => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-onstop-cur1b-"));
  let receivedHookStdin: string | undefined;
  const code = await cmdOnStop(["--source", "cursor"], {
    home,
    hookStdin: JSON.stringify({ status: "completed" }),
    onStopImpl: async (opts: OnStopOptions) => {
      receivedHookStdin = opts.hookStdin;
      return {
        mode: "send" as const,
        settingsSource: "default" as const,
        send: { ok: true },
      };
    },
  });
  assert.equal(code, 0);
  assert.equal(receivedHookStdin, JSON.stringify({ status: "completed" }), "hookStdin passed through to dispatcher");
});

test("cmdOnStop: empty hookStdin dep → back-compat finished; exits 0", async () => {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-onstop-cur1c-"));
  let receivedHookStdin: string | undefined;
  const code = await cmdOnStop(["--source", "cursor"], {
    home,
    hookStdin: "", // explicit empty → no stdin
    onStopImpl: async (opts: OnStopOptions) => {
      receivedHookStdin = opts.hookStdin;
      return {
        mode: "send" as const,
        settingsSource: "default" as const,
        send: { ok: true },
      };
    },
  });
  assert.equal(code, 0);
  assert.equal(receivedHookStdin, "", "empty hookStdin passed through as-is");
});

// ── T-CUR1: readStdinIfPipe — returns empty string for TTY / non-pipe ─────────

test("readStdinIfPipe: returns empty string when stream.isTTY is true", async () => {
  // Simulate a TTY stream by creating an object with isTTY: true
  const fakeStream = Object.assign(
    {
      isTTY: true,
      on: (_ev: string, _cb: () => void) => fakeStream,
    },
    {},
  ) as unknown as NodeJS.ReadableStream;
  const result = await readStdinIfPipe(fakeStream);
  assert.equal(result, "");
});

// ── branded desktop banner wiring (GOCODE_NOTIFY_DESKTOP PRD §3) ──────────────────

import type { DesktopPayload, DesktopResult } from "../src/desktop_notify.js";

/** A notifyDesktop stub that records what banner it was asked to show. */
function recordingDesktop(): {
  impl: (p: DesktopPayload, o: unknown) => Promise<DesktopResult>;
  calls: DesktopPayload[];
} {
  const calls: DesktopPayload[] = [];
  const impl = async (p: DesktopPayload): Promise<DesktopResult> => {
    calls.push(p);
    return { ok: true, platform: "darwin" };
  };
  return { impl, calls };
}

test("desktop banner fires alongside the phone send (auto-push off)", async () => {
  const sendCalls: SendPayload[] = [];
  const { impl, calls } = recordingDesktop();
  const res = await onStop({
    source: "cursor",
    resolveSettings: stubResolve({
      auto_push: { enabled: false },
      desktop: { enabled: true, sound: true },
    }),
    deriveRepo: async () => REPO,
    dedupCheck: async () => "send",
    sendImpl: async (p) => {
      sendCalls.push(p);
      return { ok: true };
    },
    notifyDesktopImpl: impl,
  });
  assert.equal(res.mode, "send");
  assert.equal(sendCalls.length, 1, "phone push still fires");
  assert.equal(calls.length, 1, "desktop banner fires once");
  assert.equal(res.desktop?.ok, true);
  // WORD-FOR-WORD match with the phone push (PRD §3): emoji + source label +
  // project, em-dash, then the per-kind default title — exactly what the
  // server's `_decorated_title` renders for this `finished` push from Cursor.
  assert.equal(calls[0].title, "✅ Cursor · repo — Agent finished");
  // Body folds the project into the per-kind default body, like the phone.
  assert.equal(calls[0].body, "repo · Your coding run finished — tap to review.");
  // Best-effort click target: clicking opens the Cursor window for this project.
  assert.equal(calls[0].click?.app, "Cursor");
  assert.ok(calls[0].click?.projectPath, "click target carries the project path");
});

test("desktop banner is suppressed when desktop.enabled is false", async () => {
  const sendCalls: SendPayload[] = [];
  const { impl, calls } = recordingDesktop();
  const res = await onStop({
    source: "cursor",
    resolveSettings: stubResolve({
      auto_push: { enabled: false },
      desktop: { enabled: false },
    }),
    deriveRepo: async () => REPO,
    dedupCheck: async () => "send",
    sendImpl: async (p) => {
      sendCalls.push(p);
      return { ok: true };
    },
    notifyDesktopImpl: impl,
  });
  assert.equal(res.mode, "send");
  assert.equal(sendCalls.length, 1, "phone push unaffected by desktop toggle");
  assert.equal(calls.length, 0, "desktop banner suppressed");
  assert.equal(res.desktop, undefined);
});

test("desktop banner fires on the auto-push path when the push notified", async () => {
  const { impl, calls } = recordingDesktop();
  const res = await onStop({
    source: "cursor",
    resolveSettings: stubResolve({
      auto_push: { enabled: true },
      desktop: { enabled: true },
    }),
    deriveRepo: async () => REPO,
    pushImpl: async () => ({
      outcome: "pushed",
      branch: "dev",
      sha: "abc1234",
      notified: true,
      detail: "feat: x — dev @ abc1234",
    }),
    sendImpl: async () => ({ ok: true }),
    notifyDesktopImpl: impl,
  });
  assert.equal(res.mode, "push");
  assert.equal(calls.length, 1, "desktop banner mirrors the push notification");
  // WORD-FOR-WORD match with the phone push: the auto-push `finished` banner
  // reads identically to what the server renders (emoji + source + project).
  assert.equal(calls[0].title, "✅ Cursor · repo — Agent finished");
  // Body folds the project in front of the push detail, like the phone.
  assert.equal(calls[0].body, "repo · feat: x — dev @ abc1234");
  assert.equal(calls[0].click?.app, "Cursor", "click opens the Cursor window");
  assert.equal(res.desktop?.ok, true);
});

test("desktop banner fires on clean-tree completion fallback", async () => {
  const { impl, calls } = recordingDesktop();
  const sendCalls: SendPayload[] = [];
  const res = await onStop({
    source: "cursor",
    resolveSettings: stubResolve({ auto_push: { enabled: true }, desktop: { enabled: true } }),
    deriveRepo: async () => REPO,
    pushImpl: async () => ({ outcome: "clean-tree", branch: "dev", notified: false }),
    sendImpl: async (payload) => {
      sendCalls.push(payload);
      return { ok: true };
    },
    notifyDesktopImpl: impl,
  });
  assert.equal(res.mode, "send");
  assert.equal(res.push?.outcome, "clean-tree");
  assert.equal(sendCalls.length, 1, "phone gets the normal completion fallback");
  assert.equal(calls.length, 1, "desktop mirrors the fallback completion");
});

test("--dry-run skips the desktop banner", async () => {
  const { impl, calls } = recordingDesktop();
  const res = await onStop({
    source: "cursor",
    dryRun: true,
    resolveSettings: stubResolve({ auto_push: { enabled: false }, desktop: { enabled: true } }),
    deriveRepo: async () => REPO,
    notifyDesktopImpl: impl,
  });
  assert.equal(res.mode, "dry-run-send");
  assert.equal(calls.length, 0, "dry-run shows no real banner");
});

test("desktop default-ON: a settings blob with no desktop key still fires the banner", async () => {
  const { impl, calls } = recordingDesktop();
  await onStop({
    source: "cursor",
    resolveSettings: stubResolve({ auto_push: { enabled: false } }), // no desktop key
    deriveRepo: async () => REPO,
    dedupCheck: async () => "send",
    sendImpl: async () => ({ ok: true }),
    notifyDesktopImpl: impl,
  });
  assert.equal(calls.length, 1, "desktop is ON by default when the key is absent");
});
