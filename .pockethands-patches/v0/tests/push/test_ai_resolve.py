"""AI-Solve flow + endpoint tests (PRD §5 / §7).

PRD: ``.ralph/prd.md`` (GoCode Notify Pull-Before-Push + AI-Solve) §5.2 (the
server flow), §5.3 (the safety analysis), §7 (``POST /api/v1/git/ai-resolve-conflict``).

The §5.2 matrix the tracker calls for, driven against the core
:func:`ai_resolve.ai_resolve_conflict` with a FAKE git runner (records every
invocation, programmable per-subcommand) + a STUBBED conversation runner:

* **clean-merge-race → resolved** — the merge is clean (remote settled); push +
  status ``resolved``; the AI turn is never run.
* **OK-marker → push** — conflicts; the AI ends ``GIT_AI_RESOLVE_OK`` → FF push +
  status ``resolved``.
* **QUESTION-marker → stays resolving** — the AI ends ``GIT_AI_RESOLVE_QUESTION``
  → no push, no abort, status stays ``resolving`` (merge left in progress).
* **timeout → abort + open + no-push** — no terminal marker → ``git merge
  --abort`` (tree restored), status ``open``, NOTHING pushed.

Plus the §5.3 / AC-6 invariants asserted across the matrix: **NO force-push**
(every push is exactly ``git push <remote> <branch>``; no ``--force`` /
``-X theirs|ours`` anywhere) and **tree restored on abort** (``merge --abort``).

The HTTP tests cover the §7 endpoint wiring: per-user isolation (404 / 422 /
401), the 503 when the sandbox runtime is unwired, and the happy path via a
``dependency_overrides`` runtime that injects the fake git + stub runner.
"""
from __future__ import annotations

from datetime import datetime, timezone
from pathlib import Path
from typing import Optional, Sequence

import pytest

from openhands.server.push.ai_resolve import (
    GIT_AI_RESOLVE_OK,
    GIT_AI_RESOLVE_QUESTION,
    RESOLVE_STATUS_OPEN,
    RESOLVE_STATUS_RESOLVED,
    RESOLVE_STATUS_RESOLVING,
    ResolveNotice,
    ResolveTurnRequest,
    ResolveTurnResult,
    ai_resolve_conflict,
    build_resolution_instruction,
)
from openhands.server.push.sandbox_push import GitResult


# --------------------------------------------------------------------------
# Test doubles
# --------------------------------------------------------------------------


class FakeGit:
    """A recording, programmable git runner.

    ``responses`` maps a subcommand-arg PREFIX (tuple) to the :class:`GitResult`
    that invocation should return; anything unmatched returns a clean
    ``GitResult(code=0)``. Every call's full arg list is recorded on
    :attr:`calls` so the tests can assert exact push args + that ``merge
    --abort`` ran (or didn't) and that ``--force`` never appears.
    """

    def __init__(self, responses: Optional[dict[tuple[str, ...], GitResult]] = None) -> None:
        self.calls: list[list[str]] = []
        self._responses = responses or {}

    def __call__(self, args: Sequence[str]) -> GitResult:
        args = list(args)
        self.calls.append(args)
        for key, res in self._responses.items():
            if args[: len(key)] == list(key):
                return res
        return GitResult(code=0)

    def ran(self, *prefix: str) -> bool:
        return any(c[: len(prefix)] == list(prefix) for c in self.calls)

    def count(self, *prefix: str) -> int:
        return sum(1 for c in self.calls if c[: len(prefix)] == list(prefix))


class StubRunner:
    """A stubbed conversation runner: returns a fixed marker, records the turn."""

    def __init__(self, marker: Optional[str], detail: str = "") -> None:
        self._marker = marker
        self._detail = detail
        self.requests: list[ResolveTurnRequest] = []

    def __call__(self, req: ResolveTurnRequest) -> ResolveTurnResult:
        self.requests.append(req)
        return ResolveTurnResult(marker=self._marker, detail=self._detail)


