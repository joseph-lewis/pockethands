"""Tests for server-side sandbox commit-message generation (PRD §4 / §2.3).
Task T-P2.

The server (P2) mirror of the CLI's ``commit_message.test.ts`` (T-C2): the
active-LLM-profile summariser is reached through a STUBBED ``LLMSummariser``
(PRD §9 "Pytest with a stubbed LLM client"), so these tests need no model
client, no network, and no SQLAlchemy.

Coverage:

* sanitiser — code fences, conversational preambles, subject clamp, garbage → "";
* diff truncation + prompt builder;
* :func:`try_ai_summary` — happy path, empty/garbage → None, LLM raises → None,
  over-budget timeout → None;
* :func:`build_llm_composer` — AI message used + ``generator == "ai"``;
  ``mode == "deterministic"`` skips the LLM; LLM failure → deterministic fallback;
  the composer reads the staged diff through the injected git runner;
* the :func:`sandbox_push.on_sandbox_turn_complete` wiring — ``llm_summarise``
  produces an AI commit message end-to-end (settings injected, fake git).
"""
from __future__ import annotations

import time

from openhands.server.push.sandbox_commit_message import (
    COMMIT_PROMPT,
    DEFAULT_MAX_DIFF_BYTES,
    SUBJECT_MAX,
    build_llm_composer,
    build_prompt,
    sanitise_ai_message,
    truncate_diff,
    try_ai_summary,
)
from openhands.server.push.sandbox_push import (
    FileStat,
    GitResult,
    on_sandbox_turn_complete,
)


# --------------------------------------------------------------------------
# A scriptable fake git runner (records argv, returns canned results)
# --------------------------------------------------------------------------


class FakeGit:
    """Maps a git subcommand to a canned :class:`GitResult`, special-casing the
    two diff shapes the composer asks for (``--staged`` vs ``--staged --stat``)
    and the rev-parse probes the flow uses."""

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
        if sub == "diff" and "--stat" in argv:
            return self.canned.get("diff_stat", GitResult(0, "", ""))
        if sub == "diff":  # `git diff --staged` (the full patch)
            return self.canned.get("diff", GitResult(0, "", ""))
        return self.canned.get(sub, GitResult(0, "", ""))

    def ran(self, *prefix) -> bool:
        return any(call[: len(prefix)] == list(prefix) for call in self.calls)


# --------------------------------------------------------------------------
# sanitiser
# --------------------------------------------------------------------------


def test_sanitise_strips_code_fences():
    raw = "```\nfeat: add thing\n\nbody line\n```"
    assert sanitise_ai_message(raw) == "feat: add thing\n\nbody line"


def test_sanitise_strips_language_tagged_fences():
    raw = "```text\nfix: correct the bug\n```"
    assert sanitise_ai_message(raw) == "fix: correct the bug"


def test_sanitise_drops_standalone_preamble_line():
    raw = "Here is the commit message:\nfeat: tidy up\n\nmore detail"
    assert sanitise_ai_message(raw) == "feat: tidy up\n\nmore detail"


def test_sanitise_drops_inline_preamble_prefix():
    assert sanitise_ai_message("Sure! feat: do the thing") == "feat: do the thing"
    assert sanitise_ai_message("Commit message: chore: bump dep") == "chore: bump dep"


def test_sanitise_clamps_long_subject():
    subject = "feat: " + "x" * 200
    out = sanitise_ai_message(subject)
    assert len(out) == SUBJECT_MAX
    assert out.startswith("feat: x")


def test_sanitise_empty_and_garbage_return_empty():
    assert sanitise_ai_message("") == ""
    assert sanitise_ai_message("   \n\n  ") == ""
    assert sanitise_ai_message("```\n```") == ""


def test_sanitise_normalises_crlf():
    assert sanitise_ai_message("feat: a\r\n\r\nbody") == "feat: a\n\nbody"


# --------------------------------------------------------------------------
# truncation + prompt builder
# --------------------------------------------------------------------------


def test_truncate_diff_passes_through_when_under_cap():
    diff = "diff --git a b\n+line\n"
    assert truncate_diff(diff, 1000) == diff


def test_truncate_diff_cuts_and_marks_when_over_cap():
    diff = "x" * 100
    out = truncate_diff(diff, 10)
    assert out.startswith("x" * 10)
    assert "diff truncated at 10 bytes" in out
    assert len(out) < len(diff) + 60


