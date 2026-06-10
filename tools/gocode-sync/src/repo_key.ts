// `repo_key` derivation — a stable per-repo identity both the dev machine and the
// phone app agree on. Shared logic from gocode-notify (PRD §2.1).
//
//   repo_key = sha256( normalize(git remote get-url origin) )[:16]
//
// normalize() lowercases, strips a trailing `.git`, and canonicalises the SCP
// form `git@github.com:owner/repo` and the URL form
// `https://github.com/owner/repo` to the SAME `github.com/owner/repo` string so
// the two clone styles of one repo derive an IDENTICAL key. If there is no
// `origin` remote we fall back to `local:<basename>` — clearly machine-local
// (not syncable across machines).
//
// Zero runtime deps beyond Node built-ins; the git runner is injectable so this
// is unit-testable with a fake `git` (no real subprocess).
import { createHash } from "node:crypto";
import { spawn } from "node:child_process";
import path from "node:path";

/** A derived repo identity sent alongside synced chats (PRD §2.1). */
export interface RepoIdentity {
  /** The 16-hex-char stable key (sha256 prefix), or `local:<basename>`. */
  repo_key: string;
  /** Friendly `owner/repo` (origin) or the repo basename (local fallback). */
  repo_label: string;
  /**
   * true when derived from an `origin` remote (syncable across machines);
   * false for the `local:<basename>` fallback (this machine only).
   */
  synced: boolean;
  /** The normalized remote URL (host/owner/repo) for git_provider derivation. Empty for local. */
  normalized: string;
}

/** Result of one git invocation. The runner NEVER rejects — failures are codes. */
export interface GitResult {
  /** Process exit code (0 = success). A spawn failure maps to a non-zero code. */
  code: number;
  stdout: string;
  stderr: string;
}

/** Runs a single `git <args>` invocation in the repo. Injected with a fake in tests. */
export type GitRunner = (args: readonly string[]) => Promise<GitResult>;

/**
 * Default git runner — shells out via `child_process.spawn`.
 * NEVER rejects: spawn failures map to { code: non-zero, stdout: "", stderr: error }.
 */
export function makeGitRunner(cwd: string): GitRunner {
  return async (args: readonly string[]): Promise<GitResult> => {
    return new Promise((resolve) => {
      const proc = spawn("git", args, { cwd, stdio: "pipe" });
      let stdout = "";
      let stderr = "";
      proc.stdout?.on("data", (chunk) => (stdout += chunk));
      proc.stderr?.on("data", (chunk) => (stderr += chunk));
      proc.on("close", (code) => resolve({ code: code ?? 1, stdout, stderr }));
      proc.on("error", (err) =>
        resolve({ code: 1, stdout: "", stderr: err.message }),
      );
    });
  };
}

/**
 * Canonicalise a git remote URL to a scheme-/auth-/`.git`-free
 * `host/owner/repo` string so that the SSH and HTTPS clone forms of the same
 * repo normalise IDENTICALLY (PRD §2.1). Returns "" for empty input.
 *
 * Handled forms:
 *   - `https://github.com/owner/repo(.git)`
 *   - `https://user@github.com/owner/repo`        (userinfo stripped)
 *   - `git@github.com:owner/repo(.git)`           (SCP syntax)
 *   - `ssh://git@github.com:22/owner/repo(.git)`  (scheme + port stripped)
 *   - `git://github.com/owner/repo(.git)`
 */
export function normalizeRemoteUrl(raw: string): string {
  let s = raw.trim();
  if (!s) return "";

  // Strip any `scheme://` prefix (https, http, ssh, git, …).
  s = s.replace(/^[a-z][a-z0-9+.-]*:\/\//i, "");
  // Strip `user@` / `user:pass@` userinfo (the leading authority chunk).
  s = s.replace(/^[^@/]+@/, "");

  // If a ':' precedes any '/', it separates host from either an SCP path
  // (`host:owner/repo`) or a port (`host:22/owner/repo`). Canonicalise both to
  // `host/owner/repo`.
  const colon = s.indexOf(":");
  const slash = s.indexOf("/");
  if (colon !== -1 && (slash === -1 || colon < slash)) {
    const host = s.slice(0, colon);
    let rest = s.slice(colon + 1);
    const port = rest.match(/^(\d+)(\/.*)?$/); // `22/owner/repo` or bare `22`
    if (port) rest = port[2] ?? "";
    rest = rest.replace(/^\/+/, "");
    s = rest ? `${host}/${rest}` : host;
  }

  // Collapse duplicate slashes, drop trailing slash + `.git`, lowercase.
  s = s.replace(/\/{2,}/g, "/").replace(/\/+$/, "");
  s = s.replace(/\.git$/i, "");
  return s.toLowerCase();
}

/**
 * Derive a friendly `owner/repo` label from a normalised remote (the last two
 * path segments). Falls back to the final segment, or "" when there is none.
 */
export function repoLabelFromNormalized(normalized: string): string {
  const parts = normalized.split("/").filter(Boolean);
  if (parts.length === 0) return "";
  if (parts.length === 1) return parts[0]; // pathless — shouldn't happen for a real remote
  return parts.slice(-2).join("/");
}

/** The 16-hex-char repo key for a normalised remote URL (PRD §2.1). */
export function repoKeyFromNormalized(normalized: string): string {
  return createHash("sha256").update(normalized).digest("hex").slice(0, 16);
}

/**
 * Resolve this repo's {@link RepoIdentity} via the injected git runner.
 *
 *   - `git remote get-url origin` succeeds with a non-empty URL → key derived
 *     from the normalised URL; `synced: true`.
 *   - no origin (no remote, git missing, not a repo, empty URL) → fall back to
 *     `local:<basename of cwd>`; `synced: false`.
 *
 * Never throws: the runner reports failures as non-zero codes, which map to the
 * local fallback.
 */
export async function deriveRepoIdentity(
  cwd: string = process.cwd(),
  git: GitRunner = makeGitRunner(cwd),
): Promise<RepoIdentity> {
  const res = await git(["remote", "get-url", "origin"]);
  const url = res.code === 0 ? res.stdout.trim() : "";
  const normalized = normalizeRemoteUrl(url);

  if (!normalized) {
    const base = path.basename(path.resolve(cwd)) || "repo";
    return { repo_key: `local:${base}`, repo_label: base, synced: false, normalized: "" };
  }

  return {
    repo_key: repoKeyFromNormalized(normalized),
    repo_label: repoLabelFromNormalized(normalized) || normalized,
    synced: true,
    normalized,
  };
}

/**
 * Derive the git branch (PRD §2.1, §2.6). Returns the current branch name or null
 * when detached/unknown. NEVER throws — git missing/not-a-repo/empty → null.
 */
export async function deriveBranch(
  cwd: string = process.cwd(),
  git: GitRunner = makeGitRunner(cwd),
): Promise<string | null> {
  const res = await git(["rev-parse", "--abbrev-ref", "HEAD"]);
  if (res.code !== 0) return null;
  const branch = res.stdout.trim();
  // "HEAD" means detached
  return branch && branch !== "HEAD" ? branch : null;
}
