"""Server-side sandbox auto-push (gocode-notify PRD §4 — surface P2). Task T-P1.

When a user drives an agent from the **phone app**, the work happens in their
per-user OpenHands sandbox working copy — not on a dev machine. This module
mirrors the dev-machine CLI push flow (``push.ts`` ``pushOnStop`` — PRD §2.1
steps 3–9) inside that sandbox, gated on the user's Notify settings (PRD §3).

What this module owns (T-P1):

* **The sandbox turn-completion hook** (:func:`on_sandbox_turn_complete`) — the
  "locate/define the sandbox turn-completion hook" deliverable. It hangs off the
  SAME place the existing ``finished`` push fires (the agent-state-change
  surface — see ``hooks.py``), extracts the user + sandbox working copy + repo
  identity defensively, loads the user's merged Notify settings, and runs the
  git flow. Like ``hooks.py`` it is *best-effort + total*: it NEVER raises into
  the session loop (PRD §4 / §5.7 "never block the agent").
* **The git flow itself** (:func:`maybe_auto_push`) — steps 3–9 of §2.1, driven
  entirely through an INJECTED :class:`GitRunner` so it is unit-testable with a
  fake ``git`` and a temp repo (zero real subprocesses required):

      gate-off no-op · not-a-repo no-op · branch resolution + protected-branch
      guard · clean-tree no-op · compose commit message · commit (-F tempfile) ·
      fast-forward push (NEVER --force) · non-FF rejection → ``push-rejected`` ·
      success → ``pushed`` (the commit summary is handed back so the EXISTING
      state-change push carries it — do NOT double-send, PRD §4).

What this module deliberately does NOT do (kept out of scope for T-P1):

* **The AI commit message via the active LLM profile** (PRD §4 / §2.3) — that is
  **T-P2**. :func:`maybe_auto_push` takes an injectable ``compose`` callback and
  defaults to the deterministic fallback (:func:`build_deterministic_message`,
  the Python mirror of ``commit_message.ts`` ``buildDeterministicMessage``), so
  T-P2 swaps the LLM summariser in without touching the git flow.
* **Settings READ/WRITE HTTP surface** (PRD §3.3) — that is the routes (T-S4).
  This module reads the stored blobs straight from the ORM (:func:`load_merged_settings`),
  scoped to the auth-resolved ``user_id`` so per-user isolation (PRD §0.4) holds.

Per-user isolation: every settings read filters by ``user_id`` and every git
command runs inside the caller-supplied sandbox ``work_dir`` — there is no path
by which one user's turn touches another user's repo (PRD §4 / AC-6).
"""

from __future__ import annotations

import logging
import os
import re
import subprocess  # noqa: S404 — git is invoked with a fixed argv list, never a shell
import tempfile
from dataclasses import dataclass
from typing import Any, Callable, Optional, Sequence

from .notify_settings_schema import (
    SETTINGS_VERSION,
    default_settings,
    deep_merge,
    merge_settings,
)

logger = logging.getLogger(__name__)


# --------------------------------------------------------------------------
# Git runner seam (injected with a fake in tests; defaults to subprocess)
# --------------------------------------------------------------------------


@dataclass(frozen=True)
class GitResult:
    """Result of one ``git`` invocation. The runner NEVER raises — failures are
    surfaced as a non-zero :attr:`code` (a spawn error maps to ``127``), exactly
    like the CLI ``GitResult`` contract, so the flow can treat "git missing /
    not a repo" as a clean no-op instead of an exception."""

    code: int
    stdout: str = ""
    stderr: str = ""


# Runs a single ``git <args>`` invocation in the sandbox repo and returns a
# :class:`GitResult`. Injected with a fake in tests.
GitRunner = Callable[[Sequence[str]], GitResult]


def make_git_runner(work_dir: str) -> GitRunner:
    """Default git runner: run ``git <args>`` in ``work_dir`` and capture output.

    NEVER raises — a spawn failure (e.g. ``git`` not on PATH, or ``work_dir``
    missing) resolves to a non-zero code so the flow degrades to a no-op rather
    than bubbling an exception into the session loop (PRD §4 / §5.7).
    """

    def _run(args: Sequence[str]) -> GitResult:
        try:
            proc = subprocess.run(  # noqa: S603 — fixed argv, no shell, trusted git
                ["git", *args],
                cwd=work_dir,
                capture_output=True,
                text=True,
                check=False,
            )
        except (OSError, ValueError) as exc:
            return GitResult(code=127, stdout="", stderr=str(exc))
        return GitResult(code=proc.returncode, stdout=proc.stdout, stderr=proc.stderr)

    return _run


