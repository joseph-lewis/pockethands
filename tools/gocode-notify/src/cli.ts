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

/** Pure dispatcher: returns a process exit code, performs no process.exit. */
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
  process.exit(run(process.argv.slice(2)));
}