def test_build_prompt_includes_prefix_stat_and_diff():
    p = build_prompt("THE DIFF", "1 file changed")
    assert p.startswith(COMMIT_PROMPT)
    assert "1 file changed" in p
    assert p.rstrip().endswith("THE DIFF")


def test_build_prompt_omits_empty_stat_block():
    p = build_prompt("THE DIFF", "   ")
    assert p == f"{COMMIT_PROMPT}\n\nTHE DIFF"


# --------------------------------------------------------------------------
# try_ai_summary
# --------------------------------------------------------------------------


def test_try_ai_summary_happy_path_sanitises():
    captured = {}

    def stub_llm(prompt: str) -> str:
        captured["prompt"] = prompt
        return "```\nfeat: summarise the change\n```"

    out = try_ai_summary(summarise=stub_llm, diff="some diff", timeout_s=None)
    assert out == "feat: summarise the change"
    # The LLM saw the fixed prompt + the diff.
    assert COMMIT_PROMPT in captured["prompt"]
    assert "some diff" in captured["prompt"]


def test_try_ai_summary_empty_output_returns_none():
    assert try_ai_summary(summarise=lambda p: "  ", diff="d", timeout_s=None) is None


def test_try_ai_summary_exception_returns_none():
    def boom(prompt: str) -> str:
        raise RuntimeError("model unavailable")

    assert try_ai_summary(summarise=boom, diff="d", timeout_s=None) is None


def test_try_ai_summary_respects_max_diff_bytes():
    captured = {}

    def stub_llm(prompt: str) -> str:
        captured["prompt"] = prompt
        return "feat: ok"

    try_ai_summary(summarise=stub_llm, diff="y" * 5000, max_diff_bytes=20, timeout_s=None)
    assert "diff truncated at 20 bytes" in captured["prompt"]


def test_try_ai_summary_times_out_to_none():
    def slow_llm(prompt: str) -> str:
        time.sleep(1.0)
        return "feat: too slow"

    # A 50ms cap fires well before the 1s LLM call returns → fallback (None).
    assert try_ai_summary(summarise=slow_llm, diff="d", timeout_s=0.05) is None


def test_try_ai_summary_default_timeout_is_eight_seconds():
    from openhands.server.push.sandbox_commit_message import AI_TIMEOUT_SECONDS

    assert AI_TIMEOUT_SECONDS == 8.0
    assert DEFAULT_MAX_DIFF_BYTES == 61440


# --------------------------------------------------------------------------
# build_llm_composer — the CommitComposer the git flow consumes
# --------------------------------------------------------------------------


def _files():
    return [FileStat("lib/a.py", 10, 2), FileStat("lib/b.py", 0, 5)]


def test_composer_uses_ai_message_and_marks_generator():
    git = FakeGit(diff=GitResult(0, "patch text"), diff_stat=GitResult(0, "2 files"))
    composer = build_llm_composer(
        lambda p: "feat: refactor the widget", git, timeout_s=None
    )
    msg, generator = composer(_files(), "feature-x", "sandbox")
    assert generator == "ai"
    assert msg == "feat: refactor the widget"
    # It read the staged diff through the injected runner.
    assert git.ran("diff", "--staged")


def test_composer_deterministic_mode_skips_llm_entirely():
    calls = {"n": 0}

    def stub_llm(prompt: str) -> str:
        calls["n"] += 1
        return "feat: should never run"

    git = FakeGit(diff=GitResult(0, "patch text"))
    composer = build_llm_composer(
        stub_llm,
        git,
        settings={"commit_message": {"mode": "deterministic"}},
        timeout_s=None,
    )
    msg, generator = composer(_files(), "feature-x", "sandbox")
    assert generator == "deterministic"
    assert calls["n"] == 0  # LLM never invoked
    assert not git.ran("diff", "--staged")  # not even the diff was fetched
    assert msg.startswith("feat: 2 files changed on feature-x")


def test_composer_falls_back_to_deterministic_on_llm_failure():
    def boom(prompt: str) -> str:
        raise RuntimeError("LLM down")

    git = FakeGit(diff=GitResult(0, "patch text"), diff_stat=GitResult(0, "2 files"))
    composer = build_llm_composer(boom, git, timeout_s=None)
    msg, generator = composer(_files(), "dev", "sandbox")
    assert generator == "deterministic"
    assert msg.startswith("feat: 2 files changed on dev")
    assert msg.rstrip().endswith("Auto-committed by GoCode Notify (source: sandbox).")