# --------------------------------------------------------------------------
# Deterministic commit message (Python mirror of commit_message.ts T-C1)
# --------------------------------------------------------------------------


@dataclass(frozen=True)
class FileStat:
    """Per-file line delta, parsed from ``git diff --staged --numstat``."""

    path: str
    added: int = 0
    deleted: int = 0
    binary: bool = False


_MAX_STAT_LINES = 10

_MARKDOWN_RE = re.compile(r"\.(?:md|mdx|markdown)$", re.IGNORECASE)
_TEST_DIR_RE = re.compile(r"(?:^|/)(?:tests?|__tests__|spec|specs)/", re.IGNORECASE)
_TEST_FILE_RE = re.compile(r"(?:^|/)[^/]*\.(?:test|spec)\.[^/]+$", re.IGNORECASE)
_LOCKFILE_RE = re.compile(
    r"(?:^|/)(?:package-lock\.json|yarn\.lock|pnpm-lock\.yaml|pubspec\.lock|"
    r"poetry\.lock|Cargo\.lock|Gemfile\.lock|composer\.lock)$",
    re.IGNORECASE,
)
_CONFIG_FILE_RE = re.compile(
    r"(?:^|/)(?:package\.json|tsconfig(?:\.[^/]+)?\.json|pubspec\.yaml|\.gitignore|"
    r"\.gitattributes|\.editorconfig|\.npmrc|\.nvmrc|\.eslintrc(?:\.[^/]+)?|"
    r"\.prettierrc(?:\.[^/]+)?|[^/]*\.config\.[^/]+)$",
    re.IGNORECASE,
)


def _is_docs_path(path: str) -> bool:
    return bool(_MARKDOWN_RE.search(path))


def _is_test_path(path: str) -> bool:
    return bool(_TEST_DIR_RE.search(path) or _TEST_FILE_RE.search(path))


def _is_chore_path(path: str) -> bool:
    return bool(_LOCKFILE_RE.search(path) or _CONFIG_FILE_RE.search(path))


def infer_commit_type(paths: Sequence[str]) -> str:
    """Infer the conventional-commit ``<type>`` prefix from changed paths (§2.3).

    Precedence ``docs → test → chore → feat`` with *every-path* semantics: a
    mixed changeset falls through to ``feat`` (the safe, honest default). Mirrors
    ``commit_message.ts`` ``inferCommitType`` exactly for cross-surface parity.
    """
    if not paths:
        return "feat"
    if all(_is_docs_path(p) for p in paths):
        return "docs"
    if all(_is_test_path(p) for p in paths):
        return "test"
    if all(_is_chore_path(p) for p in paths):
        return "chore"
    return "feat"


def parse_numstat(numstat: str) -> list[FileStat]:
    """Parse ``git diff --staged --numstat`` into :class:`FileStat`s.

    One tab-separated ``added\\tdeleted\\tpath`` record per file; binary files
    report ``-`` for both counts. Blank/malformed lines are skipped (forgiving —
    this feeds a best-effort commit message, never a hard gate).
    """
    out: list[FileStat] = []
    for raw_line in numstat.split("\n"):
        line = raw_line.rstrip("\r")
        if not line.strip():
            continue
        m = re.match(r"^(\d+|-)\t(\d+|-)\t(.+)$", line)
        if not m:
            continue
        added_raw, deleted_raw, path = m.group(1), m.group(2), m.group(3)
        binary = added_raw == "-" or deleted_raw == "-"
        out.append(
            FileStat(
                path=path,
                added=0 if added_raw == "-" else int(added_raw),
                deleted=0 if deleted_raw == "-" else int(deleted_raw),
                binary=binary,
            )
        )
    return out


def _stat_line(f: FileStat) -> str:
    if f.binary:
        return f"{f.path} | bin"
    return f"{f.path} | +{f.added} -{f.deleted}"


