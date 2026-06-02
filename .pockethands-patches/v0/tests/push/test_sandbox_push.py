"""Tests for server-side sandbox auto-push (gocode-notify PRD §4, P2). Task T-P1.

Two layers, mirroring the CLI's ``push.ts`` test strategy (PRD §9):

* **Unit** — the git flow (``maybe_auto_push``) driven by a FAKE ``GitRunner``
  (zero real subprocesses, zero network): gate-off no-op · not-a-repo no-op ·
  branch resolution + protected-branch guard · clean-tree no-op · commit-failed ·
  fast-forward push · non-FF → push-rejected · never-force · deterministic
  message; plus the deterministic-message + numstat + branch helpers.
* **Integration** — one pass against a THROWAWAY temp git repo with the REAL
  subprocess runner, proving the actual command strings work end-to-end.
* **Isolation** — ``load_merged_settings`` + the turn-completion hook are scoped
  strictly to the auth-resolved ``user_id`` (PRD §0.4 / AC-6): user A's settings
  and sandbox never leak into user B's turn.
"""
from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

from openhands.server.push.sandbox_push import (
    FileStat,
    GitResult,
    SandboxPushResult,
    build_deterministic_message,
    infer_commit_type,
    is_protected_branch,
    load_merged_settings,
    make_git_runner,
    maybe_auto_push,
    on_sandbox_turn_complete,
    parse_numstat,
    resolve_branch,
)


# --------------------------------------------------------------------------
# A scriptable fake git runner (records argv, returns canned results)
# --------------------------------------------------------------------------


class FakeGit:
    """Maps a git subcommand (first arg) to a canned :class:`GitResult` and
    records every invocation's argv. ``rev-parse`` is special-cased by its
    second arg so the same fake can answer is-inside-work-tree, abbrev-ref,
    --verify, and --short HEAD distinctly."""

    def __init__(self, **canned: GitResult):
        self.canned = canned
        self.calls: list[list[str]] = []

    def __call__(self, args):
        argv = list(args)
        self.calls.append(argv)
        sub = argv[0]
        if sub == "rev-parse":
            if "--is-inside-work-tree" in argv:
                return self.canned.get("is_inside", GitResult(0, "true\n"))
            if "--abbrev-ref" in argv:
                return self.canned.get("abbrev_ref", GitResult(0, "feature-x\n"))
            if "--verify" in argv:
                return self.canned.get("verify", GitResult(1, "", ""))
            if "--short" in argv:
                return self.canned.get("short_sha", GitResult(0, "abc1234\n"))
        if sub == "diff" and "--numstat" in argv:
            return self.canned.get("numstat", GitResult(0, "", ""))
        return self.canned.get(sub, GitResult(0, "", ""))

    def ran(self, *prefix) -> bool:
        return any(call[: len(prefix)] == list(prefix) for call in self.calls)


def _enabled(**auto_push_extra):
    ap = {"enabled": True, "remote": "origin"}
    ap.update(auto_push_extra)
    return {"auto_push": ap}


# --------------------------------------------------------------------------
# Gate + repo guards
# --------------------------------------------------------------------------


def test_gate_off_is_a_no_op():
    git = FakeGit()
    res = maybe_auto_push(settings={"auto_push": {"enabled": False}}, work_dir="/x", git=git)
    assert res.outcome == "disabled"
    # The gate short-circuits BEFORE touching git at all.
    assert git.calls == []


def test_missing_settings_fails_safe_off():
    git = FakeGit()
    res = maybe_auto_push(settings={}, work_dir="/x", git=git)
    assert res.outcome == "disabled"
    assert git.calls == []


def test_not_a_repo_is_a_no_op():
    git = FakeGit(is_inside=GitResult(128, "", "not a git repository"))
    res = maybe_auto_push(settings=_enabled(), work_dir="/x", git=git)
    assert res.outcome == "not-a-repo"
    # Never stages or pushes when it isn't a repo.
    assert not git.ran("add", "-A")
    assert not git.ran("push")


def test_git_missing_maps_to_not_a_repo():
    # The default runner returns code 127 on spawn failure; the flow treats it
    # the same as "not a repo".
    git = FakeGit(is_inside=GitResult(127, "", "git: command not found"))
    res = maybe_auto_push(settings=_enabled(), work_dir="/x", git=git)
    assert res.outcome == "not-a-repo"


# --------------------------------------------------------------------------
# Branch resolution + protected-branch guard
# --------------------------------------------------------------------------