def _recording_seams():
    statuses: list[str] = []
    notices: list[ResolveNotice] = []
    return statuses, notices, statuses.append, notices.append


def _assert_no_force_push(git: FakeGit) -> None:
    """Every push is a plain FF push; no force / no strategy resolution (§5.3)."""
    for call in git.calls:
        joined = " ".join(call)
        assert "--force" not in joined, f"force-push detected: {call}"
        assert "--force-with-lease" not in joined, f"force-with-lease: {call}"
        if call and call[0] == "push":
            assert call == ["push", "origin", "feature"], f"non-plain push: {call}"
    # No silent strategy resolution anywhere.
    for call in git.calls:
        assert "-X" not in call, f"strategy flag used: {call}"


# --------------------------------------------------------------------------
# Core flow — the §5.2 matrix
# --------------------------------------------------------------------------


def test_clean_merge_race_resolves_and_pushes_without_ai():
    """A clean merge (remote settled) → push + ``resolved``; AI never runs."""
    git = FakeGit()  # fetch=0, merge=0, push=0 (defaults)
    runner = StubRunner(marker=None)  # must NOT be called
    statuses, notices, set_status, notify = _recording_seams()

    result = ai_resolve_conflict(
        conversation_id="conv-1",
        user_id="user-a",
        branch="feature",
        remote="origin",
        work_dir="/sandbox",
        run_turn=runner,
        git=git,
        set_status=set_status,
        notify=notify,
    )

    assert result.outcome == "resolved"
    assert result.pushed is True
    assert result.aborted is False
    assert runner.requests == []  # the AI turn was not run
    assert git.ran("merge", "origin/feature")
    assert git.ran("push", "origin", "feature")
    assert not git.ran("merge", "--abort")
    assert statuses == [RESOLVE_STATUS_RESOLVING, RESOLVE_STATUS_RESOLVED]
    _assert_no_force_push(git)


def test_ok_marker_pushes_and_resolves():
    """Conflicts → AI ends OK → FF push + ``resolved``. No abort, no force."""
    git = FakeGit(
        {
            ("merge", "origin/feature"): GitResult(code=1, stderr="CONFLICT"),
            ("diff", "--name-only", "--diff-filter=U"): GitResult(
                code=0, stdout="a.py\nb.py\n"
            ),
        }
    )
    runner = StubRunner(marker=GIT_AI_RESOLVE_OK)
    statuses, notices, set_status, notify = _recording_seams()

    result = ai_resolve_conflict(
        conversation_id="conv-1",
        user_id="user-a",
        branch="feature",
        remote="origin",
        work_dir="/sandbox",
        run_turn=runner,
        git=git,
        set_status=set_status,
        notify=notify,
    )

    assert result.outcome == "resolved"
    assert result.pushed is True
    assert result.aborted is False
    assert result.marker == GIT_AI_RESOLVE_OK
    # The AI turn was driven with the conflicting files + the §5.2 instruction.
    assert len(runner.requests) == 1
    assert runner.requests[0].conflicting_files == ("a.py", "b.py")
    assert "NO CODE LOSS" in runner.requests[0].instruction
    assert git.ran("push", "origin", "feature")
    assert not git.ran("merge", "--abort")
    assert statuses == [RESOLVE_STATUS_RESOLVING, RESOLVE_STATUS_RESOLVED]
    _assert_no_force_push(git)