def build_deterministic_message(
    files: Sequence[FileStat], branch: str, source: str
) -> str:
    """Build the deterministic fallback commit message (PRD §2.3 template):

        <type>: <N> file(s) changed on <branch>

        <up to 10 "path | +A -D" lines, then "...and M more">

        Auto-committed by GoCode Notify (source: <source>).

    Pure + total: same input → same string; never raises on an empty changeset
    (the caller owns the clean-tree no-op gate). Python mirror of
    ``commit_message.ts`` ``buildDeterministicMessage``.
    """
    commit_type = infer_commit_type([f.path for f in files])
    n = len(files)
    noun = "file" if n == 1 else "files"
    subject = f"{commit_type}: {n} {noun} changed on {branch}"

    shown = list(files[:_MAX_STAT_LINES])
    lines = [_stat_line(f) for f in shown]
    more = n - len(shown)
    if more > 0:
        lines.append(f"...and {more} more")
    stat_block = "\n".join(lines)

    footer = f"Auto-committed by GoCode Notify (source: {source})."
    if stat_block == "":
        return f"{subject}\n\n{footer}"
    return f"{subject}\n\n{stat_block}\n\n{footer}"


# The commit-message composer seam. T-P1 defaults to the deterministic builder;
# T-P2 injects the active-LLM-profile summariser (with this as its fallback).
# Returns ``(message, generator)`` where generator is "deterministic" | "ai".
CommitComposer = Callable[[Sequence[FileStat], str, str], tuple[str, str]]


def _default_compose(
    files: Sequence[FileStat], branch: str, source: str
) -> tuple[str, str]:
    return build_deterministic_message(files, branch, source), "deterministic"


# --------------------------------------------------------------------------
# The git flow (PRD §2.1 steps 3–9, sandbox edition)
# --------------------------------------------------------------------------


# Branches we refuse to auto-push to unless ``allow_protected`` is explicitly on
# (PRD §0.5). Mirrors ``push.ts`` ``PROTECTED_BRANCHES``.
PROTECTED_BRANCHES = frozenset({"main", "master"})


def is_protected_branch(branch: str) -> bool:
    return branch.strip() in PROTECTED_BRANCHES


# Discrete outcomes of :func:`maybe_auto_push` — mirrors ``push.ts`` PushOutcome.
SandboxPushOutcome = str  # one of the literals documented below


@dataclass(frozen=True)
class SandboxPushResult:
    """Structured result of one sandbox push attempt. Always returned (the flow
    never raises) so the caller treats every path as a clean no-op for the
    session loop (PRD §4)."""

    outcome: SandboxPushOutcome
    branch: Optional[str] = None
    sha: Optional[str] = None
    message: Optional[str] = None
    generator: Optional[str] = None
    detail: Optional[str] = None
    # The push remote (resolved at step 4). Surfaced so the turn hook can build
    # the §4 conflict record / git_conflict signal without re-resolving it.
    remote: Optional[str] = None
    # Unmerged files reported by git on a ``conflict-aborted`` outcome (PRD §3
    # step 3b). Empty list if git reported none; ``None`` on every other outcome.
    conflicting_files: Optional[list[str]] = None
    # The commit summary the EXISTING state-change push should carry in its body
    # so we never double-send our own notification (PRD §4). Set only on a push.
    notification_title: Optional[str] = None
    notification_body: Optional[str] = None


# Outcome literals (documented for readers; SandboxPushOutcome is just ``str``):
#   "disabled"                  auto-push OFF for this repo (gate) / no settings
#   "not-a-repo"                not inside a git work tree / git unavailable
#   "protected-branch-skipped"  resolved branch is protected & guard is on
#   "clean-tree"                nothing staged after `git add -A`
#   "commit-failed"             `git commit` returned non-zero
#   "push-rejected"             push rejected (non-FF / any failure)
#   "conflict-aborted"          remote moved; pull --rebase hit a conflict → rebase
#                               aborted (tree restored), NOT pushed, conflict
#                               persisted + git_conflict push enqueued (PRD §3/§4)
#   "pushed"                    success: committed + fast-forward pushed
#   "dry-run"                   resolved + reported, no git writes


def _clean_branch(value: Any) -> Optional[str]:
    if not isinstance(value, str):
        return None
    t = value.strip()
    return None if t == "" else t