def test_resolve_branch_uses_current_when_unconfigured():
    git = FakeGit(abbrev_ref=GitResult(0, "dev\n"))
    branch, note = resolve_branch(git, {})
    assert branch == "dev"
    assert note is None


def test_resolve_branch_override_takes_precedence_when_it_exists():
    git = FakeGit(abbrev_ref=GitResult(0, "dev\n"), verify=GitResult(0, ""))
    branch, note = resolve_branch(git, {"branch": "release", "default_branch": "main"})
    assert branch == "release"
    assert note is None


def test_resolve_branch_falls_back_to_current_when_configured_missing():
    git = FakeGit(abbrev_ref=GitResult(0, "dev\n"), verify=GitResult(1, ""))
    branch, note = resolve_branch(git, {"default_branch": "ghost"})
    assert branch == "dev"
    assert note is not None and "ghost" in note and "dev" in note


def test_protected_branch_blocked_by_default():
    git = FakeGit(abbrev_ref=GitResult(0, "main\n"))
    res = maybe_auto_push(settings=_enabled(), work_dir="/x", git=git)
    assert res.outcome == "protected-branch-skipped"
    assert res.branch == "main"
    # Guard fires BEFORE staging/committing/pushing.
    assert not git.ran("add", "-A")
    assert not git.ran("push", "origin", "main")


def test_protected_branch_allowed_with_explicit_opt_in():
    git = FakeGit(
        abbrev_ref=GitResult(0, "main\n"),
        numstat=GitResult(0, "1\t0\tfile.py\n"),
        push=GitResult(0, ""),
    )
    res = maybe_auto_push(
        settings=_enabled(allow_protected=True), work_dir="/x", git=git
    )
    assert res.outcome == "pushed"
    assert git.ran("push", "origin", "main")


def test_is_protected_branch_helper():
    assert is_protected_branch("main")
    assert is_protected_branch(" master ")
    assert not is_protected_branch("dev")


# --------------------------------------------------------------------------
# Clean tree / commit / push
# --------------------------------------------------------------------------


def test_clean_tree_is_a_no_op_no_commit():
    git = FakeGit(numstat=GitResult(0, "\n"))  # nothing staged
    res = maybe_auto_push(settings=_enabled(), work_dir="/x", git=git)
    assert res.outcome == "clean-tree"
    assert not git.ran("commit", "-F")
    assert not git.ran("push")


def test_happy_path_commits_pushes_and_returns_summary():
    git = FakeGit(
        abbrev_ref=GitResult(0, "feature-x\n"),
        numstat=GitResult(0, "10\t2\tlib/a.py\n0\t5\tlib/b.py\n"),
        short_sha=GitResult(0, "deadbee\n"),
        push=GitResult(0, ""),
    )
    res = maybe_auto_push(settings=_enabled(), work_dir="/x", git=git)
    assert res.outcome == "pushed"
    assert res.branch == "feature-x"
    assert res.sha == "deadbee"
    assert res.generator == "deterministic"
    # Commit uses -F <tempfile> (never inline -m).
    assert git.ran("commit", "-F")
    assert git.ran("push", "origin", "feature-x")
    # The commit summary is handed back for the existing state-change push.
    assert res.notification_title == "Auto-pushed to feature-x"
    assert "deadbee" in (res.notification_body or "")


def test_never_force_pushes():
    git = FakeGit(
        numstat=GitResult(0, "1\t0\tfile.py\n"),
        push=GitResult(0, ""),
    )
    maybe_auto_push(settings=_enabled(), work_dir="/x", git=git)
    # No git invocation may ever carry --force / -f / --force-with-lease.
    flat = [tok for call in git.calls for tok in call]
    assert "--force" not in flat
    assert "-f" not in flat
    assert "--force-with-lease" not in flat


def test_non_fast_forward_push_is_rejected_not_forced():
    git = FakeGit(
        numstat=GitResult(0, "1\t0\tfile.py\n"),
        push=GitResult(1, "", "! [rejected] main -> main (non-fast-forward)"),
    )
    res = maybe_auto_push(settings=_enabled(), work_dir="/x", git=git)
    assert res.outcome == "push-rejected"
    assert "remote moved" in (res.notification_body or "")
    # Rejection must NOT trigger a force retry.
    assert sum(1 for c in git.calls if c[0] == "push") == 1
    flat = [tok for call in git.calls for tok in call]
    assert "--force" not in flat


def test_generic_push_failure_is_rejected():
    git = FakeGit(
        numstat=GitResult(0, "1\t0\tfile.py\n"),
        push=GitResult(1, "", "fatal: unable to access remote: timeout"),
    )
    res = maybe_auto_push(settings=_enabled(), work_dir="/x", git=git)
    assert res.outcome == "push-rejected"
    assert "auto-push failed" in (res.notification_body or "")


