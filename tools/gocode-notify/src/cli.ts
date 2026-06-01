#!/usr/bin/env node
// gocode-notify CLI entrypoint.
//
// This is the SCAFFOLD only (Milestone A, task 1). Individual subcommands
// (login / send / test / setup / status / mcp / uninstall) are implemented in
// later milestones. For now the entrypoint resolves help/version and reports
// not-yet-implemented for the known commands so the bin is wired and testable.
import { realpathSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { VERSION } from "./version.js";
import { login } from "./login.js";

/** Subcommands the finished CLI will expose (see PRD §4.1). */
export const COMMANDS = [
  "login",
  "send",
  "test",
  "setup",
  "status",
  "mcp",
  "uninstall",
] as const;

export type Command = (typeof COMMANDS)[number];

export function printHelp(): void {
  console.log(
    [
      `gocode-notify v${VERSION}`,
      "",
      "Free phone notifications for any coding agent via the GoCode app.",
      "",
      "Usage: gocode-notify <command> [options]",
      "",
      "Commands:",
      "  login      Pair this machine with your GoCode account",
      "  send       Send a single push notification",
      "  test       Send a canned test push",
      "  setup      Pair + detect runtimes + write configs",
      "  status     Report credentials / server / detected runtimes",
      "  mcp        Run as an MCP server over stdio",
      "  uninstall  Remove entries this tool added",
      "",
      "  -h, --help     Show this help",
      "  -v, --version  Print the version",
    ].join("\n"),
  );
}

/**
 * Parse `--flag value` / `--flag=value` pairs from an argv slice. A flag with no
 * following value (end of argv or another `--flag` next) becomes a boolean
 * `true`. Bare positionals are ignored — the CLI is flag-driven. Used by
 * subcommand handlers; kept tiny to honour the zero-dep rule (no arg library).
 */
export function parseFlags(argv: readonly string[]): Map<string, string | true> {
  const flags = new Map<string, string | true>();
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (!arg.startsWith("--")) continue;
    const eq = arg.indexOf("=");
    if (eq !== -1) {
      flags.set(arg.slice(2, eq), arg.slice(eq + 1));
      continue;
    }
    const key = arg.slice(2);
    const next = argv[i + 1];
    if (next !== undefined && !next.startsWith("--")) {
      flags.set(key, next);
      i++;
    } else {
      flags.set(key, true);
    }
  }
  return flags;
}

/** Read a flag as a string, or undefined when absent / passed as a bare boolean. */
function flagString(flags: Map<string, string | true>, name: string): string | undefined {
  const v = flags.get(name);
  return typeof v === "string" ? v : undefined;
}

/** Handle `gocode-notify login [--code N] [--label "..."] [--server URL]`. */
async function cmdLogin(args: readonly string[]): Promise<number> {
  const flags = parseFlags(args);
  const result = await login({
    code: flagString(flags, "code"),
    label: flagString(flags, "label"),
    server: flagString(flags, "server"),
  });
  if (result.ok && result.credentials) {
    console.log(`✓ Paired as ${result.credentials.user_id} (${result.credentials.label}).`);
    console.log("  Credentials saved to ~/.gocode/credentials");
    return 0;
  }
  console.error(`gocode-notify login: ${result.error ?? "pairing failed"}`);
  return 1;
}

/** Synchronous dispatcher: help/version/unknown + not-yet-implemented commands. */
export function run(argv: readonly string[]): number {
  const cmd = argv[0];

  if (cmd === undefined || cmd === "help" || cmd === "--help" || cmd === "-h") {
    printHelp();
    return 0;
  }

  if (cmd === "version" || cmd === "--version" || cmd === "-v") {
    console.log(VERSION);
    return 0;
  }

  if ((COMMANDS as readonly string[]).includes(cmd)) {
    console.error(`gocode-notify: command "${cmd}" is not implemented yet.`);
    return 1;
  }

  console.error(`gocode-notify: unknown command "${cmd}". Run "gocode-notify --help".`);
  return 2;
}

/**
 * Async dispatcher used by the bin entrypoint. Routes commands that perform I/O
 * (currently `login`) to their async handlers and delegates everything else to
 * the synchronous {@link run}.
 */
export async function runAsync(argv: readonly string[]): Promise<number> {
  const cmd = argv[0];
  if (cmd === "login") return cmdLogin(argv.slice(1));
  return run(argv);
}

/**
 * True when this module is the process entrypoint (run as the `gocode-notify`
 * bin), false when imported (e.g. by tests). Resolves symlinks (npm installs
 * the bin as a `.bin/` symlink) and uses `fileURLToPath` so paths with spaces
 * and Windows drive paths compare correctly.
 */
export function isMainModule(): boolean {
  const entry = process.argv[1];
  if (entry === undefined) return false;
  try {
    return realpathSync(entry) === fileURLToPath(import.meta.url);
  } catch {
    return false;
  }
}

// Only run when invoked as a binary, not when imported by tests.
if (isMainModule()) {
  runAsync(process.argv.slice(2)).then(
    (code) => process.exit(code),
    (err) => {
      console.error(`gocode-notify: ${err instanceof Error ? err.message : String(err)}`);
      process.exit(1);
    },
  );
}