def resolve_branch(git: GitRunner, auto_push: dict[str, Any]) -> tuple[str, Optional[str]]:
    """Resolve the effective push branch (PRD §2.4) → ``(branch, note)``.

    1. per-repo override ``auto_push.branch`` (present only on a merged repo blob),
    2. else global ``auto_push.default_branch``,
    3. else the current checked-out branch.

    A CONFIGURED branch that does not exist locally falls back to the current
    branch (never auto-created) with an explanatory ``note``. Mirrors
    ``push.ts`` ``resolveBranch``.
    """
    current = git(["rev-parse", "--abbrev-ref", "HEAD"]).stdout.strip()
    configured = _clean_branch(auto_push.get("branch")) or _clean_branch(
        auto_push.get("default_branch")
    )
    if not configured or configured == current:
        return current, None
    exists = git(["rev-parse", "--verify", "--quiet", f"refs/heads/{configured}"]).code == 0
    if exists:
        return configured, None
    return (
        current,
        f'configured branch "{configured}" not found locally — '
        f'used current branch "{current}"',
    )


def _subject_of(message: str) -> str:
    return message.split("\n", 1)[0].strip()


def _is_non_fast_forward(stderr: str) -> bool:
    """True when git's push stderr signals a non-fast-forward / rejected push."""
    return bool(
        re.search(
            r"\b(non-fast-forward|rejected|fetch first|tip of your current "
            r"branch is behind)\b",
            stderr,
            re.IGNORECASE,
        )
    )


def _first_line(text: str) -> str:
    for line in text.split("\n"):
        if line.strip():
            return line.strip()
    return ""


def is_fast_forward_possible(git: GitRunner, remote: str, branch: str) -> bool:
    """After a ``git fetch``, decide whether a plain (fast-forward) push is
    possible: true when the remote-tracking ref ``<remote>/<branch>`` is an
    ancestor of (or equal to) HEAD — i.e. we already have everything the remote
    has. False ONLY when the remote has commits we don't (a non-FF push). A
    missing remote ref (brand-new branch fetch didn't create) counts as
    FF-possible. Mirrors ``push.ts`` ``isFastForwardPossible`` exactly.
    """
    ancestor = git(["merge-base", "--is-ancestor", f"{remote}/{branch}", "HEAD"])
    # 0   → remote is an ancestor of HEAD (or equal) → FF push OK.
    # 1   → remote has diverged → non-FF → must `pull --rebase` first.
    # 128 → unknown ref (new branch) → nothing to rebase onto → treat as FF.
    return ancestor.code != 1


def parse_conflict_files(stdout: str) -> list[str]:
    """Parse the unmerged-file list from ``git diff --name-only --diff-filter=U``.
    Mirrors ``push.ts`` ``parseConflictFiles``."""
    return [line.strip() for line in stdout.split("\n") if line.strip()]