def test_commit_failure_short_circuits_before_push():
    git = FakeGit(
        numstat=GitResult(0, "1\t0\tfile.py\n"),
        commit=GitResult(1, "", "pre-commit hook rejected the change"),
    )
    res = maybe_auto_push(settings=_enabled(), work_dir="/x", git=git)
    assert res.outcome == "commit-failed"
    assert not git.ran("push")


def test_skip_git_hooks_adds_no_verify():
    git = FakeGit(
        numstat=GitResult(0, "1\t0\tfile.py\n"),
        push=GitResult(0, ""),
    )
    maybe_auto_push(settings=_enabled(skip_git_hooks=True), work_dir="/x", git=git)
    commit_call = next(c for c in git.calls if c[0] == "commit")
    assert "--no-verify" in commit_call


def test_dry_run_performs_no_writes():
    git = FakeGit(numstat=GitResult(0, "1\t0\tfile.py\n"))
    res = maybe_auto_push(settings=_enabled(), work_dir="/x", git=git, dry_run=True)
    assert res.outcome == "dry-run"
    assert not git.ran("add", "-A")
    assert not git.ran("commit", "-F")
    assert not git.ran("push")


def test_custom_compose_is_used_and_generator_surfaced():
    git = FakeGit(
        numstat=GitResult(0, "1\t0\tfile.py\n"),
        push=GitResult(0, ""),
    )

    def fake_llm(files, branch, source):
        return "feat: tidy the thing\n\nbody", "ai"

    res = maybe_auto_push(
        settings=_enabled(), work_dir="/x", git=git, compose=fake_llm
    )
    assert res.outcome == "pushed"
    assert res.generator == "ai"
    assert res.message.startswith("feat: tidy the thing")


def test_flow_never_raises_on_runner_exception():
    def exploding_git(args):
        raise RuntimeError("boom")

    res = maybe_auto_push(settings=_enabled(), work_dir="/x", git=exploding_git)
    assert res.outcome == "disabled"
    assert res.detail == "unexpected error"


# --------------------------------------------------------------------------
# Deterministic message + helpers
# --------------------------------------------------------------------------


def test_infer_commit_type_precedence():
    assert infer_commit_type([]) == "feat"
    assert infer_commit_type(["docs/a.md", "README.md"]) == "docs"
    assert infer_commit_type(["tests/test_a.py", "src/b.test.ts"]) == "test"
    assert infer_commit_type(["package-lock.json", ".gitignore"]) == "chore"
    assert infer_commit_type(["src/a.py", "tests/test_a.py"]) == "feat"  # mixed → feat


def test_parse_numstat_handles_binary_and_blank_lines():
    files = parse_numstat("10\t2\tlib/a.py\n\n-\t-\timg.png\n")
    assert [f.path for f in files] == ["lib/a.py", "img.png"]
    assert files[0].added == 10 and files[0].deleted == 2
    assert files[1].binary and files[1].added == 0


def test_build_deterministic_message_template():
    files = [FileStat("lib/a.py", 10, 2), FileStat("lib/b.py", 0, 5)]
    msg = build_deterministic_message(files, "feature-x", "sandbox")
    assert msg.startswith("feat: 2 files changed on feature-x")
    assert "lib/a.py | +10 -2" in msg
    assert "lib/b.py | +0 -5" in msg
    assert msg.rstrip().endswith("Auto-committed by GoCode Notify (source: sandbox).")


def test_build_deterministic_message_truncates_long_changeset():
    files = [FileStat(f"f{i}.py", 1, 0) for i in range(15)]
    msg = build_deterministic_message(files, "dev", "sandbox")
    assert "...and 5 more" in msg
    assert "f0.py | +1 -0" in msg
    assert "f14.py" not in msg  # beyond the 10-line cap


def test_single_file_message_uses_singular_noun():
    msg = build_deterministic_message([FileStat("a.py", 1, 0)], "dev", "sandbox")
    assert msg.startswith("feat: 1 file changed on dev")


# --------------------------------------------------------------------------
# Integration — real subprocess runner against a throwaway temp git repo
# --------------------------------------------------------------------------


def _git(cwd: Path, *args: str) -> None:
    subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True, text=True)


def _has_git() -> bool:
    try:
        subprocess.run(["git", "--version"], check=True, capture_output=True)
        return True
    except (OSError, subprocess.CalledProcessError):  # pragma: no cover
        return False


