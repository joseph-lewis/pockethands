// Commit-message composition for `gocode-notify push-on-stop` (PRD §2.3).
//
// SCOPE OF THIS MODULE (T-C1): the DETERMINISTIC fallback only — the structured
// message built purely from the staged diff stat + branch + agent source, plus
// the cheap path-based `<type>` inference. This path has zero dependencies, never
// touches the network, and never shells out, so it is ALWAYS available and is the
// guaranteed fallback the PRD requires ("the push must NEVER block or fail because
// the AI summary was unavailable" — §0.4).
//
// The local-summariser resolution chain + sanitiser + 8s cap that wrap this
// fallback (the full `composeCommitMessage()` entry point) are T-C2 and will be
// layered on top of these pure functions — they call `buildDeterministicMessage`
// when the AI path is disabled, fails, or times out.
//
// Zero runtime deps — pure parsing + string assembly.

/**
 * The conventional-commit `<type>` prefix inferred from the changed paths.
 * Intentionally a tiny, deterministic set (PRD §2.3) — NOT the full
 * conventional-commits taxonomy. Order of precedence when classifying a changeset
 * is docs → test → chore → feat (see {@link inferCommitType}).
 */
export type CommitType = "docs" | "test" | "chore" | "feat";

/** Per-file line delta, as produced by `git diff --staged --numstat`. */
export interface FileStat {
  /** Repo-relative path (the numstat path field, verbatim). */
  path: string;
  /** Lines added. 0 for binary files (numstat reports `-`). */
  added: number;
  /** Lines deleted. 0 for binary files (numstat reports `-`). */
  deleted: number;
  /** True when git reported `-`/`-` counts (binary blob). */
  binary?: boolean;
}

/** Inputs for the deterministic fallback message. */
export interface DeterministicMessageInput {
  /** Parsed per-file stats for the staged changes (see {@link parseNumstat}). */
  files: FileStat[];
  /** The branch the commit lands on (PRD §2.4 resolution happens upstream). */
  branch: string;
  /** The agent source string, e.g. `cursor` | `claude_code` | `opencode`. */
  source: string;
}

/** Max number of per-file stat lines rendered before collapsing to "...and M more". */
const MAX_STAT_LINES = 10;

const MARKDOWN_RE = /\.(?:md|mdx|markdown)$/i;

// A path counts as "test" if any segment is a conventional test directory, or the
// filename carries a `.test.`/`.spec.` infix (covers TS/JS/Dart/Python conventions).
const TEST_DIR_RE = /(?:^|\/)(?:tests?|__tests__|spec|specs)\//i;
const TEST_FILE_RE = /(?:^|\/)[^/]*\.(?:test|spec)\.[^/]+$/i;

// "chore" = config / lockfiles / dotfiles that aren't product code. Kept deliberately
// conservative: a clear lockfile, a known config filename, or a repo dotfile.
const LOCKFILE_RE = /(?:^|\/)(?:package-lock\.json|yarn\.lock|pnpm-lock\.yaml|pubspec\.lock|poetry\.lock|Cargo\.lock|Gemfile\.lock|composer\.lock)$/i;
const CONFIG_FILE_RE =
  /(?:^|\/)(?:package\.json|tsconfig(?:\.[^/]+)?\.json|pubspec\.yaml|\.gitignore|\.gitattributes|\.editorconfig|\.npmrc|\.nvmrc|\.eslintrc(?:\.[^/]+)?|\.prettierrc(?:\.[^/]+)?|[^/]*\.config\.[^/]+)$/i;

function isDocsPath(path: string): boolean {
  return MARKDOWN_RE.test(path);
}

function isTestPath(path: string): boolean {
  return TEST_DIR_RE.test(path) || TEST_FILE_RE.test(path);
}

function isChorePath(path: string): boolean {
  return LOCKFILE_RE.test(path) || CONFIG_FILE_RE.test(path);
}

/**
 * Infer the commit `<type>` from the changed paths (PRD §2.3), deterministically:
 *   • `docs`  — every path is markdown.
 *   • `test`  — every path lives in a test dir or is a `.test.`/`.spec.` file.
 *   • `chore` — every path is a lockfile / known config / repo dotfile.
 *   • `feat`  — anything else (the catch-all; also the empty-changeset default).
 *
 * "Every path" semantics: a mixed changeset (e.g. a `.ts` source file + its test)
 * falls through to `feat`, which is the safe, honest default for a real change.
 */
export function inferCommitType(paths: string[]): CommitType {
  if (paths.length === 0) return "feat";
  if (paths.every(isDocsPath)) return "docs";
  if (paths.every(isTestPath)) return "test";
  if (paths.every(isChorePath)) return "chore";
  return "feat";
}

/**
 * Parse `git diff --staged --numstat` output into {@link FileStat}s. numstat emits
 * one tab-separated `added\tdeleted\tpath` record per file; binary files report
 * `-` for both counts. Blank lines and malformed records are skipped (forgiving —
 * this feeds a best-effort commit message, never a hard gate).
 *
 * Rename records (`old => new`, `dir/{a => b}/file`) are preserved verbatim in
 * `path`; we do not attempt to expand them — the raw git rendering is fine for a
 * commit-body stat line.
 */
export function parseNumstat(numstat: string): FileStat[] {
  const out: FileStat[] = [];
  for (const rawLine of numstat.split("\n")) {
    const line = rawLine.replace(/\r$/, "");
    if (line.trim() === "") continue;
    const m = line.match(/^(\d+|-)\t(\d+|-)\t(.+)$/);
    if (!m) continue;
    const [, addedRaw, deletedRaw, path] = m;
    const binary = addedRaw === "-" || deletedRaw === "-";
    out.push({
      path,
      added: addedRaw === "-" ? 0 : Number.parseInt(addedRaw, 10),
      deleted: deletedRaw === "-" ? 0 : Number.parseInt(deletedRaw, 10),
      ...(binary ? { binary: true } : {}),
    });
  }
  return out;
}

/** Render one file's stat line for the commit body: `path | +A -D` (or `| bin`). */
function statLine(f: FileStat): string {
  if (f.binary) return `${f.path} | bin`;
  return `${f.path} | +${f.added} -${f.deleted}`;
}

/**
 * Build the deterministic fallback commit message (PRD §2.3 template):
 *
 *   <type>: <N> file(s) changed on <branch>
 *
 *   <up to 10 "path | +A -D" lines, then "...and M more">
 *
 *   Auto-committed by GoCode Notify (source: <source>).
 *
 * Pure and total: given the same input it always returns the same string, and it
 * never throws on an empty changeset (returns a coherent "0 files" message — the
 * caller is responsible for the clean-tree no-op gate, §2.1 step 5).
 */
export function buildDeterministicMessage({ files, branch, source }: DeterministicMessageInput): string {
  const type = inferCommitType(files.map((f) => f.path));
  const n = files.length;
  const subject = `${type}: ${n} ${n === 1 ? "file" : "files"} changed on ${branch}`;

  const shown = files.slice(0, MAX_STAT_LINES);
  const lines = shown.map(statLine);
  const more = n - shown.length;
  if (more > 0) lines.push(`...and ${more} more`);
  const statBlock = lines.join("\n");

  const footer = `Auto-committed by GoCode Notify (source: ${source}).`;

  // A real changeset always has a stat block; guard the empty case so we never
  // emit a stray blank line that would confuse `git commit -F`.
  return statBlock === ""
    ? `${subject}\n\n${footer}`
    : `${subject}\n\n${statBlock}\n\n${footer}`;
}