def maybe_auto_push(
    *,
    settings: dict[str, Any],
    work_dir: str,
    source: str = "sandbox",
    git: Optional[GitRunner] = None,
    compose: Optional[CommitComposer] = None,
    dry_run: bool = False,
) -> SandboxPushResult:
    """Run the sandbox auto-push git flow (PRD §2.1 steps 2–9). Best-effort +
    total: it NEVER raises — every branch returns a :class:`SandboxPushResult`,
    so a slow/failed push can never wedge the user's sandbox turn (PRD §4 /
    §0.5 "Never block the agent").

    ``settings`` is the ALREADY-MERGED Notify blob for THIS repo (global ←
    per-repo override, §3.6); ``work_dir`` is the sandbox working copy. The
    commit message defaults to the deterministic fallback (T-P1); T-P2 injects
    the active-LLM-profile summariser via ``compose``.
    """
    git = git or make_git_runner(work_dir)
    compose = compose or _default_compose
    auto_push = settings.get("auto_push") or {}

    try:
        # ── Step 2: gate. Fail-safe — anything other than explicit True is OFF. ──
        if auto_push.get("enabled") is not True:
            return SandboxPushResult(outcome="disabled", detail="auto-push disabled")

        # ── Step 3: verify git repo. ──
        inside = git(["rev-parse", "--is-inside-work-tree"])
        if inside.code != 0 or inside.stdout.strip() != "true":
            return SandboxPushResult(
                outcome="not-a-repo", detail="not inside a git work tree"
            )

        # ── Step 4: resolve branch + protected-branch guard (BEFORE staging). ──
        branch, branch_note = resolve_branch(git, auto_push)
        if is_protected_branch(branch) and auto_push.get("allow_protected") is not True:
            return SandboxPushResult(
                outcome="protected-branch-skipped",
                branch=branch,
                detail=(
                    f'"{branch}" is protected and allow_protected is off'
                ),
            )

        remote = _clean_branch(auto_push.get("remote")) or "origin"

        # ── --dry-run: report the resolved target, NO git writes. ──
        if dry_run:
            return SandboxPushResult(
                outcome="dry-run",
                branch=branch,
                detail=branch_note or f"would push to {remote} {branch}",
            )

        # ── Step 5: stage everything, then check for a clean tree. ──
        git(["add", "-A"])
        files = parse_numstat(git(["diff", "--staged", "--numstat"]).stdout)
        if not files:
            return SandboxPushResult(
                outcome="clean-tree", branch=branch, detail="nothing staged"
            )

        # ── Step 6: compose the commit message (deterministic in T-P1). ──
        message, generator = compose(files, branch, source)

        # ── Step 7: commit via `-F <tempfile>` (safe multi-line / quotes). ──
        commit_file = _write_commit_file(message)
        try:
            commit_args = ["commit", "-F", commit_file]
            if auto_push.get("skip_git_hooks") is True:
                commit_args.append("--no-verify")
            committed = git(commit_args)
            if committed.code != 0:
                return SandboxPushResult(
                    outcome="commit-failed",
                    branch=branch,
                    message=message,
                    generator=generator,
                    detail=committed.stderr.strip() or "commit failed",
                )
        finally:
            _remove_commit_file(commit_file)

        sha = git(["rev-parse", "--short", "HEAD"]).stdout.strip() or None

        # ── Step 7.5 (PRD §3): pull-before-push. Default ON; opt out with
        #    `auto_push.pull_before_push: false` (FF-only, the Notify-original
        #    behaviour). Runs AFTER the commit so any local work is already a
        #    commit being rebased atop the remote. Mirrors `push.ts` step 7.5. ──
        if auto_push.get("pull_before_push") is not False:
            # Learn the remote state. A fetch failure (offline / brand-new
            # branch) falls through to the plain push, which still handles a
            # non-FF rejection safely.
            fetched = git(["fetch", remote, branch])
            if fetched.code == 0 and not is_fast_forward_possible(git, remote, branch):
                # Remote moved — a plain push would be non-FF. Rebase our commit
                # atop it. NEVER auto-resolve (-X theirs/ours) — that loses work;
                # reasoned resolution is AI-Solve's job (PRD §5), user-initiated.
                pulled = git(["pull", "--rebase", "--autostash", remote, branch])
                if pulled.code != 0:
                    # A REAL conflict (or pull failure): RESTORE the tree
                    # byte-for-byte and do NOT push. `--autostash` restores any
                    # stray changes on abort (PRD §3 step 3b).
                    conflicting = parse_conflict_files(
                        git(["diff", "--name-only", "--diff-filter=U"]).stdout
                    )
                    git(["rebase", "--abort"])
                    file_list = ", ".join(conflicting) if conflicting else "remote changes"
                    n = len(conflicting) or "remote"
                    body = (
                        f"{branch} — remote changed; rebase conflicts in {n} "
                        "file(s). Pull + resolve (or use AI-Solve)."
                    )
                    return SandboxPushResult(
                        outcome="conflict-aborted",
                        branch=branch,
                        remote=remote,
                        sha=sha,
                        message=message,
                        generator=generator,
                        conflicting_files=conflicting,
                        detail=f"rebase conflict aborted; not pushed ({file_list})",
                        # Carried for the turn hook to shape the §4 git_conflict
                        # push (an error-class, deep-linked notification).
                        notification_title="Push needs a merge",
                        notification_body=body,
                    )
                # Clean rebase: our commit now sits atop the remote → an FF push
                # works. The rebase rewrote HEAD, so refresh the short SHA.
                sha = git(["rev-parse", "--short", "HEAD"]).stdout.strip() or sha

        # ── Step 8: fast-forward push. NEVER --force. ──
        # Push HEAD (where the commit actually landed) to the TARGET ref, so a
        # configured `default_branch`/per-repo `branch` that differs from the
        # checked-out branch is advanced instead of pushing a stale local ref
        # (git would report "Everything up-to-date"). Mirrors `push.ts` intent
        # and fixes the T4 default-branch-targeting defect. `HEAD:<branch>`
        # works identically when the two already match.
        pushed = git(["push", remote, f"HEAD:{branch}"])
        if pushed.code != 0:
            body = (
                "auto-push rejected (remote moved); pull + retry"
                if _is_non_fast_forward(pushed.stderr)
                else f"auto-push failed: {_first_line(pushed.stderr) or 'git push error'}"
            )
            return SandboxPushResult(
                outcome="push-rejected",
                branch=branch,
                sha=sha,
                message=message,
                generator=generator,
                detail=body,
                notification_title="GoCode auto-push failed",
                notification_body=body,
            )

        # ── Step 9: success. Hand the commit summary back so the EXISTING
        #            state-change push carries it (do NOT double-send, §4). ──
        subject = _subject_of(message)
        where = f"{branch} @ {sha}" if sha else branch
        return SandboxPushResult(
            outcome="pushed",
            branch=branch,
            sha=sha,
            message=message,
            generator=generator,
            detail=branch_note,
            notification_title=f"Auto-pushed to {branch}",
            notification_body=f"{subject} — {where}",
        )
    except Exception as exc:  # noqa: BLE001 — defence in depth; never block the turn
        logger.warning(
            "sandbox_push: unexpected error — treated as no-op: %s", exc, exc_info=True
        )
        return SandboxPushResult(outcome="disabled", detail="unexpected error")