@pytest.mark.skipif(not _has_git(), reason="git not available")
def test_integration_real_repo_commit_and_ff_push(tmp_path):
    # A bare "remote" + a working clone, so a real fast-forward push succeeds
    # without any network.
    remote = tmp_path / "remote.git"
    subprocess.run(["git", "init", "--bare", str(remote)], check=True, capture_output=True)

    work = tmp_path / "work"
    work.mkdir()
    _git(work, "init")
    _git(work, "config", "user.email", "ralph@example.com")
    _git(work, "config", "user.name", "Ralph")
    _git(work, "checkout", "-b", "feature-x")
    (work / "seed.txt").write_text("seed\n")
    _git(work, "add", "-A")
    _git(work, "commit", "-m", "seed")
    _git(work, "remote", "add", "origin", str(remote))
    _git(work, "push", "-u", "origin", "feature-x")

    # Make an uncommitted change, then let the real flow stage/commit/push it.
    (work / "new.py").write_text("print('hi')\n")

    res = maybe_auto_push(
        settings=_enabled(), work_dir=str(work), git=make_git_runner(str(work))
    )
    assert res.outcome == "pushed"
    assert res.branch == "feature-x"
    assert res.sha  # a real short SHA

    # The commit actually landed locally and on the bare remote.
    log = subprocess.run(
        ["git", "log", "--oneline", "-1"], cwd=work, capture_output=True, text=True
    ).stdout
    assert "file" in log or "changed on feature-x" in log
    remote_log = subprocess.run(
        ["git", "log", "--oneline", "-1", "feature-x"],
        cwd=remote,
        capture_output=True,
        text=True,
    ).stdout
    assert remote_log.strip() != ""


@pytest.mark.skipif(not _has_git(), reason="git not available")
def test_integration_clean_tree_no_op(tmp_path):
    work = tmp_path / "work"
    work.mkdir()
    _git(work, "init")
    _git(work, "config", "user.email", "ralph@example.com")
    _git(work, "config", "user.name", "Ralph")
    _git(work, "checkout", "-b", "dev")
    (work / "seed.txt").write_text("seed\n")
    _git(work, "add", "-A")
    _git(work, "commit", "-m", "seed")

    res = maybe_auto_push(
        settings=_enabled(), work_dir=str(work), git=make_git_runner(str(work))
    )
    assert res.outcome == "clean-tree"


# --------------------------------------------------------------------------
# Settings loader + per-user isolation (PRD §0.4 / AC-6)
# --------------------------------------------------------------------------

pytest.importorskip("sqlalchemy")

from openhands.server.push.models import (  # noqa: E402
    NotifyProjectSettings,
    NotifySettings,
    init_db,
    make_engine,
    make_session_factory,
)


def _factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / "sandbox-push.db"))
    init_db(engine)
    return make_session_factory(engine)


def _set_global(factory, user_id: str, blob_json: str) -> None:
    with factory() as s:
        with s.begin():
            s.add(NotifySettings(user_id=user_id, settings_json=blob_json, updated_by="test"))


def test_load_merged_settings_fills_defaults(tmp_path):
    factory = _factory(tmp_path)
    merged = load_merged_settings(factory, "github:1")
    # An untouched user gets the canonical defaults (auto_push OFF).
    assert merged["auto_push"]["enabled"] is False
    assert merged["version"] == 1


def test_load_merged_settings_applies_repo_override(tmp_path):
    factory = _factory(tmp_path)
    _set_global(factory, "github:1", '{"auto_push": {"enabled": false}}')
    with factory() as s:
        with s.begin():
            s.add(
                NotifyProjectSettings(
                    user_id="github:1",
                    repo_key="repo-abc",
                    repo_label="owner/repo",
                    overrides_json='{"auto_push": {"enabled": true, "branch": "dev"}}',
                    updated_by="test",
                )
            )
    merged = load_merged_settings(factory, "github:1", "repo-abc")
    assert merged["auto_push"]["enabled"] is True
    assert merged["auto_push"]["branch"] == "dev"


def test_load_merged_settings_is_per_user_isolated(tmp_path):
    factory = _factory(tmp_path)
    # User A turns auto-push ON; user B never touches settings.
    _set_global(factory, "github:A", '{"auto_push": {"enabled": true}}')
    a = load_merged_settings(factory, "github:A")
    b = load_merged_settings(factory, "github:B")
    assert a["auto_push"]["enabled"] is True
    assert b["auto_push"]["enabled"] is False  # B sees only defaults, never A's row