def test_question_marker_stays_resolving_no_push_no_abort():
    """AI ends QUESTION → stays ``resolving``; nothing pushed, merge kept."""
    git = FakeGit(
        {
            ("merge", "origin/feature"): GitResult(code=1, stderr="CONFLICT"),
            ("diff", "--name-only", "--diff-filter=U"): GitResult(
                code=0, stdout="a.py\n"
            ),
        }
    )
    runner = StubRunner(marker=GIT_AI_RESOLVE_QUESTION)
    statuses, notices, set_status, notify = _recording_seams()

    result = ai_resolve_conflict(
        conversation_id="conv-1",
        user_id="user-a",
        branch="feature",
        remote="origin",
        work_dir="/sandbox",
        run_turn=runner,
        git=git,
        set_status=set_status,
        notify=notify,
    )

    assert result.outcome == "resolving"
    assert result.pushed is False
    assert result.aborted is False
    assert result.marker == GIT_AI_RESOLVE_QUESTION
    assert not git.ran("push", "origin", "feature")  # NOTHING pushed
    assert not git.ran("merge", "--abort")  # merge left in progress for the user
    # Status set to resolving once (step 1); never flipped to resolved/open.
    assert statuses == [RESOLVE_STATUS_RESOLVING]
    _assert_no_force_push(git)


def test_timeout_aborts_restores_tree_and_reopens_no_push():
    """No terminal marker (timeout/give-up) → abort + ``open`` + no push."""
    git = FakeGit(
        {
            ("merge", "origin/feature"): GitResult(code=1, stderr="CONFLICT"),
            ("diff", "--name-only", "--diff-filter=U"): GitResult(
                code=0, stdout="a.py\nb.py\n"
            ),
        }
    )
    runner = StubRunner(marker=None, detail="idle timeout")
    statuses, notices, set_status, notify = _recording_seams()

    result = ai_resolve_conflict(
        conversation_id="conv-1",
        user_id="user-a",
        branch="feature",
        remote="origin",
        work_dir="/sandbox",
        run_turn=runner,
        git=git,
        set_status=set_status,
        notify=notify,
    )

    assert result.outcome == "open"
    assert result.pushed is False
    assert result.aborted is True
    assert git.ran("merge", "--abort")  # tree restored byte-for-byte
    assert not git.ran("push", "origin", "feature")  # NOTHING pushed
    assert statuses == [RESOLVE_STATUS_RESOLVING, RESOLVE_STATUS_OPEN]
    # An error notice was emitted on the open transition.
    assert any(n.kind == "error" and n.status == RESOLVE_STATUS_OPEN for n in notices)
    _assert_no_force_push(git)


# --------------------------------------------------------------------------
# Core flow — edge paths
# --------------------------------------------------------------------------


def test_fetch_failure_opens_without_merge_or_abort():
    """A fetch failure → ``open`` with nothing merged (so nothing to abort)."""
    git = FakeGit({("fetch", "origin", "feature"): GitResult(code=128, stderr="boom")})
    runner = StubRunner(marker=None)
    statuses, notices, set_status, notify = _recording_seams()

    result = ai_resolve_conflict(
        conversation_id="conv-1",
        user_id="user-a",
        branch="feature",
        remote="origin",
        work_dir="/sandbox",
        run_turn=runner,
        git=git,
        set_status=set_status,
        notify=notify,
    )

    assert result.outcome == "open"
    assert result.pushed is False
    assert result.aborted is False
    assert not git.ran("merge", "origin/feature")
    assert not git.ran("merge", "--abort")
    assert runner.requests == []
    assert statuses == [RESOLVE_STATUS_RESOLVING, RESOLVE_STATUS_OPEN]


def test_push_failure_after_ok_reopens_without_force_or_abort():
    """OK but push rejected → ``open``; never force, never abort (keep the commit)."""
    git = FakeGit(
        {
            ("merge", "origin/feature"): GitResult(code=1, stderr="CONFLICT"),
            ("diff", "--name-only", "--diff-filter=U"): GitResult(
                code=0, stdout="a.py\n"
            ),
            ("push", "origin", "feature"): GitResult(code=1, stderr="rejected"),
        }
    )
    runner = StubRunner(marker=GIT_AI_RESOLVE_OK)
    statuses, notices, set_status, notify = _recording_seams()

    result = ai_resolve_conflict(
        conversation_id="conv-1",
        user_id="user-a",
        branch="feature",
        remote="origin",
        work_dir="/sandbox",
        run_turn=runner,
        git=git,
        set_status=set_status,
        notify=notify,
    )

    assert result.outcome == "open"
    assert result.pushed is False
    assert result.aborted is False  # committed resolution kept, NOT discarded
    assert result.marker == GIT_AI_RESOLVE_OK
    assert git.count("push", "origin", "feature") == 1  # tried once, no force retry
    assert not git.ran("merge", "--abort")
    assert statuses == [RESOLVE_STATUS_RESOLVING, RESOLVE_STATUS_OPEN]
    _assert_no_force_push(git)