def _write_commit_file(message: str) -> str:
    fd, path = tempfile.mkstemp(prefix="gocode-sandbox-commit-", suffix=".txt")
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        fh.write(message)
    return path


def _remove_commit_file(path: str) -> None:
    try:
        os.remove(path)
    except OSError:
        pass


# --------------------------------------------------------------------------
# Settings loader — reads the merged blob for one user+repo (per-user isolated)
# --------------------------------------------------------------------------


def load_merged_settings(
    session_factory: Any,
    user_id: str,
    repo_key: Optional[str] = None,
) -> dict[str, Any]:
    """Return the user's MERGED Notify settings for ``repo_key`` (global ←
    per-repo override, §3.6), filled from the §3.4 defaults.

    Per-user isolation (PRD §0.4 / AC-6): both the global row and the override
    row are looked up by the auth-resolved ``user_id`` — there is no path by
    which another user's row is read. Read-only: unlike the route helper it does
    NOT upsert an unknown ``repo_key`` (a turn-completion hook must never write
    settings rows as a side effect).
    """
    # Imported lazily so this module imports without SQLAlchemy installed (the
    # pure git-flow + deterministic-message paths stay dependency-free for unit
    # tests that inject a fake settings dict directly).
    from .models import NotifyProjectSettings, NotifySettings

    import json

    def _loads(raw: Optional[str]) -> dict[str, Any]:
        if not raw:
            return {}
        try:
            data = json.loads(raw)
        except (TypeError, ValueError):
            return {}
        return data if isinstance(data, dict) else {}

    with session_factory() as session:
        g = session.get(NotifySettings, user_id)
        stored_global = _loads(g.settings_json) if g else {}
        override: dict[str, Any] = {}
        if repo_key:
            row = session.get(NotifyProjectSettings, (user_id, repo_key))
            if row is not None:
                override = _loads(row.overrides_json)

    effective_global = deep_merge(default_settings(), stored_global)
    merged = merge_settings(effective_global, override)
    merged["version"] = SETTINGS_VERSION
    return merged


# --------------------------------------------------------------------------
# The sandbox turn-completion hook (defines the P2 trigger surface)
# --------------------------------------------------------------------------


def _extract_user_id(session: Any) -> Optional[str]:
    """Best-effort pull a user id out of the sandbox session object.

    Mirrors ``hooks.py`` ``_extract_user_id`` so the two surfaces agree on the
    identity shape regardless of which OpenHands release is live.
    """
    for attr in ("user_id", "sub", "owner_id"):
        value = getattr(session, attr, None)
        if value:
            return str(value)
    user_context = getattr(session, "user_context", None)
    if user_context is not None:
        for attr in ("user_id", "sub"):
            value = getattr(user_context, attr, None)
            if value:
                return str(value)
    return None


def _extract_work_dir(session: Any) -> Optional[str]:
    """Best-effort pull the sandbox working-copy path out of the session."""
    for attr in ("work_dir", "workspace_dir", "workspace_root", "repo_dir", "cwd"):
        value = getattr(session, attr, None)
        if value:
            return str(value)
    return None


def _extract_repo_key(session: Any) -> Optional[str]:
    """Best-effort pull the stable repo_key (§2.5) the app/CLI agreed on."""
    value = getattr(session, "repo_key", None)
    return str(value) if value else None