def test_load_merged_settings_does_not_leak_repo_override_across_users(tmp_path):
    factory = _factory(tmp_path)
    with factory() as s:
        with s.begin():
            s.add(
                NotifyProjectSettings(
                    user_id="github:A",
                    repo_key="shared-key",
                    repo_label="a/repo",
                    overrides_json='{"auto_push": {"enabled": true}}',
                    updated_by="test",
                )
            )
    # Same repo_key, different user → B must NOT inherit A's override.
    b = load_merged_settings(factory, "github:B", "shared-key")
    assert b["auto_push"]["enabled"] is False


def test_load_merged_settings_does_not_upsert_unknown_repo(tmp_path):
    # A turn-completion hook must never WRITE a settings row as a side effect.
    factory = _factory(tmp_path)
    load_merged_settings(factory, "github:1", "never-seen")
    with factory() as s:
        assert s.get(NotifyProjectSettings, ("github:1", "never-seen")) is None


# --------------------------------------------------------------------------
# Turn-completion hook
# --------------------------------------------------------------------------


class FakeSession:
    def __init__(self, **attrs):
        for k, v in attrs.items():
            setattr(self, k, v)


def test_hook_skips_when_identity_missing(tmp_path):
    factory = _factory(tmp_path)
    res = on_sandbox_turn_complete(FakeSession(), factory)
    assert res.ran is False
    assert "missing identity" in (res.skipped_reason or "")


def test_hook_runs_push_when_enabled_and_stamps_session(tmp_path):
    factory = _factory(tmp_path)
    _set_global(factory, "github:1", '{"auto_push": {"enabled": true}}')
    session = FakeSession(user_id="github:1", work_dir="/sandbox/repo")
    git = FakeGit(
        abbrev_ref=GitResult(0, "feature-x\n"),
        numstat=GitResult(0, "1\t0\tfile.py\n"),
        short_sha=GitResult(0, "abc1234\n"),
        push=GitResult(0, ""),
    )
    res = on_sandbox_turn_complete(session, factory, git=git)
    assert res.ran is True
    assert res.push is not None and res.push.outcome == "pushed"
    # The commit summary is stamped onto the session for the existing push.
    assert session.push_title == "Auto-pushed to feature-x"
    assert "abc1234" in session.push_body


def test_hook_is_a_no_op_when_user_has_auto_push_off(tmp_path):
    factory = _factory(tmp_path)  # user has no settings row → defaults (OFF)
    session = FakeSession(user_id="github:2", work_dir="/sandbox/repo")
    git = FakeGit()
    res = on_sandbox_turn_complete(session, factory, git=git)
    assert res.ran is True
    assert res.push.outcome == "disabled"
    assert git.calls == []  # never touched git
    assert not hasattr(session, "push_body")


def test_hook_isolation_user_b_off_even_when_a_on(tmp_path):
    factory = _factory(tmp_path)
    _set_global(factory, "github:A", '{"auto_push": {"enabled": true}}')
    # The turn that completes belongs to user B — B's settings gate the push,
    # never A's, even though A enabled auto-push.
    session_b = FakeSession(user_id="github:B", work_dir="/sandbox/b-repo")
    git = FakeGit()
    res = on_sandbox_turn_complete(session_b, factory, git=git)
    assert res.push.outcome == "disabled"
    assert git.calls == []


def test_hook_accepts_injected_settings_bypassing_store(tmp_path):
    factory = _factory(tmp_path)
    session = FakeSession(user_id="github:1", work_dir="/sandbox/repo")
    git = FakeGit(
        numstat=GitResult(0, "1\t0\tfile.py\n"),
        push=GitResult(0, ""),
    )
    res = on_sandbox_turn_complete(
        session, factory, git=git, settings={"auto_push": {"enabled": True}}
    )
    assert res.push.outcome == "pushed"


def test_hook_never_raises_on_internal_error(tmp_path):
    factory = _factory(tmp_path)

    def exploding_git(args):
        raise RuntimeError("boom")

    session = FakeSession(user_id="github:1", work_dir="/sandbox/repo")
    res = on_sandbox_turn_complete(
        session, factory, git=exploding_git, settings={"auto_push": {"enabled": True}}
    )
    # maybe_auto_push swallows the runner error internally → disabled, hook ran.
    assert res.ran is True
    assert res.push.outcome == "disabled"


def test_sandbox_push_result_is_frozen_dataclass():
    r = SandboxPushResult(outcome="pushed", branch="dev")
    with pytest.raises(Exception):
        r.outcome = "x"  # type: ignore[misc]