def test_composer_falls_back_on_empty_ai_output():
    git = FakeGit(diff=GitResult(0, "patch"), diff_stat=GitResult(0, "stat"))
    composer = build_llm_composer(lambda p: "```\n```", git, timeout_s=None)
    msg, generator = composer(_files(), "dev", "sandbox")
    assert generator == "deterministic"
    assert msg.startswith("feat: 2 files changed on dev")


def test_composer_honours_max_diff_bytes_setting():
    captured = {}

    def stub_llm(prompt: str) -> str:
        captured["prompt"] = prompt
        return "feat: ok"

    git = FakeGit(diff=GitResult(0, "z" * 4000), diff_stat=GitResult(0, "stat"))
    composer = build_llm_composer(
        stub_llm,
        git,
        settings={"commit_message": {"max_diff_bytes": 32}},
        timeout_s=None,
    )
    composer(_files(), "dev", "sandbox")
    assert "diff truncated at 32 bytes" in captured["prompt"]


# --------------------------------------------------------------------------
# Hook wiring — on_sandbox_turn_complete + llm_summarise (settings injected,
# so no SQLAlchemy / store needed)
# --------------------------------------------------------------------------


class FakeSession:
    def __init__(self, **attrs):
        for k, v in attrs.items():
            setattr(self, k, v)


def test_hook_uses_llm_summary_end_to_end():
    session = FakeSession(user_id="github:1", work_dir="/sandbox/repo")
    git = FakeGit(
        abbrev_ref=GitResult(0, "feature-x\n"),
        numstat=GitResult(0, "10\t2\tlib/a.py\n"),
        diff=GitResult(0, "the staged patch"),
        diff_stat=GitResult(0, "1 file changed"),
        short_sha=GitResult(0, "abc1234\n"),
        push=GitResult(0, ""),
    )
    res = on_sandbox_turn_complete(
        session,
        session_factory=None,
        git=git,
        settings={"auto_push": {"enabled": True, "remote": "origin"}},
        llm_summarise=lambda p: "feat: ship the new flow",
    )
    assert res.ran is True
    assert res.push is not None
    assert res.push.outcome == "pushed"
    assert res.push.generator == "ai"
    assert res.push.message == "feat: ship the new flow"
    # The AI subject flows into the notification body for the existing push.
    assert "feat: ship the new flow" in (res.push.notification_body or "")


def test_hook_explicit_compose_overrides_llm_summarise():
    session = FakeSession(user_id="github:1", work_dir="/sandbox/repo")
    git = FakeGit(
        numstat=GitResult(0, "1\t0\tfile.py\n"),
        diff=GitResult(0, "patch"),
        diff_stat=GitResult(0, "stat"),
        push=GitResult(0, ""),
    )

    def explicit_compose(files, branch, source):
        return "chore: explicit wins", "ai"

    res = on_sandbox_turn_complete(
        session,
        session_factory=None,
        git=git,
        compose=explicit_compose,
        settings={"auto_push": {"enabled": True}},
        llm_summarise=lambda p: "feat: should be ignored",
    )
    assert res.push.outcome == "pushed"
    assert res.push.message == "chore: explicit wins"


def test_hook_llm_failure_still_pushes_with_deterministic_message():
    session = FakeSession(user_id="github:1", work_dir="/sandbox/repo")
    git = FakeGit(
        abbrev_ref=GitResult(0, "dev\n"),
        numstat=GitResult(0, "1\t0\tfile.py\n"),
        diff=GitResult(0, "patch"),
        diff_stat=GitResult(0, "stat"),
        short_sha=GitResult(0, "beef123\n"),
        push=GitResult(0, ""),
    )

    def boom(prompt: str) -> str:
        raise RuntimeError("model down")

    res = on_sandbox_turn_complete(
        session,
        session_factory=None,
        git=git,
        settings={"auto_push": {"enabled": True}},
        llm_summarise=boom,
    )
    # The push still succeeds — the deterministic fallback guarantees a message.
    assert res.push.outcome == "pushed"
    assert res.push.generator == "deterministic"
    assert res.push.message.startswith("feat: 1 file changed on dev")