def _extract_conversation_id(session: Any) -> Optional[str]:
    """Best-effort pull a conversation id out of the session object.

    Mirrors ``hooks.py`` ``_extract_conversation_id`` so the §4 conflict record
    keys off the SAME conversation identity the existing state-change push uses
    (the deep-link target, PRD §4)."""
    for attr in ("conversation_id", "sid", "session_id", "id"):
        value = getattr(session, attr, None)
        if value:
            return str(value)
    return None


@dataclass(frozen=True)
class ConflictInfo:
    """The §4 conflict signal handed to the persistence + push-enqueue seams when
    a sandbox auto-push aborts on a rebase conflict (PRD §3 step 3b → §4).

    Carries exactly the fields the §4 ``conversation_conflict`` record and the
    ``git_conflict`` deep-link payload need
    (``{conversation_id, repo_key, branch, remote, conflicting_files[]}``) plus
    the resolved ``user_id`` for per-user isolation. The concrete persistence
    model + the ``git_conflict`` push KIND are a later task; this is the stable
    seam they plug into (mirrors the CLI, which emits the conflict via its
    injected ``send``)."""

    conversation_id: Optional[str]
    user_id: str
    repo_key: Optional[str]
    branch: Optional[str]
    remote: Optional[str]
    conflicting_files: tuple[str, ...]


# The §4 seams (injected with fakes in tests; the real ``conversation_conflict``
# persistence + ``git_conflict`` dispatcher wire into these in a later task).
# Both are best-effort: a seam that raises is swallowed (PRD §4 "never block").
ConflictPersister = Callable[["ConflictInfo"], None]
ConflictPushEnqueuer = Callable[["ConflictInfo"], None]


@dataclass
class SandboxTurnHookResult:
    """What :func:`on_sandbox_turn_complete` did — returned for observability and
    so the wiring layer can stamp the commit summary onto the state-change push."""

    ran: bool = False
    skipped_reason: Optional[str] = None
    push: Optional[SandboxPushResult] = None
    # The §4 conflict signal, set ONLY on a ``conflict-aborted`` push (after the
    # persist + enqueue seams ran). None on every other outcome.
    conflict: Optional[ConflictInfo] = None


def _run_conflict_seam(
    seam: Optional[Callable[["ConflictInfo"], None]],
    info: "ConflictInfo",
    name: str,
) -> None:
    """Invoke a §4 conflict seam best-effort. An unwired seam logs (so the
    conflict is still observable via the returned result); a raising seam is
    swallowed so a persistence/dispatch fault never blocks the turn (PRD §4)."""
    if seam is None:
        logger.info(
            "sandbox_push: %s seam not wired — conflict captured in result only "
            "(conversation_id=%r files=%s)",
            name,
            info.conversation_id,
            list(info.conflicting_files),
        )
        return
    try:
        seam(info)
    except Exception:  # noqa: BLE001 — a seam fault must never block the turn
        logger.warning("sandbox_push: %s seam raised — suppressed", name, exc_info=True)