def test_seam_faults_never_block_resolution():
    """A raising status/notify seam is swallowed — resolution still completes."""
    git = FakeGit()  # clean merge → resolved

    def boom_status(_status):
        raise RuntimeError("db down")

    def boom_notify(_notice):
        raise RuntimeError("fcm down")

    result = ai_resolve_conflict(
        conversation_id="conv-1",
        user_id="user-a",
        branch="feature",
        remote="origin",
        work_dir="/sandbox",
        run_turn=StubRunner(marker=None),
        git=git,
        set_status=boom_status,
        notify=boom_notify,
    )

    assert result.outcome == "resolved"
    assert result.pushed is True


def test_resolution_instruction_has_markers_and_escape_hatch():
    text = build_resolution_instruction(["x.py", "y.py"])
    assert "x.py, y.py" in text
    assert "NO CODE LOSS" in text
    assert "ask_user_question" in text
    assert GIT_AI_RESOLVE_OK in text
    assert GIT_AI_RESOLVE_QUESTION in text


# --------------------------------------------------------------------------
# HTTP endpoint (§7) — isolation + 503 + happy path
# --------------------------------------------------------------------------

fastapi = pytest.importorskip("fastapi")
pytest.importorskip("sqlalchemy")

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.push import conflict_routes  # noqa: E402
from openhands.server.push import notify_routes  # noqa: E402
from openhands.server.push import routes as push_routes  # noqa: E402
from openhands.server.push.conflict_routes import (  # noqa: E402
    AiResolveRuntime,
    get_ai_resolve_runtime,
    record_conflict,
)
from openhands.server.push.models import (  # noqa: E402
    CONFLICT_STATUS_RESOLVED,
    AgentApiKey,
    hash_api_key,
    init_db,
    make_engine,
    make_session_factory,
)


class _FakeUserAuth:
    def __init__(self, user_id: Optional[str]) -> None:
        self._uid = user_id

    async def get_user_id(self) -> Optional[str]:
        return self._uid


_GCK_A = "Bearer gck_useraaaaaa"
_GCK_B = "Bearer gck_userbbbbbb"


def _make_session_factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / "ai-resolve.db"))
    init_db(engine)
    return make_session_factory(engine)


def _seed_two_user_keys(session_factory) -> None:
    now = datetime.now(timezone.utc)
    with session_factory() as session, session.begin():
        session.add(
            AgentApiKey(
                id="key-a", key_hash=hash_api_key("gck_useraaaaaa"),
                user_id="user-a", label="laptop", created_at=now,
            )
        )
        session.add(
            AgentApiKey(
                id="key-b", key_hash=hash_api_key("gck_userbbbbbb"),
                user_id="user-b", label="laptop", created_at=now,
            )
        )


def _make_client(monkeypatch, session_factory, runtime_resolver=None) -> TestClient:
    async def _fake_get_user_auth(request):  # noqa: ARG001
        return _FakeUserAuth(None)

    monkeypatch.setattr(notify_routes, "get_user_auth", _fake_get_user_auth)

    app = FastAPI()
    app.include_router(conflict_routes.conflict_router)
    app.dependency_overrides[push_routes.get_session_factory] = lambda: session_factory
    if runtime_resolver is not None:
        app.dependency_overrides[get_ai_resolve_runtime] = lambda: runtime_resolver
    return TestClient(app)


