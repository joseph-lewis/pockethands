// Tests for the DETERMINISTIC commit-message fallback (PRD §2.3, task T-C1).
// These pin the pure-function contract: no network, no git, no clock — just a
// staged diff/stat fixture in, a deterministic message string out. The AI
// resolution chain (T-C2) is layered on top of these and tested separately.
import { test } from "node:test";
import assert from "node:assert/strict";

import {
  buildDeterministicMessage,
  inferCommitType,
  parseNumstat,
  type FileStat,
} from "../src/commit_message.js";

// ── parseNumstat ───────────────────────────────────────────────────────────

test("parseNumstat parses tab-separated added/deleted/path records", () => {
  const numstat = "12\t5\tsrc/push.ts\n3\t1\tdocs/notes.md";
  assert.deepEqual(parseNumstat(numstat), [
    { path: "src/push.ts", added: 12, deleted: 5 },
    { path: "docs/notes.md", added: 3, deleted: 1 },
  ]);
});

test("parseNumstat marks binary files (git reports '-' counts) as +0 -0 binary", () => {
  const [stat] = parseNumstat("-\t-\tassets/logo.png");
  assert.deepEqual(stat, { path: "assets/logo.png", added: 0, deleted: 0, binary: true });
});

test("parseNumstat skips blank/malformed lines and tolerates CRLF + trailing newline", () => {
  const numstat = "\r\n7\t0\tsrc/a.ts\r\ngarbage line without tabs\n\n0\t0\tsrc/b.ts\n";
  assert.deepEqual(parseNumstat(numstat), [
    { path: "src/a.ts", added: 7, deleted: 0 },
    { path: "src/b.ts", added: 0, deleted: 0 },
  ]);
});

test("parseNumstat preserves rename records verbatim in the path", () => {
  const [stat] = parseNumstat("4\t2\tsrc/{old.ts => new.ts}");
  assert.equal(stat.path, "src/{old.ts => new.ts}");
});

test("parseNumstat returns [] for empty input", () => {
  assert.deepEqual(parseNumstat(""), []);
  assert.deepEqual(parseNumstat("\n\n  \n"), []);
});

// ── inferCommitType ────────────────────────────────────────────────────────

test("inferCommitType → docs when every path is markdown", () => {
  assert.equal(inferCommitType(["docs/a.md", "docs/sub/b.mdx", "README.md"]), "docs");
});

test("inferCommitType → test when every path is a test dir or .test/.spec file", () => {
  assert.equal(inferCommitType(["test/foo.test.ts", "tests/bar.ts", "src/x.spec.ts"]), "test");
  assert.equal(inferCommitType(["pkg/__tests__/baz.js"]), "test");
});

test("inferCommitType → chore for lockfiles / known config / dotfiles", () => {
  assert.equal(inferCommitType(["package-lock.json", "tsconfig.json", ".gitignore"]), "chore");
  assert.equal(inferCommitType(["pnpm-lock.yaml"]), "chore");
  assert.equal(inferCommitType(["vite.config.ts"]), "chore");
});

test("inferCommitType → feat for source code and for ANY mixed changeset", () => {
  assert.equal(inferCommitType(["src/push.ts"]), "feat");
  // A source file + its markdown doc + its test is a real change → feat, not docs/test.
  assert.equal(inferCommitType(["src/push.ts", "docs/push.md", "test/push.test.ts"]), "feat");
});

test("inferCommitType → feat for an empty changeset (safe default)", () => {
  assert.equal(inferCommitType([]), "feat");
});

// ── buildDeterministicMessage ──────────────────────────────────────────────

test("buildDeterministicMessage renders the full §2.3 template", () => {
  const files: FileStat[] = [
    { path: "src/push.ts", added: 40, deleted: 2 },
    { path: "src/commit_message.ts", added: 120, deleted: 0 },
  ];
  const msg = buildDeterministicMessage({ files, branch: "dev", source: "cursor" });
  assert.equal(
    msg,
    "feat: 2 files changed on dev\n\n" +
      "src/push.ts | +40 -2\n" +
      "src/commit_message.ts | +120 -0\n\n" +
      "Auto-committed by GoCode Notify (source: cursor).",
  );
});

test("buildDeterministicMessage uses the singular 'file' for exactly one change", () => {
  const msg = buildDeterministicMessage({
    files: [{ path: "docs/readme.md", added: 1, deleted: 0 }],
    branch: "main",
    source: "claude_code",
  });
  assert.match(msg, /^docs: 1 file changed on main\n/);
  assert.match(msg, /Auto-committed by GoCode Notify \(source: claude_code\)\.$/);
});

test("buildDeterministicMessage collapses the stat block to 10 lines + '...and M more'", () => {
  const files: FileStat[] = Array.from({ length: 13 }, (_, i) => ({
    path: `src/file${i}.ts`,
    added: i,
    deleted: 0,
  }));
  const msg = buildDeterministicMessage({ files, branch: "feature/x", source: "opencode" });
  const lines = msg.split("\n");
  // subject, blank, 10 stat lines, "...and 3 more", blank, footer.
  assert.equal(lines[0], "feat: 13 files changed on feature/x");
  const statLines = lines.filter((l) => l.includes(" | +"));
  assert.equal(statLines.length, 10);
  assert.match(msg, /\n\.\.\.and 3 more\n/);
});

test("buildDeterministicMessage renders binary files as '| bin'", () => {
  const msg = buildDeterministicMessage({
    files: [{ path: "assets/logo.png", added: 0, deleted: 0, binary: true }],
    branch: "dev",
    source: "cursor",
  });
  assert.match(msg, /^feat: 1 file changed on dev\n\nassets\/logo\.png \| bin\n/);
});

test("buildDeterministicMessage is total on an empty changeset (no stray blank line)", () => {
  const msg = buildDeterministicMessage({ files: [], branch: "dev", source: "cursor" });
  assert.equal(
    msg,
    "feat: 0 files changed on dev\n\nAuto-committed by GoCode Notify (source: cursor).",
  );
});

test("buildDeterministicMessage composes with parseNumstat end-to-end", () => {
  const numstat = "5\t1\tdocs/a.md\n2\t0\tdocs/b.md";
  const msg = buildDeterministicMessage({
    files: parseNumstat(numstat),
    branch: "docs-update",
    source: "cursor",
  });
  assert.match(msg, /^docs: 2 files changed on docs-update\n/);
  assert.match(msg, /docs\/a\.md \| \+5 -1/);
});

test("buildDeterministicMessage is deterministic (same input → same output)", () => {
  const input = {
    files: [{ path: "src/x.ts", added: 1, deleted: 1 }],
    branch: "dev",
    source: "cursor",
  };
  assert.equal(buildDeterministicMessage(input), buildDeterministicMessage(input));
});