def on_sandbox_turn_complete(
    session: Any,
    session_factory: Any,
    *,
    git: Optional[GitRunner] = None,
    compose: Optional[CommitComposer] = None,
    settings: Optional[dict[str, Any]] = None,
    llm_summarise: Optional[Callable[[str], str]] = None,
    persist_conflict: Optional[ConflictPersister] = None,
    enqueue_conflict_push: Optional[ConflictPushEnqueuer] = None,
) -> SandboxTurnHookResult:
    """The sandbox turn-completion hook (PRD §4 trigger).

    Hangs off the SAME end-of-turn surface as the existing ``finished`` push
    (``hooks.py`` ``on_agent_state_change``): when a server-side conversation
    turn completes, resolve the user + sandbox working copy + repo identity,
    load the user's merged Notify settings, and run :func:`maybe_auto_push`
    inside the sandbox. On a successful push the commit summary is handed back
    on :class:`SandboxPushResult` so the EXISTING state-change push carries it
    in its body — we never send our own notification (PRD §4 "do not
    double-send").

    Best-effort + total like ``hooks.py``: any failure is swallowed with a
    logged warning so a single hook fault never aborts the session loop
    (PRD §4 / §5.6 / §5.7). ``settings`` may be injected directly (tests /
    callers that already resolved them); otherwise they are loaded from the
    store scoped to the resolved ``user_id`` (per-user isolation, AC-6).

    Commit message (T-P2): pass ``llm_summarise`` — the user's ACTIVE LLM
    PROFILE adapted to a ``Callable[[str], str]`` — to summarise the sandbox
    diff via that model (the user already pays for it → free, PRD §4). When
    given (and no explicit ``compose`` override is supplied) the hook builds an
    LLM-backed composer bound to this turn's git runner, with the deterministic
    message as the guaranteed fallback. With neither, the flow uses the
    deterministic message (T-P1 behaviour).
    """
    try:
        user_id = _extract_user_id(session)
        work_dir = _extract_work_dir(session)
        if not user_id or not work_dir:
            return SandboxTurnHookResult(
                ran=False,
                skipped_reason=(
                    f"missing identity (user_id={user_id!r} work_dir={work_dir!r})"
                ),
            )
        repo_key = _extract_repo_key(session)

        merged = (
            settings
            if settings is not None
            else load_merged_settings(session_factory, user_id, repo_key)
        )

        # T-P2: when an active-LLM-profile summariser is supplied and the caller
        # hasn't injected an explicit composer, build the LLM-backed composer
        # bound to THIS turn's git runner (so it reads the staged sandbox diff)
        # with the deterministic message as its guaranteed fallback.
        effective_git = git
        effective_compose = compose
        if effective_compose is None and llm_summarise is not None:
            effective_git = git or make_git_runner(work_dir)
            # Lazy import keeps the T-P1 git-flow path import-light (and avoids a
            # module-load cycle: sandbox_commit_message imports from this module).
            from .sandbox_commit_message import build_llm_composer

            effective_compose = build_llm_composer(
                llm_summarise, effective_git, settings=merged
            )

        result = maybe_auto_push(
            settings=merged,
            work_dir=work_dir,
            source="sandbox",
            git=effective_git,
            compose=effective_compose,
        )

        # On a push, stamp the commit summary onto the session so the existing
        # state-change push reads it (push_title/push_body — see hooks.py
        # _title_and_body_for). Best-effort: a frozen/locked session just won't
        # carry it and the default title is used.
        if result.outcome in ("pushed", "push-rejected") and result.notification_body:
            try:
                if result.notification_title:
                    setattr(session, "push_title", result.notification_title)
                setattr(session, "push_body", result.notification_body)
            except Exception:  # noqa: BLE001 — never block on a read-only session
                logger.debug(
                    "sandbox_push: could not stamp push body onto session", exc_info=True
                )

        # On a conflict-aborted push (PRD §3 step 3b → §4): build the conflict
        # signal and hand it to the persistence + push-enqueue seams. We do NOT
        # stamp the state-change push here — the conflict is its OWN error-class,
        # deep-linked `git_conflict` push (enqueued via the seam), not the
        # `finished` notification (PRD §4). The concrete `conversation_conflict`
        # model + `git_conflict` kind wire into these seams in a later task.
        conflict: Optional[ConflictInfo] = None
        if result.outcome == "conflict-aborted":
            conflict = ConflictInfo(
                conversation_id=_extract_conversation_id(session),
                user_id=user_id,
                repo_key=repo_key,
                branch=result.branch,
                remote=result.remote,
                conflicting_files=tuple(result.conflicting_files or ()),
            )
            _run_conflict_seam(persist_conflict, conflict, "persist_conflict")
            _run_conflict_seam(enqueue_conflict_push, conflict, "enqueue_conflict_push")

        return SandboxTurnHookResult(ran=True, push=result, conflict=conflict)
    except Exception as exc:  # noqa: BLE001 — last-line defence per PRD §4/§5.7
        logger.warning(
            "sandbox_push: on_sandbox_turn_complete raised — suppressing: %s",
            exc,
            exc_info=True,
        )
        return SandboxTurnHookResult(ran=False, skipped_reason=f"error: {exc}")


__all__ = [
    "GitResult",
    "GitRunner",
    "make_git_runner",
    "FileStat",
    "parse_numstat",
    "infer_commit_type",
    "build_deterministic_message",
    "CommitComposer",
    "PROTECTED_BRANCHES",
    "is_protected_branch",
    "resolve_branch",
    "is_fast_forward_possible",
    "parse_conflict_files",
    "SandboxPushResult",
    "maybe_auto_push",
    "load_merged_settings",
    "ConflictInfo",
    "ConflictPersister",
    "ConflictPushEnqueuer",
    "SandboxTurnHookResult",
    "on_sandbox_turn_complete",
]