def test_ai_resolve_503_when_runtime_unwired(tmp_path, monkeypatch):
    """A live conflict but no sandbox runtime → 503 (default get_ai_resolve_runtime)."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    record_conflict(
        session_factory, user_id="user-a", conversation_id="conv-1",
        branch="feature", remote="origin", conflicting_files=["a.py"],
    )
    client = _make_client(monkeypatch, session_factory)  # no runtime override

    resp = client.post(
        "/api/v1/git/ai-resolve-conflict",
        json={"conversation_id": "conv-1", "branch": "feature", "remote": "origin"},
        headers={"Authorization": _GCK_A},
    )
    assert resp.status_code == 503, resp.text


def test_ai_resolve_404_when_no_conflict(tmp_path, monkeypatch):
    """No conflict record for the caller → 404 even with a wired runtime."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    runtime = AiResolveRuntime(work_dir="/sandbox", run_turn=StubRunner(None), git=FakeGit())
    client = _make_client(monkeypatch, session_factory, lambda uid, cid: runtime)

    resp = client.post(
        "/api/v1/git/ai-resolve-conflict",
        json={"conversation_id": "nope", "branch": "feature"},
        headers={"Authorization": _GCK_A},
    )
    assert resp.status_code == 404, resp.text


def test_ai_resolve_isolation_user_b_cannot_resolve_user_a(tmp_path, monkeypatch):
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    record_conflict(
        session_factory, user_id="user-a", conversation_id="conv-1",
        branch="feature", remote="origin", conflicting_files=["a.py"],
    )
    runtime = AiResolveRuntime(work_dir="/sandbox", run_turn=StubRunner(None), git=FakeGit())
    client = _make_client(monkeypatch, session_factory, lambda uid, cid: runtime)

    resp = client.post(
        "/api/v1/git/ai-resolve-conflict",
        json={"conversation_id": "conv-1", "branch": "feature"},
        headers={"Authorization": _GCK_B},
    )
    assert resp.status_code == 404, resp.text


def test_ai_resolve_extra_field_rejected_422(tmp_path, monkeypatch):
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory)

    resp = client.post(
        "/api/v1/git/ai-resolve-conflict",
        json={"conversation_id": "conv-1", "branch": "feature", "user_id": "forged"},
        headers={"Authorization": _GCK_A},
    )
    assert resp.status_code == 422, resp.text


def test_ai_resolve_unauthenticated_401(tmp_path, monkeypatch):
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    client = _make_client(monkeypatch, session_factory)

    resp = client.post(
        "/api/v1/git/ai-resolve-conflict",
        json={"conversation_id": "conv-1", "branch": "feature"},
    )
    assert resp.status_code == 401, resp.text


def test_ai_resolve_happy_path_clean_merge_persists_resolved(tmp_path, monkeypatch):
    """End-to-end through the route: a clean merge persists status ``resolved``."""
    session_factory = _make_session_factory(tmp_path)
    _seed_two_user_keys(session_factory)
    record_conflict(
        session_factory, user_id="user-a", conversation_id="conv-1",
        branch="feature", remote="origin", conflicting_files=["a.py"],
    )
    git = FakeGit()  # clean merge → resolved
    runtime = AiResolveRuntime(work_dir="/sandbox", run_turn=StubRunner(None), git=git)
    client = _make_client(monkeypatch, session_factory, lambda uid, cid: runtime)

    resp = client.post(
        "/api/v1/git/ai-resolve-conflict",
        json={"conversation_id": "conv-1", "branch": "feature", "remote": "origin"},
        headers={"Authorization": _GCK_A},
    )
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body["outcome"] == "resolved"
    assert body["pushed"] is True
    assert body["aborted"] is False

    # The §4 record was driven to ``resolved`` (status persisted via the seam).
    with session_factory() as session:
        from openhands.server.push.models import ConversationConflict

        row = session.get(ConversationConflict, "conv-1")
        assert row.status == CONFLICT_STATUS_RESOLVED
    _assert_no_force_push(git)
