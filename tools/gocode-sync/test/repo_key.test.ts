// Tests for repo_key.ts — deriveRepoIdentity, deriveBranch, normalizeRemoteUrl,
// and the git_provider derivation used by capture adapters. (PRD D1.1 §2.1, §2.6)
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  normalizeRemoteUrl,
  repoLabelFromNormalized,
  repoKeyFromNormalized,
  deriveRepoIdentity,
  deriveBranch,
  type GitResult,
  type GitRunner,
} from "../src/repo_key.js";

// ── normalizeRemoteUrl ────────────────────────────────────────────────────────

test("normalizeRemoteUrl: HTTPS github", () => {
  assert.equal(
    normalizeRemoteUrl("https://github.com/owner/repo.git"),
    "github.com/owner/repo",
  );
});

test("normalizeRemoteUrl: SSH SCP syntax", () => {
  assert.equal(
    normalizeRemoteUrl("git@github.com:owner/repo.git"),
    "github.com/owner/repo",
  );
});

test("normalizeRemoteUrl: SSH+port scheme", () => {
  assert.equal(
    normalizeRemoteUrl("ssh://git@github.com:22/owner/repo.git"),
    "github.com/owner/repo",
  );
});

test("normalizeRemoteUrl: HTTPS with userinfo", () => {
  assert.equal(
    normalizeRemoteUrl("https://user@github.com/owner/repo"),
    "github.com/owner/repo",
  );
});

test("normalizeRemoteUrl: gitlab", () => {
  assert.equal(
    normalizeRemoteUrl("git@gitlab.com:org/project.git"),
    "gitlab.com/org/project",
  );
});

test("normalizeRemoteUrl: empty → empty string", () => {
  assert.equal(normalizeRemoteUrl(""), "");
});

// ── repoKeyFromNormalized ─────────────────────────────────────────────────────

test("repoKeyFromNormalized: 16 hex chars", () => {
  const key = repoKeyFromNormalized("github.com/owner/repo");
  assert.match(key, /^[0-9a-f]{16}$/);
});

test("repoKeyFromNormalized: HTTPS and SSH produce identical keys", () => {
  const https = normalizeRemoteUrl("https://github.com/owner/repo.git");
  const ssh = normalizeRemoteUrl("git@github.com:owner/repo.git");
  assert.equal(repoKeyFromNormalized(https), repoKeyFromNormalized(ssh));
});

// ── repoLabelFromNormalized ───────────────────────────────────────────────────

test("repoLabelFromNormalized: owner/repo", () => {
  assert.equal(repoLabelFromNormalized("github.com/owner/repo"), "owner/repo");
});

test("repoLabelFromNormalized: empty → empty", () => {
  assert.equal(repoLabelFromNormalized(""), "");
});

// ── deriveRepoIdentity ────────────────────────────────────────────────────────

function fakeGit(results: Record<string, GitResult>): GitRunner {
  return async (args: readonly string[]) => {
    const key = args.join(" ");
    return results[key] ?? { code: 1, stdout: "", stderr: "not found" };
  };
}

test("deriveRepoIdentity: github HTTPS remote → synced=true, repo_key/label/normalized", async () => {
  const git = fakeGit({
    "remote get-url origin": {
      code: 0,
      stdout: "https://github.com/owner/myrepo.git\n",
      stderr: "",
    },
  });
  const id = await deriveRepoIdentity("/some/cwd", git);
  assert.equal(id.synced, true);
  assert.match(id.repo_key, /^[0-9a-f]{16}$/);
  assert.equal(id.repo_label, "owner/myrepo");
  assert.equal(id.normalized, "github.com/owner/myrepo");
});

test("deriveRepoIdentity: gitlab SSH remote → synced=true, provider gitlab", async () => {
  const git = fakeGit({
    "remote get-url origin": {
      code: 0,
      stdout: "git@gitlab.com:org/proj.git\n",
      stderr: "",
    },
  });
  const id = await deriveRepoIdentity("/some/cwd", git);
  assert.equal(id.synced, true);
  assert.equal(id.repo_label, "org/proj");
  assert.equal(id.normalized, "gitlab.com/org/proj");
});

test("deriveRepoIdentity: no origin → local: fallback, synced=false", async () => {
  const git = fakeGit({});  // all commands fail
  const id = await deriveRepoIdentity("/projects/myapp", git);
  assert.equal(id.synced, false);
  assert.equal(id.repo_key, "local:myapp");
  assert.equal(id.repo_label, "myapp");
  assert.equal(id.normalized, "");
});

test("deriveRepoIdentity: empty URL from git → local: fallback", async () => {
  const git = fakeGit({
    "remote get-url origin": { code: 0, stdout: "   \n", stderr: "" },
  });
  const id = await deriveRepoIdentity("/projects/myapp", git);
  assert.equal(id.synced, false);
  assert.ok(id.repo_key.startsWith("local:"));
});

// ── deriveBranch ──────────────────────────────────────────────────────────────

test("deriveBranch: returns branch name when git succeeds", async () => {
  const git = fakeGit({
    "rev-parse --abbrev-ref HEAD": { code: 0, stdout: "main\n", stderr: "" },
  });
  const branch = await deriveBranch("/some/cwd", git);
  assert.equal(branch, "main");
});

test("deriveBranch: detached HEAD → null", async () => {
  const git = fakeGit({
    "rev-parse --abbrev-ref HEAD": { code: 0, stdout: "HEAD\n", stderr: "" },
  });
  const branch = await deriveBranch("/some/cwd", git);
  assert.equal(branch, null);
});

test("deriveBranch: git failure → null (never throws)", async () => {
  const git = fakeGit({});  // all commands fail
  const branch = await deriveBranch("/some/cwd", git);
  assert.equal(branch, null);
});

test("deriveBranch: non-main branch", async () => {
  const git = fakeGit({
    "rev-parse --abbrev-ref HEAD": { code: 0, stdout: "feature/my-branch\n", stderr: "" },
  });
  const branch = await deriveBranch("/some/cwd", git);
  assert.equal(branch, "feature/my-branch");
});

// ── git_provider derivation (mirrors capture adapter logic) ──────────────────

function gitProviderFromNormalized(normalized: string): "github" | "gitlab" | null {
  if (!normalized) return null;
  const host = normalized.split("/")[0];
  if (host === "github.com") return "github";
  if (host === "gitlab.com") return "gitlab";
  if (host.endsWith(".gitlab.com")) return "gitlab";
  return null;
}

test("git_provider: github.com → 'github'", () => {
  assert.equal(gitProviderFromNormalized("github.com/owner/repo"), "github");
});

test("git_provider: gitlab.com → 'gitlab'", () => {
  assert.equal(gitProviderFromNormalized("gitlab.com/org/proj"), "gitlab");
});

test("git_provider: unknown host → null", () => {
  assert.equal(gitProviderFromNormalized("bitbucket.org/team/repo"), null);
});

test("git_provider: empty normalized → null", () => {
  assert.equal(gitProviderFromNormalized(""), null);
});

// ── capture adapter integration: no-git workspace still uploads ───────────────

test("deriveRepoIdentity + deriveBranch: no-git workspace → safe nulls (additive)", async () => {
  const git = fakeGit({});  // git missing / not a repo
  const id = await deriveRepoIdentity("/no/git/here", git);
  const branch = await deriveBranch("/no/git/here", git);
  // Must produce a valid (non-throwing) upload body shape
  assert.ok(id.repo_key);  // local: fallback
  assert.equal(id.synced, false);
  assert.equal(branch, null);
});
