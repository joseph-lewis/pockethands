"""(T1) The Autopilot "single spine" invariants (PRD §2, INV-1..INV-6).

This is the safety net the operator asked for: every way an Autopilot ("Ralph")
loop can begin MUST converge on ONE shared implementation, so a future change to
the loop body, the synthesis, the oracle, the notifications, or the capability
set applies to *every* entry path — no forks, no copies, no path-specific drift.
If a refactor accidentally forks a path, these tests fail (not production).

The six hard invariants (PRD §2 "Hard invariants (testable)"), and where each is
enforced:

* **INV-1 — one spawn function.** Every loop-start path calls ``_spawn_loop``
  (``routes/ralph.py``); no path re-implements the spawn/runner/JWT/owner logic.
  → ENFORCED HERE: dynamic spies on ``_spawn_loop`` for ``/start`` + ``/synthesize``
    (each reaches it), plus a static AST "fork guard" that the real spawn call
    (``supervisor.start_loop``) exists in exactly one place — inside ``_spawn_loop``.
* **INV-2 — one synthesis function.** Every message→PRD path calls
  ``synthesize_prd_markdown`` (+ shared ``build_fallback_prd``); no path embeds
  its own synthesis prompt.
  → ENFORCED HERE: dynamic spy (``/synthesize`` reaches it; ``/start`` does not,
    since it carries a supplied PRD) + a single-definition static check.
* **INV-3 — one notification path.** Every loop-lifecycle push goes through
  ``send_ralph_event`` → the unified ``PushDispatcher`` carrying
  ``{source:"gocode", autopilot:"true"}``; no path emits a bespoke notification.
  → ENFORCED HERE: dynamic spy (``/notify`` reaches ``send_ralph_event``), a unit
    assertion that the tag pair rides every send, a one-title-map-per-kind check,
    and a single-definition static check.
* **INV-4 — one oracle.** Every in-loop question resolves through the same
  ``.ralph/questions/`` + oracle path, regardless of how the loop started.
  → ASSERTED by SM-5 (oracle parity) — tracker T4. Documented here.
* **INV-5 — same capability set.** A loop's per-user MCP set + microagent rules
  are resolved from the *bound user's* settings, not the entry point — so an
  IDE-launched loop and an app loop have identical capabilities by construction.
  → ASSERTED by SM-4 / SM-6 (cross-path equivalence, DW inheritance) — tracker
    T8/T9 (``skip``-with-TODO until those PRDs land). Documented here.
* **INV-6 — same guardrails.** The loop driver's gates (test→lint→Sentinel,
  NO-QUESTIONS, halt-only-on-real-blocker) live in the shared
  ``.cursor/skills/ralph/`` scripts, not duplicated per path.
  → Single shared loop driver; cross-path equivalence (T8) covers it. Documented.

Per PRD §7 ("call-graph assertions are brittle if done by grep") the INV-1..INV-3
enforcement here prefers *actual invocation* (drive the endpoint, assert the
shared function ran via a spy) over static grep, so a refactor that renames but
preserves the spine doesn't false-fail. The static AST guards are an additional,
narrowly-scoped backstop that only fires when a *new* spawn/synthesis/send site
is introduced.

If FastAPI is not installed (Mac shell during local Ralph iters) the endpoint
tests skip cleanly; the pure AST/structural/unit tests still run.
"""
from __future__ import annotations

import ast
import asyncio
import base64
from pathlib import Path

import pytest

from openhands.server.push import ralph_events


# --------------------------------------------------------------------------
# Source locations (the v0 overlay tree, made importable by conftest)
# --------------------------------------------------------------------------

#: v0 overlay root, from `<root>/.pockethands-patches/v0/tests/ralph/<this file>`.
_V0_ROOT = Path(__file__).resolve().parents[2]
_RALPH_ROUTES = _V0_ROOT / 'openhands' / 'server' / 'routes' / 'ralph.py'
_RALPH_SYNTHESIS = _V0_ROOT / 'openhands' / 'server' / 'routes' / 'ralph_synthesis.py'
_RALPH_EVENTS = _V0_ROOT / 'openhands' / 'server' / 'push' / 'ralph_events.py'

_CHECKBOX_PRD = (
    '# Synthesized task\n\n'
    '## TL;DR\n\nDo a thing.\n\n'
    '## Tasks\n\n- [ ] T1 — do the thing\n'
)


def _parse(path: Path) -> ast.Module:
    return ast.parse(path.read_text(encoding='utf-8'))


def _find_function(tree: ast.AST, name: str):
    for node in ast.walk(tree):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.name == name:
            return node
    return None


def _function_defs(tree: ast.AST, name: str) -> list:
    return [
        n
        for n in ast.walk(tree)
        if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef)) and n.name == name
    ]


# --------------------------------------------------------------------------
# INV-1 — one spawn function (static fork guard)
# --------------------------------------------------------------------------


def test_inv1_supervisor_spawn_is_called_from_exactly_one_place():
    # The ACTUAL loop spawn is `supervisor.start_loop(...)`. INV-1 says no path
    # re-implements that — so the attribute access `*.start_loop` must appear in
    # exactly ONE function, and that function must be `_spawn_loop`. A new call
    # site (a route forking its own spawn) trips this immediately.
    tree = _parse(_RALPH_ROUTES)
    start_loop_refs = [
        n for n in ast.walk(tree) if isinstance(n, ast.Attribute) and n.attr == 'start_loop'
    ]
    assert len(start_loop_refs) == 1, (
        'supervisor.start_loop must be invoked from exactly ONE place '
        '(_spawn_loop). A second reference means an entry path forked the spawn '
        '— route it through _spawn_loop instead (INV-1).'
    )

    spawn = _find_function(tree, '_spawn_loop')
    assert spawn is not None, '_spawn_loop must exist in routes/ralph.py (the spine)'
    spawn_refs = [
        n for n in ast.walk(spawn) if isinstance(n, ast.Attribute) and n.attr == 'start_loop'
    ]
    assert len(spawn_refs) == 1, 'the single supervisor.start_loop call lives inside _spawn_loop'


def test_inv1_spawn_function_has_a_single_definition():
    # One spine, literally: `_spawn_loop` is defined exactly once.
    assert len(_function_defs(_parse(_RALPH_ROUTES), '_spawn_loop')) == 1


# --------------------------------------------------------------------------
# INV-2 — one synthesis function (static single-source)
# --------------------------------------------------------------------------


def test_inv2_synthesis_has_a_single_definition():
    # `synthesize_prd_markdown` (+ `build_fallback_prd`) is the one message→PRD
    # source of truth; the route imports it rather than embedding a prompt.
    synth_tree = _parse(_RALPH_SYNTHESIS)
    assert len(_function_defs(synth_tree, 'synthesize_prd_markdown')) == 1
    assert len(_function_defs(synth_tree, 'build_fallback_prd')) == 1

    routes_src = _RALPH_ROUTES.read_text(encoding='utf-8')
    # The /synthesize route uses the shared seam by name (not a local re-impl).
    assert 'synthesize_prd_markdown' in routes_src
    assert 'build_fallback_prd' in routes_src


# --------------------------------------------------------------------------
# INV-3 — one notification path (static single-source + unit tag check)
# --------------------------------------------------------------------------


def test_inv3_send_ralph_event_is_the_single_exported_sender():
    # One sender, exported as the single source of truth; no second sender.
    assert len(_function_defs(_parse(_RALPH_EVENTS), 'send_ralph_event')) == 1
    assert 'send_ralph_event' in ralph_events.__all__


def test_inv3_every_lifecycle_kind_has_exactly_one_title_source():
    # Every canonical ralph kind renders through the ONE `_DEFAULT_TITLES` map —
    # no path carries a bespoke per-kind title. (A new kind added to the wire set
    # without a title source, or a rogue extra title, trips this.)
    from openhands.server.push.dispatcher import RALPH_KINDS

    assert set(ralph_events._DEFAULT_TITLES) == set(RALPH_KINDS)
    assert set(ralph_events._DEFAULT_BODIES) == set(RALPH_KINDS)


def test_fix_5_1_default_titles_use_autopilot_vocabulary_not_ralph():
    # PRD §5.1 copy fix: the user-facing base titles must say "Autopilot", never
    # "Ralph" (AGENTS.md: user-facing = "Autopilot", internal = "Ralph"). The
    # rendered title for EVERY canonical kind contains "Autopilot" and contains
    # no "Ralph" — checked through the real `_title_and_body` seam (what actually
    # ships to the dispatcher), not just the raw map.
    from openhands.server.push.dispatcher import RALPH_KINDS

    for kind in RALPH_KINDS:
        title, _body = ralph_events._title_and_body(kind, None)
        assert 'Autopilot' in title, f'{kind} title must say "Autopilot": {title!r}'
        assert 'Ralph' not in title, f'{kind} title must NOT say "Ralph": {title!r}'

    # The specific copy the operator asked for (§5.1 verbatim list + §5.3 table).
    assert ralph_events._DEFAULT_TITLES[ralph_events.RALPH_QUESTION] == 'Autopilot needs your input'
    assert ralph_events._DEFAULT_TITLES[ralph_events.RALPH_HALTED] == 'Autopilot paused'
    assert ralph_events._DEFAULT_TITLES[ralph_events.RALPH_COMPLETED] == 'Autopilot finished'
    assert ralph_events._DEFAULT_TITLES[ralph_events.RALPH_ADVANCED] == 'Autopilot queue advanced'


def test_fix_5_1_wire_keys_and_source_tag_unchanged():
    # The copy fix is title-ONLY: the internal `RALPH_KINDS` wire keys and the
    # `source:"gocode"` payload tag are the contract and MUST NOT move with the
    # vocabulary change. Guards against a future "rename everything" overreach.
    from openhands.server.push.dispatcher import RALPH_KINDS

    assert ralph_events.RALPH_QUESTION == 'ralph_question'
    assert ralph_events.RALPH_HALTED == 'ralph_halted'
    assert ralph_events.RALPH_COMPLETED == 'ralph_completed'
    assert ralph_events.RALPH_ADVANCED == 'ralph_advanced'
    assert {'ralph_question', 'ralph_halted', 'ralph_completed', 'ralph_advanced'} <= set(RALPH_KINDS)


def test_inv3_send_ralph_event_tags_every_push_autopilot_and_gocode():
    # The whole point of INV-3: every loop-lifecycle push rides the unified
    # dispatcher carrying {source:"gocode", autopilot:"true"} so the client can
    # always tell it's an Autopilot event. Assert the tag pair reaches the
    # dispatcher's `send_for_event` data payload for a representative kind.
    captured: dict = {}

    class _FakeDispatcher:
        fcm_enabled = True

        async def send_for_event(self, *, user_id, conversation_id, kind, title, body, data_extra):
            captured['data_extra'] = data_extra
            captured['kind'] = kind
            captured['user_id'] = user_id
            return 1

    result = asyncio.run(
        ralph_events.send_ralph_event(
            _FakeDispatcher(),
            kind=ralph_events.RALPH_COMPLETED,
            user_id='github:1',
            project_id='conv-1',
        )
    )
    assert captured['data_extra']['source'] == 'gocode'
    assert captured['data_extra']['autopilot'] == 'true'
    assert captured['kind'] == 'ralph_completed'
    assert result.successes == 1


# --------------------------------------------------------------------------
# INV-4 / INV-5 / INV-6 — documented here, asserted by sibling tasks
# --------------------------------------------------------------------------


def test_inv4_5_6_are_documented_and_delegated_to_sibling_tasks():
    # These three invariants are about behaviour proven by *driving two paths and
    # comparing* (oracle parity, capability set, guardrails) — their dedicated
    # assertions live in the SM-5 / SM-4 / SM-6 smoke tests (tracker T4/T8/T9).
    # This test documents that delegation so the module covers all six, and the
    # module docstring is the authoritative INV-1..INV-6 reference. (A pure
    # documentation anchor — it never fails, it keeps the six numbered in one
    # place for the next maintainer.)
    doc = __doc__ or ''
    for inv in ('INV-1', 'INV-2', 'INV-3', 'INV-4', 'INV-5', 'INV-6'):
        assert inv in doc, f'{inv} must be documented in this module (single-spine reference)'


# --------------------------------------------------------------------------
# Endpoint-driven call-graph assertions (the preferred, refactor-robust form)
# --------------------------------------------------------------------------

pytest.importorskip('fastapi')

from fastapi import FastAPI  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from openhands.server.routes import ralph as ralph_routes  # noqa: E402


class _FakeUserAuth:
    def __init__(self, user_id):
        self._uid = user_id

    async def get_user_id(self):
        return self._uid


class _SpawnSpy:
    """Stand-in for `_spawn_loop` that records every call so a test can assert an
    entry path reached the shared spine, without the supervisor's filesystem +
    bash plumbing."""

    def __init__(self, status=None):
        self.calls: list[dict] = []
        self.status = status or {
            'status': 'running',
            'loop_id': 'loop-spine',
            'completed_tasks': 0,
            'total_tasks': 1,
        }

    async def __call__(self, request, supervisor, user_id, *, project_id, prd, **kwargs):
        self.calls.append({'user_id': user_id, 'project_id': project_id, 'prd': prd, **kwargs})
        return self.status


class _SeamSpy:
    """Stand-in for `synthesize_prd_markdown` that records every call."""

    def __init__(self, value):
        self._value = value
        self.calls: list[dict] = []

    async def __call__(self, user_id, message, *, conversation_id=None, selected_repository=None,
                       ask_if_ambiguous=None, **kwargs):
        # ask_if_ambiguous (+ **kwargs) keep this spy in lock-step with the real
        # synthesize_prd_markdown seam after T6b threaded the ask-threshold through.
        self.calls.append(
            {
                'user_id': user_id,
                'message': message,
                'conversation_id': conversation_id,
                'selected_repository': selected_repository,
                'ask_if_ambiguous': ask_if_ambiguous,
            }
        )
        return self._value


def _make_client(monkeypatch, *, user_id='joseph-lewis', spawn=None, seam=None, with_jwt=True):
    # `joseph-lewis` is the DEFAULT_ALLOWED_LOGINS identity (permissions.py), so
    # it clears the `ralph:*` allow-list with no env override — same as the
    # existing test_ralph_synthesize harness.
    async def _fake_get_user_auth(request):
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(ralph_routes, 'get_user_auth', _fake_get_user_auth)
    monkeypatch.delenv('RALPH_ALLOWED_GITHUB_LOGINS', raising=False)
    monkeypatch.delenv('OPENHANDS_ALLOWED_GITHUB_LOGINS', raising=False)
    if spawn is not None:
        monkeypatch.setattr(ralph_routes, '_spawn_loop', spawn)
    if seam is not None:
        monkeypatch.setattr(ralph_routes, 'synthesize_prd_markdown', seam)

    app = FastAPI()
    app.include_router(ralph_routes.ralph_router)
    # The spawn spy replaces the supervisor entirely, but the dependency must
    # still resolve — a sentinel object is enough.
    app.dependency_overrides[ralph_routes.get_supervisor] = lambda: object()
    headers = {'Authorization': 'Bearer test-jwt'} if with_jwt else {}
    return TestClient(app, headers=headers)


def _b64(text: str) -> str:
    return base64.b64encode(text.encode('utf-8')).decode('ascii')


# --- INV-1: both loop-start endpoints reach the shared `_spawn_loop` ---------


def test_inv1_start_endpoint_reaches_shared_spawn(monkeypatch):
    spy = _SpawnSpy()
    client = _make_client(monkeypatch, spawn=spy)
    resp = client.post(
        '/api/v1/ralph/start',
        json={'project_id': 'conv-1', 'prd_markdown': _b64(_CHECKBOX_PRD)},
    )
    assert resp.status_code == 200, resp.text
    assert len(spy.calls) == 1, '/start must funnel through the shared _spawn_loop (INV-1)'
    assert spy.calls[0]['project_id'] == 'conv-1'
    assert spy.calls[0]['prd'] == _CHECKBOX_PRD


def test_inv1_synthesize_endpoint_reaches_shared_spawn(monkeypatch):
    spy = _SpawnSpy()
    client = _make_client(monkeypatch, spawn=spy, seam=_SeamSpy(_CHECKBOX_PRD))
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'do a thing', 'conversation_id': 'conv-1'},
    )
    assert resp.status_code == 200, resp.text
    assert len(spy.calls) == 1, '/synthesize must auto-start via the SAME _spawn_loop (INV-1)'
    assert spy.calls[0]['project_id'] == 'conv-1'


# --- INV-2: the synthesis path reaches the shared synthesis seam -------------


def test_inv2_synthesize_endpoint_reaches_shared_synthesis(monkeypatch):
    seam = _SeamSpy(_CHECKBOX_PRD)
    client = _make_client(monkeypatch, spawn=_SpawnSpy(), seam=seam)
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'do a thing', 'conversation_id': 'conv-1'},
    )
    assert resp.status_code == 200, resp.text
    assert len(seam.calls) == 1, '/synthesize must draft the PRD via synthesize_prd_markdown (INV-2)'
    assert seam.calls[0]['message'] == 'do a thing'
    assert seam.calls[0]['conversation_id'] == 'conv-1'


def test_inv2_start_does_not_re_synthesize(monkeypatch):
    # /start carries a supplied PRD — it must NOT invoke the synthesis seam. This
    # proves synthesis is centralized to the one path that needs it, not sprayed
    # across loop-start endpoints.
    seam = _SeamSpy(_CHECKBOX_PRD)
    client = _make_client(monkeypatch, spawn=_SpawnSpy(), seam=seam)
    resp = client.post(
        '/api/v1/ralph/start',
        json={'project_id': 'conv-1', 'prd_markdown': _b64(_CHECKBOX_PRD)},
    )
    assert resp.status_code == 200, resp.text
    assert seam.calls == [], '/start must not re-synthesize a supplied PRD (INV-2)'


# --- INV-3: the lifecycle push endpoint reaches the shared send_ralph_event --


def test_inv3_notify_endpoint_reaches_shared_send_ralph_event(monkeypatch):
    # `/notify` lazily imports `send_ralph_event` from the events module, so spy
    # there. Bypass the ownership/workspace gates (covered by test_ralph_notify)
    # to isolate the call-graph assertion: the push goes through the ONE sender.
    calls: list[dict] = []

    async def _spy(dispatcher, *, kind, user_id, project_id, **kwargs):
        calls.append({'kind': kind, 'user_id': user_id, 'project_id': project_id, **kwargs})
        return ralph_events.RalphEventResult(
            kind=kind,
            user_id=user_id,
            conversation_id=project_id,
            deep_link=ralph_events.deep_link_for(project_id),
            send_attempted=False,
            successes=0,
        )

    monkeypatch.setattr(ralph_events, 'send_ralph_event', _spy)
    monkeypatch.setattr(ralph_routes, '_require_workspace', lambda sup, pid: None)
    monkeypatch.setattr(ralph_routes, '_read_project_owner', lambda sup, pid: 'joseph-lewis')
    monkeypatch.setattr(ralph_routes, '_read_project_origin', lambda sup, pid: (None, None))

    client = _make_client(monkeypatch)
    resp = client.post(
        '/api/v1/ralph/notify',
        json={'event': 'ralph_completed', 'project_id': 'conv-1'},
    )
    assert resp.status_code == 200, resp.text
    assert len(calls) == 1, '/notify must emit through the shared send_ralph_event (INV-3)'
    assert calls[0]['kind'] == 'ralph_completed'
    assert calls[0]['user_id'] == 'joseph-lewis'
    assert calls[0]['project_id'] == 'conv-1'


# --------------------------------------------------------------------------
# SM-1 — App /synthesize baseline smoke test (PRD §4.2, tracker T2)
# --------------------------------------------------------------------------
#
# SM-1 is the END-TO-END BASELINE every other path is compared against: a vague
# message POSTed to /synthesize must (a) come back with a checkbox PRD, (b) start
# a loop through the shared `_spawn_loop`, (c) register the owner so a later push
# is authorized, and (d) the loop's completion push must be "Autopilot"-labelled.
#
# Unlike the INV-1..INV-3 call-graph tests above (which spy ON `_spawn_loop` to
# prove the call reaches it), SM-1 drives the REAL `_spawn_loop` so owner
# registration actually happens on disk — then proves the registered owner is
# exactly what authorizes the completion push, tying synthesize→spawn→owner→push
# into one chain. The only seam stubbed is `synthesize_prd_markdown` (returning
# None, the server-test default with no upstream model) so the deterministic
# fallback checkbox PRD is produced — the genuinely-vague-message path.


class _SpineSupervisor:
    """A supervisor faithful enough to drive the REAL spine end-to-end.

    It exposes ``projects_root`` (so the real ``_register_project_owner`` writes
    an actual ``owner.json`` marker) and a ``start_loop`` that records the spawn
    and returns a running status — without the supervisor's bash/filesystem
    plumbing. Crucially this does NOT replace ``_spawn_loop`` (the T1 spies do):
    the real spawn runs, so owner registration + runner/JWT resolution are
    exercised for real, which is the whole point of an end-to-end baseline.
    """

    def __init__(self, projects_root: Path, status=None):
        self.projects_root = projects_root
        self.status = status or {
            'status': 'running',
            'loop_id': 'loop-sm1',
            'completed_tasks': 0,
            'total_tasks': 1,
        }
        self.calls: list[dict] = []

    def start_loop(self, project_id, **kwargs):
        self.calls.append({'project_id': project_id, **kwargs})
        return self.status


class _CapturingDispatcher:
    """Dispatcher stub mirroring the real ``send_for_event`` contract — captures
    ``data_extra`` so a test can assert the Autopilot/GoCode tag pair rides every
    push, and lets us render the OS tray title exactly as the dispatcher does."""

    fcm_enabled = True

    def __init__(self, successes: int = 2):
        self._successes = successes
        self.calls: list[dict] = []

    async def send_for_event(self, *, user_id, conversation_id, kind, title, body, data_extra):
        self.calls.append(
            {
                'user_id': user_id,
                'conversation_id': conversation_id,
                'kind': kind,
                'title': title,
                'body': body,
                'data_extra': data_extra,
            }
        )
        return self._successes


def _make_spine_client(monkeypatch, *, projects_root, user_id='joseph-lewis', dispatcher=None):
    """Build a client that drives the REAL spine: real `_spawn_loop`, a supervisor
    with a `projects_root` + recording `start_loop`, a synthesis seam that returns
    None (→ deterministic fallback PRD), and a dispatcher for the /notify leg."""
    async def _fake_get_user_auth(request):
        return _FakeUserAuth(user_id)

    async def _seam_none(uid, message, *, conversation_id=None, selected_repository=None,
                         ask_if_ambiguous=None, **kwargs):
        # Accept ask_if_ambiguous (added to the real /synthesize seam by T6b) plus any
        # future kwargs so this fallback seam never drifts out of sync with the route.
        return None  # no upstream model in the server-test → fallback checkbox PRD

    monkeypatch.setattr(ralph_routes, 'get_user_auth', _fake_get_user_auth)
    monkeypatch.delenv('RALPH_ALLOWED_GITHUB_LOGINS', raising=False)
    monkeypatch.delenv('OPENHANDS_ALLOWED_GITHUB_LOGINS', raising=False)
    monkeypatch.setattr(ralph_routes, 'synthesize_prd_markdown', _seam_none)

    supervisor = _SpineSupervisor(projects_root)
    app = FastAPI()
    app.include_router(ralph_routes.ralph_router)
    app.dependency_overrides[ralph_routes.get_supervisor] = lambda: supervisor
    app.dependency_overrides[ralph_routes.get_push_dispatcher] = lambda: dispatcher
    client = TestClient(app, headers={'Authorization': 'Bearer test-jwt'})
    client.spine_supervisor = supervisor  # exposed for assertions
    return client


def test_sm1_synthesize_produces_checkbox_prd_and_spawns_a_loop(monkeypatch, tmp_path):
    # (a) vague message → checkbox PRD, and (b) a loop starts via the shared spine.
    from openhands.server.routes import ralph_synthesis

    root = tmp_path / 'projects'
    client = _make_spine_client(monkeypatch, projects_root=root)

    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'make the app better somehow', 'conversation_id': 'conv-sm1'},
    )
    assert resp.status_code == 200, resp.text
    body = resp.json()

    # (a) a checkbox PRD comes back (the deterministic fallback, since no model).
    assert ralph_synthesis.has_checkboxes(body['prd_markdown'])
    assert ralph_routes._count_checkboxes(body['prd_markdown']) >= 1
    assert body['source'] == 'fallback'
    assert body['ralph_project_id'] == 'conv-sm1'  # projectId == conversation id

    # (b) exactly one loop spawned, on the conversation, with the synthesized PRD,
    # the default runner kind, and the inbound JWT threaded through as RALPH_OH_JWT
    # — all resolved inside the REAL `_spawn_loop` (not a spy), so this is the
    # genuine end-to-end spawn the other paths are compared against.
    calls = client.spine_supervisor.calls
    assert len(calls) == 1, '/synthesize must auto-start exactly one loop (SM-1)'
    assert calls[0]['project_id'] == 'conv-sm1'
    assert calls[0]['prd_markdown'] == body['prd_markdown']
    assert calls[0]['runner_kind'] == 'openhands-conversation'
    assert calls[0]['oh_jwt'] == 'test-jwt'


def test_sm1_owner_is_registered_at_spawn(monkeypatch, tmp_path):
    # (c) the bound user is registered as owner of the spawned project, in the
    # authoritative supervisor-owned marker (`<root>/<id>/owner.json`) — the real
    # `_register_project_owner` ran as part of `_spawn_loop`.
    root = tmp_path / 'projects'
    client = _make_spine_client(monkeypatch, projects_root=root)
    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'do something useful', 'conversation_id': 'conv-sm1'},
    )
    assert resp.status_code == 200, resp.text

    marker = root / 'conv-sm1' / 'owner.json'
    assert marker.is_file(), 'owner.json must be registered at loop spawn (SM-1)'
    import json as _json

    owner = _json.loads(marker.read_text(encoding='utf-8'))
    assert owner['owner_user_id'] == 'joseph-lewis'
    # A JWT-launched (app) loop carries no IDE origin labels (those are additive,
    # written only for the IDE-launch path) — the baseline marker is the plain shape.
    assert 'origin' not in owner and 'ide' not in owner


def test_sm1_completion_push_is_autopilot_labelled_for_the_registered_owner(monkeypatch, tmp_path):
    # (d) the loop's completion push is "Autopilot"-labelled, AND it is authorized
    # precisely because SM-1 registered the owner at spawn. This drives the WHOLE
    # baseline chain: synthesize → real _spawn_loop → owner.json → /notify
    # (owner-gated) → send_ralph_event → the Autopilot-decorated tray title.
    from openhands.server.push.dispatcher import _decorated_title

    root = tmp_path / 'projects'
    dispatcher = _CapturingDispatcher(successes=2)
    client = _make_spine_client(monkeypatch, projects_root=root, dispatcher=dispatcher)

    # Step 1 — synthesize + auto-start (registers `joseph-lewis` as owner).
    syn = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'ship a thing', 'conversation_id': 'conv-sm1'},
    )
    assert syn.status_code == 200, syn.text

    # The supervisor stub's `start_loop` does not create the bind-mounted
    # `workspace/` dir the real supervisor would; create it so `/notify`'s
    # existence gate (`_require_workspace`) passes — the owner.json the spawn wrote
    # is what actually authorizes the push.
    (root / 'conv-sm1' / 'workspace').mkdir(parents=True, exist_ok=True)

    # Step 2 — the loop completes → the driver fires the completion push as the
    # registered owner. A non-owner here would 403 (proven in test_ralph_notify);
    # this 200 is the owner-registration from step 1 doing its job.
    note = client.post(
        '/api/v1/ralph/notify',
        json={'event': 'ralph_completed', 'project_id': 'conv-sm1'},
    )
    assert note.status_code == 200, note.text

    # The push went through the unified dispatcher carrying the Autopilot+GoCode
    # tag pair (INV-3), for the right user/conversation/kind.
    assert len(dispatcher.calls) == 1, 'completion fires exactly one push (SM-1)'
    sent = dispatcher.calls[0]
    assert sent['kind'] == 'ralph_completed'
    assert sent['user_id'] == 'joseph-lewis'
    assert sent['conversation_id'] == 'conv-sm1'
    assert sent['data_extra']['source'] == 'gocode'
    assert sent['data_extra']['autopilot'] == 'true'

    # The OS-rendered tray title (built exactly as the dispatcher builds it from
    # the captured fields) carries the "Autopilot" label + the ✅ completion emoji
    # — this is the user-visible "Autopilot-labelled completion push" SM-1 asserts.
    rendered = _decorated_title(
        sent['kind'],
        sent['title'],
        source=sent['data_extra']['source'],
        autopilot=sent['data_extra']['autopilot'] == 'true',
    )
    assert 'Autopilot' in rendered
    assert rendered.startswith('✅')


# --------------------------------------------------------------------------
# SM-5 — Oracle parity (PRD §4.2, INV-4, tracker T4)
# --------------------------------------------------------------------------
#
# INV-4: "every in-loop question resolves through the SAME oracle path, no
# matter how the loop was started." SM-5 proves it at the point where it is
# decided — the Learned Oracle's entry point. ``engine.predict(user_id,
# question, ...)`` keys ONLY on the loop's BOUND USER + the question
# text/features; the entry path (app ``/synthesize`` vs IDE ``/notify/launch``),
# its ``origin``/``ide`` labels, the runner kind — NONE of it is an input to the
# oracle. So two loops for the SAME user, started via DIFFERENT paths, raising
# the SAME in-loop question, resolve to a byte-identical prediction AND the same
# escalate-vs-autoanswer decision — by construction, not by coincidence.
#
# Per PRD §7 ("call-graph assertions are brittle if done by grep") SM-5 prefers
# the refactor-robust form: (a) a static guard that no path-specific parameter
# ever leaks INTO the oracle signature (the one thing that COULD fork parity),
# and (b) driving the REAL ``engine.predict`` for two modelled paths and
# asserting identical resolution. SM-3 (IDE-launch) isn't built yet, so "the
# SM-3 loop" is modelled by its owner-marker shape (``origin='ide-launch'``,
# ``ide='cursor'``) — and the whole point SM-5 proves is that this shape is
# IRRELEVANT to how the question resolves.


def _oracle_users_dir(monkeypatch, tmp_path):
    """Point the oracle per-user state tree at an isolated tmp dir.

    ``store._users_root()`` reads ``OPENHANDS_USERS_DIR`` fresh on every call, so
    overriding the env var redirects ``decisions.jsonl`` / ``calibration.json``
    for the whole oracle stack without touching ``$HOME`` (mirrors the oracle
    suite's ``users_dir`` fixture, replicated here since this module lives under
    a different conftest)."""
    from openhands.server.oracle import store as _store

    root = tmp_path / 'users'
    root.mkdir(parents=True, exist_ok=True)
    monkeypatch.setenv(_store.ENV_USERS_DIR, str(root))
    return root


def _decision(qid: str, question_text: str, chosen: str) -> dict:
    """A minimal §5.1 decision record for seeding a user's oracle store."""
    return {
        'id': qid,
        'ts': '2026-06-06T00:00:00Z',
        'project_id': 'proj_x',
        'question_text': question_text,
        'category': 'naming',
        'options_presented': [chosen],
        'features': {},
        'answer': {'chosen': chosen, 'free_text': None},
        'answered_by': 'human',
        'oracle_predicted': '',
        'oracle_confidence': 0.0,
        'human_overrode': False,
        'embedding_ref': None,
    }


def _resolve_in_loop_question(owner_marker: dict, question, **predict_kwargs) -> dict:
    """Resolve an in-loop clarifying question the way the real spine does.

    The ``.ralph/questions/`` + oracle path keys the Learned Oracle on the loop's
    BOUND USER (``owner_user_id`` from the loop's owner marker) — never on how the
    loop was started. The marker may carry the §3.3 entry-path labels
    (``origin``/``ide``), but they are DELIBERATELY not forwarded to
    ``engine.predict``; that omission IS the parity guarantee SM-5 asserts.
    """
    from openhands.server.oracle import engine

    return engine.predict(owner_marker['owner_user_id'], question, **predict_kwargs)


# A representative SM-1 (app, JWT-launched) marker vs an SM-3 (IDE-launched)
# marker for the SAME bound user. Only the additive origin/ide labels differ.
_APP_MARKER = {'owner_user_id': 'github:777'}
_IDE_MARKER = {'owner_user_id': 'github:777', 'origin': 'ide-launch', 'ide': 'cursor'}


def test_sm5_oracle_predict_signature_carries_no_entry_path_input():
    # The structural backbone of parity: the oracle's prediction can only depend
    # on inputs in its signature. If a future refactor threaded a path-specific
    # input (origin / ide / runner kind / launch source) INTO predict, two paths
    # could diverge — so assert predict takes the bound user + the question (+
    # pure feature inputs) and NOTHING that names an entry path. RED-on-leak.
    import inspect

    from openhands.server.oracle import engine

    params = set(inspect.signature(engine.predict).parameters)
    assert 'user_id' in params, 'oracle keys on the bound user'
    assert 'question' in params, 'oracle keys on the question'
    forbidden = {
        'origin',
        'ide',
        'entry_path',
        'launched_from',
        'launch_source',
        'runner_kind',
        'source',
        'path',
    }
    leaked = forbidden & params
    assert not leaked, (
        f'oracle.predict must not take an entry-path input {sorted(leaked)} — '
        'a per-path input could fork in-loop question resolution (INV-4 parity).'
    )


def test_sm5_identical_question_resolves_identically_across_paths(monkeypatch, tmp_path):
    # Drive the REAL oracle for the same user via the app marker and the IDE
    # marker, raising the IDENTICAL in-loop question. A warm, consistent history
    # (6 same-answer decisions) makes recall meaningful so this is a non-trivial
    # prediction — yet both paths must return the byte-identical result.
    from openhands.server.oracle import store

    _oracle_users_dir(monkeypatch, tmp_path)
    question = 'Should we cache the user list in memory?'
    for i in range(6):
        store.append_decision('github:777', _decision(f'd{i}', question, 'Cache it'))

    app = _resolve_in_loop_question(_APP_MARKER, question)
    ide = _resolve_in_loop_question(_IDE_MARKER, question)

    # Same prediction, same confidence, same recalled refs — the entry path's
    # origin/ide labels changed nothing (INV-4).
    assert app['predicted'] == ide['predicted']
    assert app['confidence'] == ide['confidence']
    assert app['nearest_refs'] == ide['nearest_refs']
    # And the full explainable meta is identical (threshold, would_autoanswer,
    # every score) — the escalate-vs-autoanswer DECISION is path-independent.
    assert app['meta'] == ide['meta']
    assert app['meta']['threshold'] == ide['meta']['threshold']
    assert app['meta']['would_autoanswer'] == ide['meta']['would_autoanswer']


def test_sm5_escalate_threshold_behaviour_is_path_independent(monkeypatch, tmp_path):
    # The threshold/escalate behaviour the §5.3 driver acts on must also be
    # path-independent. A COLD-START user (no recall evidence) must escalate
    # (would_autoanswer False) at the same default threshold whether the loop was
    # app- or IDE-launched — the conservative "ask more while learning" path is
    # shared, not per-entry.
    from openhands.server.oracle import engine

    _oracle_users_dir(monkeypatch, tmp_path)  # empty store → cold start
    question = {
        'question_text': 'Pick a name for the new flag',
        'options': [{'label': 'enable_x'}, {'label': 'feature_x'}],
    }

    app = _resolve_in_loop_question(_APP_MARKER, question)
    ide = _resolve_in_loop_question(_IDE_MARKER, question)

    assert app['meta']['cold_start'] is True and ide['meta']['cold_start'] is True
    # Same threshold, same (escalating) decision, same capped confidence.
    assert app['meta']['threshold'] == engine.DEFAULT_THRESHOLD
    assert ide['meta']['threshold'] == engine.DEFAULT_THRESHOLD
    assert app['meta']['would_autoanswer'] is False
    assert ide['meta']['would_autoanswer'] is False
    assert app['confidence'] == ide['confidence']
    assert app['confidence'] <= engine.COLD_START_CEILING


# --------------------------------------------------------------------------
# SM-7 — Isolation (PRD §4.2, RED-on-leak, tracker T4)
# --------------------------------------------------------------------------
#
# The hard isolation invariant: a loop started by user A (ANY path) must NEVER
# push to user B's devices and must NEVER appear in user B's active-runs list.
# These tests are RED-on-leak — if the ownership boundary were dropped they fail
# loudly. They span BOTH halves of the invariant:
#   * "never appears in B's active-runs list" — drive /active as B over a real
#     supervisor holding A-owned running loops (app- AND IDE-launched).
#   * "never pushes to B's devices" — drive /notify as B for an A-owned project
#     (403, send_ralph_event never reached) AND prove the legitimate owner push
#     targets exactly A (the owner resolved from the marker), never B.
#   * the shared oracle store half — A's in-loop question never reads B's
#     decisions (the per-user store underpinning INV-4).


from openhands.server.services.ralph_supervisor import RalphSupervisor  # noqa: E402


def _write_loop(
    root: Path,
    project_id: str,
    owner: str,
    *,
    status: str = 'running',
    origin: str | None = None,
    ide: str | None = None,
) -> None:
    """Lay one project's on-disk registry under ``<root>/<id>/`` for SM-7.

    Writes ``workspace/.ralph/state.json`` (the snapshot ``refresh`` reads), the
    bind-mount ``workspace/`` dir (so ``/notify``'s existence gate passes), and
    the SUPERVISOR-OWNED ``owner.json`` marker (the authoritative ownership
    boundary) with the optional §3.3 ``origin``/``ide`` labels."""
    import json as _json

    ralph_dir = root / project_id / 'workspace' / '.ralph'
    ralph_dir.mkdir(parents=True, exist_ok=True)
    ralph_dir.joinpath('state.json').write_text(
        _json.dumps(
            {
                'status': status,
                'loop_id': f'loop-{project_id}',
                'started_at': '2026-06-06T13:00:00Z',
                'current_iter': 1,
                'completed_tasks': 0,
                'total_tasks': 1,
                'last_pid': 0,
            }
        )
        + '\n',
        encoding='utf-8',
    )
    marker = root / project_id / 'owner.json'
    payload: dict[str, str] = {'owner_user_id': owner}
    if origin:
        payload['origin'] = origin
    if ide:
        payload['ide'] = ide
    marker.write_text(_json.dumps(payload) + '\n', encoding='utf-8')


def _make_isolation_client(monkeypatch, supervisor, *, user_id, dispatcher=None):
    """A TestClient over a REAL supervisor with `alice`+`bob` both allow-listed.

    OWNERSHIP (the owner.json marker), not the allow-list, is what isolates the
    two users — both clear the `ralph:read` gate, so a leak would surface as a
    cross-user read/push, exactly what SM-7 hunts for."""
    async def _fake_get_user_auth(request):
        return _FakeUserAuth(user_id)

    monkeypatch.setattr(ralph_routes, 'get_user_auth', _fake_get_user_auth)
    monkeypatch.setenv('RALPH_ALLOWED_GITHUB_LOGINS', 'alice,bob')
    app = FastAPI()
    app.include_router(ralph_routes.ralph_router)
    app.dependency_overrides[ralph_routes.get_supervisor] = lambda: supervisor
    if dispatcher is not None:
        app.dependency_overrides[ralph_routes.get_push_dispatcher] = lambda: dispatcher
    return TestClient(app, headers={'Authorization': 'Bearer test-jwt'})


def test_sm7_user_a_loop_never_appears_in_user_b_active_list(tmp_path, monkeypatch):
    # User A owns two running loops — one app-launched (no origin), one
    # IDE-launched (origin label). User B owns one. /active is per-user: B sees
    # ONLY b's loop, A sees ONLY a's. A leak (dropping the owner filter) would
    # surface A's loops in B's list → RED.
    sup = RalphSupervisor(tmp_path / 'projects')
    _write_loop(sup.projects_root, 'a-app', owner='alice')
    _write_loop(sup.projects_root, 'a-ide', owner='alice', origin='ide-launch', ide='cursor')
    _write_loop(sup.projects_root, 'b-app', owner='bob')

    as_b = _make_isolation_client(monkeypatch, sup, user_id='bob')
    resp_b = as_b.get('/api/v1/ralph/active')
    assert resp_b.status_code == 200, resp_b.text
    ids_b = {e['project_id'] for e in resp_b.json()['loops']}
    assert ids_b == {'b-app'}, 'user B must see ONLY its own loop (SM-7)'
    assert 'a-app' not in ids_b and 'a-ide' not in ids_b

    as_a = _make_isolation_client(monkeypatch, sup, user_id='alice')
    resp_a = as_a.get('/api/v1/ralph/active')
    ids_a = {e['project_id'] for e in resp_a.json()['loops']}
    assert ids_a == {'a-app', 'a-ide'}, 'user A sees both its own loops, regardless of path'


def test_sm7_user_b_cannot_push_for_user_a_loop(tmp_path, monkeypatch):
    # /notify is owner-gated: user B firing a completion push for an A-owned
    # project is refused (403) BEFORE the shared sender runs — so no push ever
    # reaches A's devices on B's behalf. Spy on send_ralph_event to prove it was
    # never invoked (a leak that sent the push anyway → RED).
    calls: list[dict] = []

    async def _spy(dispatcher, *, kind, user_id, project_id, **kwargs):
        calls.append({'kind': kind, 'user_id': user_id, 'project_id': project_id})
        return ralph_events.RalphEventResult(
            kind=kind,
            user_id=user_id,
            conversation_id=project_id,
            deep_link=ralph_events.deep_link_for(project_id),
            send_attempted=False,
            successes=0,
        )

    monkeypatch.setattr(ralph_events, 'send_ralph_event', _spy)

    sup = RalphSupervisor(tmp_path / 'projects')
    _write_loop(sup.projects_root, 'a-app', owner='alice')  # workspace exists → 403, not 404

    as_b = _make_isolation_client(monkeypatch, sup, user_id='bob')
    resp = as_b.post(
        '/api/v1/ralph/notify',
        json={'event': 'ralph_completed', 'project_id': 'a-app'},
    )
    assert resp.status_code == 403, resp.text
    assert resp.json()['detail']['reason'] == 'not_project_owner'
    assert calls == [], 'a cross-user push must NEVER reach the shared sender (SM-7)'


def test_sm7_owner_push_targets_only_the_owner(tmp_path, monkeypatch):
    # The legitimate flip side: A's own completion push routes to A's devices —
    # the user_id handed to the shared sender is the OWNER (resolved from the
    # marker / JWT sub), never some other user. So the fan-out can only ever
    # reach A, by construction (INV-3 + ownership).
    calls: list[dict] = []

    async def _spy(dispatcher, *, kind, user_id, project_id, **kwargs):
        calls.append({'kind': kind, 'user_id': user_id, 'project_id': project_id})
        return ralph_events.RalphEventResult(
            kind=kind,
            user_id=user_id,
            conversation_id=project_id,
            deep_link=ralph_events.deep_link_for(project_id),
            send_attempted=False,
            successes=0,
        )

    monkeypatch.setattr(ralph_events, 'send_ralph_event', _spy)

    sup = RalphSupervisor(tmp_path / 'projects')
    _write_loop(sup.projects_root, 'a-app', owner='alice')

    as_a = _make_isolation_client(monkeypatch, sup, user_id='alice')
    resp = as_a.post(
        '/api/v1/ralph/notify',
        json={'event': 'ralph_completed', 'project_id': 'a-app'},
    )
    assert resp.status_code == 200, resp.text
    assert len(calls) == 1
    assert calls[0]['user_id'] == 'alice', 'the push targets exactly the owner (SM-7)'
    assert calls[0]['project_id'] == 'a-app'


def test_sm7_oracle_store_isolation_holds_in_loop_context(monkeypatch, tmp_path):
    # The shared-oracle half of isolation: an in-loop question raised in user A's
    # loop reads ONLY A's decision store — user B's past answers (even to a
    # word-for-word identical question) never surface in A's nearest_refs. This
    # is the per-user store that underpins INV-4 across every entry path.
    from openhands.server.oracle import store

    _oracle_users_dir(monkeypatch, tmp_path)
    question = 'Should we cache the user list in memory?'
    for i in range(6):
        store.append_decision('github:111', _decision(f'a{i}', question, 'Cache it'))
    store.append_decision('github:222', _decision('b0', question, 'B-ONLY-SECRET'))

    out_a = _resolve_in_loop_question({'owner_user_id': 'github:111'}, question)
    ref_ids = {r['id'] for r in out_a['nearest_refs']}
    ref_choices = {r['chosen'] for r in out_a['nearest_refs']}
    assert ref_ids and ref_ids.issubset({f'a{i}' for i in range(6)})
    assert 'b0' not in ref_ids, "A's oracle must never read B's decisions (SM-7)"
    assert 'B-ONLY-SECRET' not in ref_choices


# --------------------------------------------------------------------------
# T6c — distinct labelled notification for EVERY question/halt/done type (§5.3)
# --------------------------------------------------------------------------
#
# §5.3 closes the last labelling gap: a SYNTHESIS-time clarifying question
# (raised BEFORE the loop spawns) gets its own ``ralph_synth_question`` push kind
# so the operator can tell FOUR tray states apart at a glance —
#   ❓ setup question before starting   (ralph_synth_question)
#   ❓ needs your input                 (ralph_question, in-loop Oracle)
#   ⚠️ paused                            (ralph_halted)
#   ✅ finished                          (ralph_completed)
# It rides the SAME send_ralph_event → PushDispatcher path (INV-3) carrying
# {source:"gocode", autopilot:"true"}, and is fired ONLY on a detached /
# server-side synthesis path — an interactive app already showing the question
# card inline must NOT get a second (push) copy.

from openhands.server.push import dispatcher as push_dispatcher  # noqa: E402

#: A synthesis reply that asks a clarifying question instead of drafting a PRD
#: (the model emits ONLY a fenced ``pockethands-question`` block, no checkboxes).
_T6C_QUESTION_REPLY = (
    '```pockethands-question\n'
    '{\n'
    '  "schema": "pockethands.question.v1",\n'
    '  "origin": "ralph_synthesis",\n'
    '  "questions": [\n'
    '    {\n'
    '      "header": "Storage",\n'
    '      "prompt": "Where should preferences persist?",\n'
    '      "multiSelect": false,\n'
    '      "options": [\n'
    '        {"label": "On device", "description": "local only"},\n'
    '        {"label": "Synced", "description": "server-backed"}\n'
    '      ]\n'
    '    }\n'
    '  ]\n'
    '}\n'
    '```\n'
)


def _os_tray_title(kind: str) -> str:
    """Render the OS tray title EXACTLY as the dispatcher ships it for ``kind``.

    Mirrors the real send path: ``send_ralph_event`` hands the base title +
    ``{source:"gocode", autopilot:"true"}`` to ``send_for_event`` →
    ``build_payload`` → ``_decorated_title``. We read the resulting
    ``notification.title`` — the string the OS actually draws when backgrounded.
    """
    base_title, _body = ralph_events._title_and_body(kind, None)
    message = push_dispatcher.build_payload(
        conversation_id='conv-t6c',
        kind=kind,
        title=base_title,
        body='body',
        target={'topic': 'conversations.conv-t6c'},
        data_extra={'source': 'gocode', 'autopilot': 'true'},
    )
    return message['notification']['title']


def test_t6c_synth_question_kind_is_registered_on_the_shared_path():
    # The new kind is a first-class member of the SHARED push contract — relayable
    # by the one dispatcher (ACCEPTED_KINDS / RALPH_KINDS), carrying the ❓ status
    # glyph, with exactly one title + body source (INV-3 one-notification-path).
    assert ralph_events.RALPH_SYNTH_QUESTION == 'ralph_synth_question'
    assert ralph_events.RALPH_SYNTH_QUESTION in push_dispatcher.RALPH_KINDS
    assert ralph_events.RALPH_SYNTH_QUESTION in push_dispatcher.ACCEPTED_KINDS
    # ❓ glyph — same family as the in-loop question (the title copy distinguishes).
    assert push_dispatcher._STATUS_EMOJI[ralph_events.RALPH_SYNTH_QUESTION] == '❓'
    # One title/body source per kind (no bespoke per-path copy) — the INV-3 map
    # check (test_inv3_every_lifecycle_kind_has_exactly_one_title_source) keys off
    # this too, so the new kind MUST be present in both maps.
    assert ralph_events.RALPH_SYNTH_QUESTION in ralph_events._DEFAULT_TITLES
    assert ralph_events.RALPH_SYNTH_QUESTION in ralph_events._DEFAULT_BODIES


def test_t6c_four_lifecycle_titles_are_distinct_and_autopilot_labelled():
    # The operator's exact requirement: setup-question / in-loop-question / paused
    # / finished render as FOUR visually-distinct, "Autopilot"-labelled tray
    # titles. Rendered through the REAL dispatcher decoration path, every one
    # carries the Autopilot badge and they are all distinct strings.
    kinds = {
        'synth_question': ralph_events.RALPH_SYNTH_QUESTION,
        'in_loop_question': ralph_events.RALPH_QUESTION,
        'halted': ralph_events.RALPH_HALTED,
        'finished': ralph_events.RALPH_COMPLETED,
    }
    titles = {name: _os_tray_title(kind) for name, kind in kinds.items()}

    # Every one is Autopilot-badged and never says the internal "Ralph" name.
    for name, title in titles.items():
        assert 'Autopilot' in title, f'{name} tray title must be Autopilot-labelled: {title!r}'
        assert 'Ralph' not in title, f'{name} tray title must not leak "Ralph": {title!r}'

    # All four are DISTINCT — the whole point of §5.3 (tell them apart at a glance).
    rendered = list(titles.values())
    assert len(set(rendered)) == 4, f'the four lifecycle titles must be distinct: {rendered!r}'

    # The two ❓ kinds SHARE the glyph but DIFFER in copy (setup vs in-loop), and
    # the halt/done kinds carry their own status glyphs.
    assert titles['synth_question'].startswith('❓')
    assert titles['in_loop_question'].startswith('❓')
    assert titles['synth_question'] != titles['in_loop_question']
    assert titles['halted'].startswith('⚠️')
    assert titles['finished'].startswith('✅')


def _make_synth_question_client(monkeypatch, *, dispatcher, user_id='joseph-lewis', seam=None):
    """Drive ``/synthesize`` so the model asks a clarifying question (no loop spawns).

    The synthesis seam returns a ``pockethands-question`` block, so the endpoint
    takes the §5.2 question branch and returns before ``_spawn_loop`` — a plain
    ``object()`` supervisor is enough. ``get_push_dispatcher`` is monkeypatched on
    the route module (the synth-question push resolves it lazily, not via a FastAPI
    dependency) so the capturing dispatcher receives any push the branch fires.
    """
    async def _fake_get_user_auth(request):
        return _FakeUserAuth(user_id)

    async def _question_seam(
        uid, message, *, conversation_id=None, selected_repository=None,
        ask_if_ambiguous=True, **kwargs
    ):
        return _T6C_QUESTION_REPLY

    monkeypatch.setattr(ralph_routes, 'get_user_auth', _fake_get_user_auth)
    monkeypatch.delenv('RALPH_ALLOWED_GITHUB_LOGINS', raising=False)
    monkeypatch.delenv('OPENHANDS_ALLOWED_GITHUB_LOGINS', raising=False)
    monkeypatch.setattr(ralph_routes, 'synthesize_prd_markdown', seam or _question_seam)
    monkeypatch.setattr(ralph_routes, 'get_push_dispatcher', lambda: dispatcher)

    app = FastAPI()
    app.include_router(ralph_routes.ralph_router)
    app.dependency_overrides[ralph_routes.get_supervisor] = lambda: object()
    return TestClient(app, headers={'Authorization': 'Bearer test-jwt'})


class _SynthCapturingDispatcher:
    """Records every ``send_for_event`` call (the real dispatcher's contract)."""

    fcm_enabled = True

    def __init__(self):
        self.calls: list[dict] = []

    async def send_for_event(self, *, user_id, conversation_id, kind, title, body, data_extra):
        self.calls.append(
            {
                'user_id': user_id,
                'conversation_id': conversation_id,
                'kind': kind,
                'title': title,
                'body': body,
                'data_extra': data_extra,
            }
        )
        return 1


def test_t6c_detached_synthesis_question_fires_one_synth_question_push(monkeypatch):
    # A DETACHED caller (server-side / backgrounded — not showing the card inline)
    # that hits a synthesis-time question gets ONE ralph_synth_question push,
    # through the SAME send_ralph_event/dispatcher path, carrying the Autopilot +
    # GoCode tag pair, deep-linked to the conversation. The loop is NOT started.
    disp = _SynthCapturingDispatcher()
    client = _make_synth_question_client(monkeypatch, dispatcher=disp)

    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'add settings', 'conversation_id': 'conv-d', 'detached': True},
    )
    assert resp.status_code == 200, resp.text
    body = resp.json()
    # The endpoint still returns the question (the push is ADDITIVE, not a swap).
    assert body['asked_questions'] is True
    assert body['source'] == 'question'

    # Exactly one push, of the new kind, on the shared path.
    assert len(disp.calls) == 1, 'a detached synthesis question fires exactly one push'
    call = disp.calls[0]
    assert call['kind'] == 'ralph_synth_question'
    assert call['conversation_id'] == 'conv-d'
    assert call['data_extra']['source'] == 'gocode'
    assert call['data_extra']['autopilot'] == 'true'
    # The tray body carries the question text (§5.3).
    assert call['body'] == 'Where should preferences persist?'


def test_t6c_interactive_synthesis_question_does_not_double_fire(monkeypatch):
    # An INTERACTIVE app session (the default, detached=False) is ALREADY showing
    # the question card inline — it must NOT also receive a push (no double-fire).
    disp = _SynthCapturingDispatcher()
    client = _make_synth_question_client(monkeypatch, dispatcher=disp)

    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'add settings', 'conversation_id': 'conv-i'},
    )
    assert resp.status_code == 200, resp.text
    assert resp.json()['asked_questions'] is True
    assert disp.calls == [], 'an inline (non-detached) question card must not also push'


def test_t6c_detached_clear_message_does_not_fire_synth_question_push(monkeypatch):
    # The push is gated on a QUESTION, not on `detached` alone: a detached caller
    # whose message synthesizes cleanly (a PRD, no question) gets NO
    # ralph_synth_question push — the loop just starts. Guards against firing a
    # "setup question" push when there is no setup question.
    disp = _SynthCapturingDispatcher()

    async def _prd_seam(uid, message, *, conversation_id=None, selected_repository=None,
                        ask_if_ambiguous=True, **kwargs):
        return _CHECKBOX_PRD

    spawn = _SpawnSpy()
    monkeypatch.setattr(ralph_routes, '_spawn_loop', spawn)
    client = _make_synth_question_client(monkeypatch, dispatcher=disp, seam=_prd_seam)

    resp = client.post(
        '/api/v1/ralph/synthesize',
        json={'message': 'add a dark mode toggle', 'conversation_id': 'conv-c', 'detached': True},
    )
    assert resp.status_code == 200, resp.text
    assert resp.json()['asked_questions'] is False
    assert disp.calls == [], 'no synth-question push when synthesis did not ask a question'
    assert len(spawn.calls) == 1, 'a clean detached synthesize still auto-starts the loop'


# --------------------------------------------------------------------------
# SM-3 — IDE-launch equivalence (PRD §4.2, INV-1/INV-3, tracker T7)
# --------------------------------------------------------------------------
#
# SM-3 proves the FOURTH-but-really-third entry path — a headless IDE launch via
# the ``gck_``-keyed ``POST /api/v1/notify/launch`` — funnels onto the SAME spine
# as an app loop. The acceptance (PRD §4.2 SM-3): with a ``gck_`` key, POST a
# task → it MINTS the loop OH JWT, calls the SAME ``_spawn_loop`` as SM-1, stamps
# ``origin:ide-launch``, registers the owner, the completion push carries BOTH
# ``autopilot:"true"`` AND the origin label, and the produced loop is equivalent
# (same runner-kind / model resolution) to an app loop for the same user — only
# the additive ``origin``/``ide`` labels differ.
#
# UNBLOCKING PRD: ``docs/POCKETHANDS_REMOTE_AUTOPILOT_LAUNCH_PRD_2026-06-05.md``
# (the "Remote Autopilot Launch" PRD). The tracker line described SM-3 as
# ``skip``-with-TODO "until Remote-Autopilot-Launch lands" — but that PRD HAS
# LANDED (``/notify/launch`` is fully built + tested under
# ``tests/push/test_notify_launch_*.py``, and ``_spawn_loop`` already takes
# ``oh_jwt_override``/``origin``/``ide``). Per this PRD §7 ("If this PRD is
# sequenced AFTER both, the skips can be live immediately") SM-3 is therefore
# written LIVE, not skipped — it is the safety net that keeps the IDE path on the
# spine as the loop logic evolves. It drives the REAL launch endpoint against a
# fake supervisor (no bash/docker), mirroring ``tests/push/test_notify_launch_spawn.py``.

pytest.importorskip('sqlalchemy')

from datetime import datetime, timezone  # noqa: E402

from openhands.server.push import notify_routes  # noqa: E402
from openhands.server.push import routes as push_routes  # noqa: E402
from openhands.server.push.models import (  # noqa: E402
    AgentApiKey,
    hash_api_key,
    init_db,
    make_engine,
    make_session_factory,
)

#: A canonical numeric ``github:<digits>`` id (sanitises to ``github-<digits>``
#: for the ``ralph:*`` allow-list) — the SAME bound user for both the app loop
#: and the IDE loop, so "equivalent for the same user" is literally the same id.
_SM3_BOUND_USER = 'github:42229769'
_SM3_SANITIZED_LOGIN = 'github-42229769'
_SM3_KEY = 'gck_sm3sharedspine'
_SM3_IDE = 'cursor'


class _Sm3Supervisor:
    """A no-bash supervisor faithful enough to drive the REAL spine for BOTH the
    app ``/start`` and the IDE ``/notify/launch`` paths against one registry.

    Exposes ``projects_root`` (so the real ``_register_project_owner`` writes an
    actual ``owner.json`` — with the ``origin``/``ide`` labels for the IDE path)
    and records every ``start_loop`` so a test can compare the resolved
    runner-kind / model / PRD across paths."""

    def __init__(self, projects_root: Path):
        self.projects_root = projects_root
        self.calls: list[dict] = []

    def start_loop(self, project_id, **kwargs):
        self.calls.append({'project_id': project_id, **kwargs})
        return {'loop_id': f'loop-{project_id}', 'status': 'running'}

    def call_for(self, project_id: str) -> dict:
        for call in self.calls:
            if call['project_id'] == project_id:
                return call
        raise AssertionError(f'no start_loop call recorded for {project_id!r}')


def _sm3_session_factory(tmp_path: Path):
    engine = make_engine(str(tmp_path / 'sm3-launch.db'))
    init_db(engine)
    factory = make_session_factory(engine)
    now = datetime.now(timezone.utc)
    with factory() as session, session.begin():
        session.add(
            AgentApiKey(
                id='key-sm3',
                key_hash=hash_api_key(_SM3_KEY),
                user_id=_SM3_BOUND_USER,
                label='MacBook',
                created_at=now,
                revoked_at=None,
            )
        )
    return factory


def _make_sm3_client(monkeypatch, tmp_path, *, dispatcher=None):
    """One TestClient wiring BOTH the notify router (the ``gck_`` launch path) and
    the ralph router (the app ``/start`` + owner-gated ``/notify`` push), over a
    single fake supervisor — so the two paths' spawns land in one registry and
    can be compared. The OH-JWT mint + the ``ralph:start`` gate are REAL (a real
    signing secret + the bound id allow-listed)."""
    supervisor = _Sm3Supervisor(tmp_path / 'projects')

    async def _fake_get_user_auth(request):  # the app /start + /notify identity
        return _FakeUserAuth(_SM3_BOUND_USER)

    # The mint + allow-list, shared by both paths (same as the launch suite).
    monkeypatch.setenv('OPENHANDS_JWT_SECRET', 'a' * 64)
    monkeypatch.setenv('RALPH_ALLOWED_GITHUB_LOGINS', _SM3_SANITIZED_LOGIN)
    monkeypatch.setattr(ralph_routes, 'get_user_auth', _fake_get_user_auth)
    monkeypatch.setattr(notify_routes, 'get_user_auth', _fake_get_user_auth)
    # The launch path resolves the supervisor via the module-level
    # `ralph.get_supervisor()` (not the FastAPI dependency), so set the global too.
    monkeypatch.setattr(ralph_routes, '_supervisor', supervisor)
    notify_routes._reset_rate_limit_state()

    session_factory = _sm3_session_factory(tmp_path)

    app = FastAPI()
    app.include_router(notify_routes.notify_router)
    app.include_router(ralph_routes.ralph_router)
    app.dependency_overrides[push_routes.get_session_factory] = lambda: session_factory
    app.dependency_overrides[ralph_routes.get_supervisor] = lambda: supervisor
    if dispatcher is not None:
        app.dependency_overrides[ralph_routes.get_push_dispatcher] = lambda: dispatcher
    # Default header is the app JWT; the launch calls override it with the gck_ key.
    client = TestClient(app, headers={'Authorization': 'Bearer test-jwt'})
    client.sm3_supervisor = supervisor  # exposed for assertions
    return client


def _sm3_launch(client, **body):
    return client.post(
        '/api/v1/notify/launch',
        json=body,
        headers={'Authorization': f'Bearer {_SM3_KEY}'},
    )


def test_sm3_launch_reaches_shared_spawn_and_stamps_origin(monkeypatch, tmp_path):
    # The core SM-3 assertion: a `gck_`-keyed launch MINTS the OH JWT, funnels
    # through the SAME `_spawn_loop` as SM-1 (the supervisor's start_loop ran
    # once), defaults to the `openhands-conversation` runner, and stamps
    # origin:ide-launch + the ide label into the owner marker (§3.3).
    import json as _json

    client = _make_sm3_client(monkeypatch, tmp_path)
    resp = _sm3_launch(client, message='make the app better somehow', ide=_SM3_IDE)
    assert resp.status_code == 202, resp.text
    body = resp.json()
    assert body['origin'] == 'ide-launch'
    project_id = body['project_id']
    assert project_id == body['conversation_id']  # a Ralph project IS its conversation

    sup = client.sm3_supervisor
    call = sup.call_for(project_id)
    # SAME shared spine: exactly one spawn, default runner, with a MINTED token
    # (the desktop never held a JWT — the server bridged the gck_ binding).
    assert len(sup.calls) == 1, 'launch must spawn exactly one loop via the shared _spawn_loop'
    assert call['runner_kind'] == 'openhands-conversation'
    assert call['oh_jwt'], 'launch must mint + thread the loop OH JWT'
    assert call['oh_jwt'] != 'test-jwt', 'the minted token is NOT an inbound app JWT'
    assert call['user_id'] == _SM3_BOUND_USER, 'owner is the gck_ key binding, not the body'

    # origin/ide stamped into the authoritative supervisor-owned marker (§3.3).
    marker = sup.projects_root / project_id / 'owner.json'
    assert marker.is_file(), 'launch registers the owner at spawn (SM-3)'
    owner = _json.loads(marker.read_text(encoding='utf-8'))
    assert owner['owner_user_id'] == _SM3_BOUND_USER
    assert owner['origin'] == 'ide-launch'
    assert owner['ide'] == _SM3_IDE


def test_sm3_completion_push_carries_autopilot_and_origin_label(monkeypatch, tmp_path):
    # The completion push for an IDE loop carries BOTH autopilot:"true" (INV-3)
    # AND the origin/ide labels read back from the owner marker (§3.3) — so the
    # tray can badge "Autopilot (from Cursor) — finished". Drives the WHOLE chain:
    # launch → real _spawn_loop → owner.json(origin) → /notify (owner-gated) →
    # send_ralph_event → the dispatcher payload.
    dispatcher = _CapturingDispatcher(successes=2)
    client = _make_sm3_client(monkeypatch, tmp_path, dispatcher=dispatcher)

    launched = _sm3_launch(client, message='ship a thing', ide=_SM3_IDE)
    assert launched.status_code == 202, launched.text
    project_id = launched.json()['project_id']

    # The fake supervisor's start_loop does not create the bind-mounted workspace/
    # dir the real one would; create it so /notify's existence gate passes — the
    # owner.json the spawn wrote is what authorizes the (owner) push.
    (client.sm3_supervisor.projects_root / project_id / 'workspace').mkdir(parents=True, exist_ok=True)

    note = client.post(
        '/api/v1/ralph/notify',
        json={'event': 'ralph_completed', 'project_id': project_id},
    )
    assert note.status_code == 200, note.text

    assert len(dispatcher.calls) == 1, 'completion fires exactly one push (SM-3)'
    sent = dispatcher.calls[0]
    assert sent['kind'] == 'ralph_completed'
    assert sent['user_id'] == _SM3_BOUND_USER
    assert sent['conversation_id'] == project_id
    # BOTH the Autopilot/GoCode tag pair AND the origin labelling ride the payload.
    assert sent['data_extra']['source'] == 'gocode'
    assert sent['data_extra']['autopilot'] == 'true'
    assert sent['data_extra']['origin'] == 'ide-launch'
    assert sent['data_extra']['ide'] == _SM3_IDE


def test_sm3_loop_is_equivalent_to_app_loop_except_origin(monkeypatch, tmp_path):
    # The literal "same logic, different trigger" assertion: an app /start loop
    # and an IDE /notify/launch loop for the SAME user + SAME PRD resolve to the
    # IDENTICAL runner kind / model / PRD at the shared spawn — only the additive
    # origin/ide owner labels differ. (SM-4, tracker T8, generalises this to the
    # full state/capability set; SM-3 pins the runner-kind/model equivalence the
    # acceptance calls out.)
    import json as _json

    client = _make_sm3_client(monkeypatch, tmp_path)

    # App path: JWT-authed /start with a supplied checkbox PRD.
    app_resp = client.post(
        '/api/v1/ralph/start',
        json={'project_id': 'conv-app', 'prd_markdown': _b64(_CHECKBOX_PRD)},
    )
    assert app_resp.status_code == 200, app_resp.text

    # IDE path: gck_-keyed launch with the SAME PRD bytes.
    ide_resp = _sm3_launch(client, prd_markdown=_b64(_CHECKBOX_PRD), ide=_SM3_IDE)
    assert ide_resp.status_code == 202, ide_resp.text
    ide_project = ide_resp.json()['project_id']

    sup = client.sm3_supervisor
    app_call = sup.call_for('conv-app')
    ide_call = sup.call_for(ide_project)

    # The loop-defining inputs are byte-identical across paths (the spine resolved
    # them the same way for the same user) — runner kind, model, PRD, owner.
    assert app_call['runner_kind'] == ide_call['runner_kind'] == 'openhands-conversation'
    assert app_call['model_override'] == ide_call['model_override']
    assert app_call['prd_markdown'] == ide_call['prd_markdown'] == _CHECKBOX_PRD
    assert app_call['user_id'] == ide_call['user_id'] == _SM3_BOUND_USER
    # Both carry an OH JWT; they differ only by SOURCE (app = inbound header,
    # IDE = server-minted) — both non-empty, neither path skips the credential.
    assert app_call['oh_jwt'] and ide_call['oh_jwt']

    # The ONLY difference is the additive origin/ide labelling on the owner marker.
    app_owner = _json.loads((sup.projects_root / 'conv-app' / 'owner.json').read_text())
    ide_owner = _json.loads((sup.projects_root / ide_project / 'owner.json').read_text())
    assert 'origin' not in app_owner and 'ide' not in app_owner, 'app loop has no IDE origin'
    assert ide_owner['origin'] == 'ide-launch' and ide_owner['ide'] == _SM3_IDE
    # Strip the additive labels and the two markers are the same owner record.
    assert {k: v for k, v in ide_owner.items() if k not in ('origin', 'ide')} == app_owner


# ==========================================================================
# SM-4 — Cross-path equivalence (PRD §4.2, INV-5/INV-6, tracker T8)
# --------------------------------------------------------------------------
#
# SM-4 is the literal "same logic, different trigger" assertion the operator
# asked for, GENERALISED beyond what SM-3 pins. SM-3 proved the IDE path lands on
# the spine and matches the app loop on runner-kind / model / PRD. SM-4 widens
# that to the FULL spawn-input set and the §2 capability invariant: for the SAME
# user + SAME task, an app ``/start`` loop and an IDE ``/notify/launch`` loop
# resolve to an IDENTICAL loop definition — same runner kind, model, PRD, owner,
# AND the same per-user capability set (MCP set + microagents) — with the entry
# path contributing ONLY the additive ``origin``/``ide`` owner labels and NOTHING
# that reaches the loop machinery. (PRD §4.2 SM-4: "assert the resulting
# state.json / runner kind / model / capability set are identical except for the
# origin label.")
#
# WHY THIS IS LIVE, NOT ``skip``-with-TODO (the tracker T8 line predates the
# sequencing being resolved): SM-4's only BUILD dependency is the IDE entry path
# (``/notify/launch``), which ships as part of the Remote Autopilot Launch PRD —
# ALREADY LANDED (see the SM-3 block above; ``_spawn_loop`` already takes
# ``origin``/``ide``, ``notify_routes._launch_loop`` mints the JWT + spawns via
# ``_spawn_launch_loop`` → the shared ``_spawn_loop``). Per this PRD §7 ("If this
# PRD is sequenced AFTER both, the skips can be live immediately") the cross-path
# equivalence is testable NOW. Crucially the capability-set dimension (INV-5)
# does NOT require Dynamic Workflows to ship: INV-5 is that the capability set is
# resolved from the *bound user*, not the entry point — an equivalence that holds
# whatever happens to be *in* the set. The DW-specific FUNCTIONAL inheritance (a
# loop iteration can actually CALL a stubbed ``run_workflow`` and continue) is a
# separate guarantee — tracker T9 / SM-6 / G-DW1..G-DW3 — and stays
# ``skip``-with-TODO until the Dynamic Workflows PRD lands.
#
# UNBLOCKING PRD (IDE path, LANDED):
#   docs/POCKETHANDS_REMOTE_AUTOPILOT_LAUNCH_PRD_2026-06-05.md
# DEFERRED to T9 / SM-6 (DW functional inheritance, NOT yet landed):
#   docs/POCKETHANDS_DYNAMIC_WORKFLOWS_PRD_2026-06-05.md

#: The spawn-input keys that DEFINE the loop's behaviour + capability set. They
#: must be byte-identical across entry paths for the same user + task. Excluded:
#: ``project_id`` (each loop has its own id) and ``oh_jwt`` (both paths supply a
#: non-empty token, but from different SOURCES — app = inbound header, IDE =
#: server-minted — so SM-4 asserts both-present for that one, not byte-equal).
_SM4_LOOP_DEFINING_KEYS = frozenset(
    {
        'prd_markdown',
        'prd_filename',
        'branch_suffix',
        'model_override',
        'max_iter',
        'hang_overrides',
        'init_args',
        'runner_kind',
        'user_id',
    }
)


def _sm4_spawn_both_paths(monkeypatch, tmp_path):
    """Drive BOTH entry paths for the SAME user + SAME PRD over one supervisor and
    return ``(supervisor, app_call, ide_call)`` — the recorded ``start_loop``
    kwargs for each path. Reuses the SM-3 client (wires the notify launch router +
    the ralph router over one fake supervisor), so the two spawns land in one
    registry and are directly comparable."""
    client = _make_sm3_client(monkeypatch, tmp_path)

    # App path: JWT-authed /start with the supplied checkbox PRD.
    app_resp = client.post(
        '/api/v1/ralph/start',
        json={'project_id': 'conv-app-sm4', 'prd_markdown': _b64(_CHECKBOX_PRD)},
    )
    assert app_resp.status_code == 200, app_resp.text

    # IDE path: gck_-keyed launch with the SAME PRD bytes for the SAME bound user.
    ide_resp = _sm3_launch(client, prd_markdown=_b64(_CHECKBOX_PRD), ide=_SM3_IDE)
    assert ide_resp.status_code == 202, ide_resp.text
    ide_project = ide_resp.json()['project_id']

    sup = client.sm3_supervisor
    return sup, sup.call_for('conv-app-sm4'), sup.call_for(ide_project)


def test_sm4_full_loop_definition_is_identical_across_paths(monkeypatch, tmp_path):
    # The generalisation of SM-3: not just runner-kind/model/PRD, but EVERY
    # loop-defining spawn input is byte-identical for the same user + task. A
    # future per-path tweak (a different default branch, an init-arg only the IDE
    # path injects, a model resolved from the entry point instead of the user)
    # trips this — the loops would no longer be "the same logic, different trigger".
    _sup, app_call, ide_call = _sm4_spawn_both_paths(monkeypatch, tmp_path)

    for key in _SM4_LOOP_DEFINING_KEYS:
        assert app_call.get(key) == ide_call.get(key), (
            f'cross-path divergence on {key!r}: app={app_call.get(key)!r} '
            f'ide={ide_call.get(key)!r} — both paths must resolve the SAME loop '
            'definition for the same user + task (SM-4).'
        )
    # Both carry a non-empty OH JWT; they differ only by SOURCE (app = inbound
    # header, IDE = server-minted), which is not a loop-behaviour difference.
    assert app_call.get('oh_jwt') and ide_call.get('oh_jwt')
    # The bound user is literally the same id on both paths — the precondition for
    # the capability set being identical (INV-5, asserted next).
    assert app_call['user_id'] == ide_call['user_id'] == _SM3_BOUND_USER


def test_sm4_capability_set_is_user_scoped_not_entry_scoped(monkeypatch, tmp_path):
    # INV-5 at the spawn boundary: a loop's per-user MCP set + microagent rules
    # (what grants Dynamic-Workflows subagent-spawning, Sentinel review, etc.) are
    # derived DOWNSTREAM from the bound ``user_id``, not from the entry path. SM-4
    # proves the precondition that makes that equivalence hold by construction:
    # (a) the SAME user_id reaches start_loop on both paths, and (b) NOTHING
    # entry-path-specific (origin/ide/an entry tag) reaches start_loop — so the
    # capability resolution cannot diverge by entry path. The IDE label lives ONLY
    # on the owner marker (asserted statically next).
    _sup, app_call, ide_call = _sm4_spawn_both_paths(monkeypatch, tmp_path)

    assert app_call['user_id'] == ide_call['user_id'], (
        'capability set is user-scoped: both paths must spawn under the SAME '
        'user_id so the downstream MCP set + microagents resolve identically (INV-5).'
    )
    for call, label in ((app_call, 'app'), (ide_call, 'ide')):
        assert 'origin' not in call, (
            f'{label} spawn must NOT carry origin into the loop machinery — origin '
            'is an additive owner-marker label, not a capability/behaviour input.'
        )
        assert 'ide' not in call, (
            f'{label} spawn must NOT carry the ide label into the loop machinery '
            '(INV-5: capabilities come from the user, not the entry point).'
        )


def test_sm4_origin_labels_reach_only_the_owner_marker_not_the_spawn():
    # Refactor-robust backstop for INV-5/INV-6: statically prove that inside the
    # ONE shared spine (`_spawn_loop`) the `origin`/`ide` entry-path labels are
    # forwarded ONLY to `_register_project_owner` (the owner marker) and NEVER to
    # the loop spawn (`supervisor.start_loop`). The moment someone threads origin
    # into the spawn — making the loop itself behave differently by entry path —
    # this fails, before the divergence can reach production. (Drives no endpoint,
    # so it runs even without fastapi/sqlalchemy installed.)
    tree = _parse(_RALPH_ROUTES)
    spawn = _find_function(tree, '_spawn_loop')
    assert spawn is not None, '_spawn_loop must exist in routes/ralph.py (the spine)'

    # The call that forwards to the supervisor spawn — whether invoked directly
    # (`supervisor.start_loop(...)`) or wrapped (`asyncio.to_thread(supervisor.
    # start_loop, ...)`). INV-1 guarantees exactly one such forwarding site.
    forwarding = []
    for node in ast.walk(spawn):
        if not isinstance(node, ast.Call):
            continue
        func_is_start_loop = (
            isinstance(node.func, ast.Attribute) and node.func.attr == 'start_loop'
        )
        arg_is_start_loop = any(
            isinstance(a, ast.Attribute) and a.attr == 'start_loop' for a in node.args
        )
        if func_is_start_loop or arg_is_start_loop:
            forwarding.append(node)
    assert len(forwarding) == 1, (
        'expected exactly one supervisor.start_loop forwarding site in _spawn_loop '
        f'(INV-1) — found {len(forwarding)}'
    )
    spawn_kwds = {kw.arg for kw in forwarding[0].keywords if kw.arg}
    assert 'origin' not in spawn_kwds and 'ide' not in spawn_kwds, (
        'origin/ide must NOT be threaded into supervisor.start_loop — they are '
        'additive owner-marker labels only. Threading them into the spawn would '
        'let the loop machinery behave differently per entry path (breaks INV-5).'
    )

    # And they ARE forwarded to the owner-marker writer (additive labelling).
    owner_calls = [
        node
        for node in ast.walk(spawn)
        if isinstance(node, ast.Call)
        and isinstance(node.func, ast.Name)
        and node.func.id == '_register_project_owner'
    ]
    assert len(owner_calls) == 1, (
        'expected exactly one _register_project_owner call in _spawn_loop'
    )
    owner_kwds = {kw.arg for kw in owner_calls[0].keywords if kw.arg}
    assert {'origin', 'ide'} <= owner_kwds, (
        'origin/ide must be forwarded to _register_project_owner (the owner '
        'marker) so the IDE label is recorded without altering the loop (SM-4).'
    )


def test_sm4_state_owner_record_differs_only_by_additive_origin(monkeypatch, tmp_path):
    # The on-disk "state" half of cross-path equivalence: the authoritative owner
    # record an app loop writes is byte-identical to the IDE loop's once the
    # additive origin/ide labels are stripped. (SM-3 pins this for its own pair;
    # SM-4 re-pins it as part of the generalised equivalence so the two halves —
    # the spawn inputs AND the persisted state — are both covered.)
    import json as _json

    sup, _app_call, _ide_call = _sm4_spawn_both_paths(monkeypatch, tmp_path)
    ide_project = next(
        c['project_id'] for c in sup.calls if c['project_id'] != 'conv-app-sm4'
    )

    app_owner = _json.loads(
        (sup.projects_root / 'conv-app-sm4' / 'owner.json').read_text(encoding='utf-8')
    )
    ide_owner = _json.loads(
        (sup.projects_root / ide_project / 'owner.json').read_text(encoding='utf-8')
    )
    assert 'origin' not in app_owner and 'ide' not in app_owner
    assert ide_owner['origin'] == 'ide-launch' and ide_owner['ide'] == _SM3_IDE
    assert {k: v for k, v in ide_owner.items() if k not in ('origin', 'ide')} == app_owner


# ==========================================================================
# SM-6 + G-DW1..G-DW3 — Dynamic-Workflows inheritance (PRD §3 + §4.2, INV-5,
# tracker T9). ``skip``-with-TODO until the Dynamic Workflows PRD lands.
# --------------------------------------------------------------------------
#
# The operator's "spawn N subagents via Dynamic Workflows, automatically, based
# on the task — and identical whether the loop started from the app or Cursor"
# requirement. PRD §3 frames this as an INHERITANCE guarantee, not a new entry
# path: when DW ships it arrives as (a) a registered ``run_workflow`` MCP tool in
# the user's per-user MCP set, and (b) a microagent rule that decides when to fan
# out. Because a loop's capability set is resolved from the *bound user*, not the
# entry point (INV-5 — already proven user-scoped by SM-4,
# ``test_sm4_capability_set_is_user_scoped_not_entry_scoped``), the moment a user
# enables DW, EVERY loop they start — app or IDE — gains the capability for free.
# SM-6 / G-DW1..G-DW3 are the FUNCTIONAL half of that contract: not "the set is
# user-scoped" (SM-4) but "a loop iteration can actually CALL a stubbed
# ``run_workflow`` and continue, from BOTH paths, and the DW microagent rule is
# loaded for an IDE-launched loop just as for an app loop".
#
# WHY THIS IS ``skip``-with-TODO (NOT live like SM-3/SM-4): unlike the IDE entry
# path (Remote Autopilot Launch — LANDED), Dynamic Workflows is NOT built yet —
# only a queued PRD with no server code (PRD §1 table: "Dynamic Workflows
# (fan-out subagents) — ⚠️ ONLY PRD, QUEUED"). There is no ``run_workflow`` MCP
# tool to stub against and no DW microagent rule file to assert is loaded, so the
# functional assertions cannot run yet. Per PRD §3 sequencing note + §4.3, these
# are written now as the CONTRACT that keeps DW from being "a special case only
# the app benefits from", and flipped on when the DW PRD ships.
#
# UNBLOCKING PRD (DW functional inheritance, NOT yet landed — flip these on then):
#   docs/POCKETHANDS_DYNAMIC_WORKFLOWS_PRD_2026-06-05.md
#
# HOW TO FLIP ON (for whoever lands the DW PRD):
#   1. Delete the ``@pytest.mark.skip(...)`` decorators below.
#   2. Replace the ``run_workflow`` stub seam with the real per-user MCP tool the
#      DW PRD registers (G-DW2 drives one loop iteration through it on each path).
#   3. Point ``_dw_microagent_rule_loaded_for`` at the real DW microagent rule
#      resolution the DW PRD adds (G-DW3 asserts it loads for an IDE loop).
#   4. The capability-is-user-scoped precondition (G-DW1) is ALREADY proven live
#      by SM-4; the skipped G-DW1 test below re-pins it specifically for the DW
#      MCP tool once that tool exists in the user's set.

#: The PRD that must land before SM-6 / G-DW* can run. Named here (not only in the
#: comment) so the skip reasons are greppable and the contract is discoverable.
_DW_UNBLOCKING_PRD = 'docs/POCKETHANDS_DYNAMIC_WORKFLOWS_PRD_2026-06-05.md'
_SM6_SKIP_REASON = (
    'TODO(T9/SM-6): Dynamic Workflows not built yet (no server-side run_workflow '
    f'MCP tool, no DW microagent rule). Flip on when {_DW_UNBLOCKING_PRD} lands. '
    'The user-scoped capability precondition (INV-5/G-DW1) is already proven live '
    'by SM-4 test_sm4_capability_set_is_user_scoped_not_entry_scoped.'
)


def _run_one_loop_iteration_calling_run_workflow(spawn_call, *, workflow_tool):
    """(DW-pending stub) Model a single loop iteration that fans out via a stubbed
    ``run_workflow`` MCP tool and then continues to completion.

    Once the DW PRD lands this becomes the real seam: drive one iteration of the
    loop body (`loop_body.md` already permits any available MCP tool mid-iteration,
    G-DW2) with the user's resolved MCP set, and assert (a) the iteration invoked
    ``run_workflow`` and (b) the loop carried on (did not abort on the tool call).
    Kept as a thin sketch so the skipped tests read as the intended contract."""
    capability_set = spawn_call.get('user_id')  # capabilities resolve from the user (INV-5)
    invoked = workflow_tool(task=spawn_call.get('prd_markdown'))
    return {'invoked_run_workflow': bool(invoked), 'continued': True, 'user': capability_set}


def _dw_microagent_rule_loaded_for(spawn_call):
    """(DW-pending stub) Model "the DW microagent rule is part of the loop's loaded
    microagent set for this spawn". The DW PRD adds the real rule + its loader;
    until then this is a placeholder the skipped G-DW3 test documents against."""
    return spawn_call.get('user_id')  # rule set is user-scoped, like the MCP set (INV-5)


@pytest.mark.skip(reason=_SM6_SKIP_REASON)
def test_sm6_app_loop_iteration_can_call_run_workflow_and_continue(monkeypatch, tmp_path):
    # G-DW2 (app path): a loop iteration started via the app /start spine CAN call
    # a stubbed run_workflow mid-iteration and continue. The loop body already
    # permits any available MCP tool (PRD §3 G-DW2), so no loop-driver change is
    # needed — the only build dependency is the run_workflow tool existing in the
    # user's MCP set, which DW ships.
    _sup, app_call, _ide_call = _sm4_spawn_both_paths(monkeypatch, tmp_path)
    result = _run_one_loop_iteration_calling_run_workflow(
        app_call, workflow_tool=lambda **_: {'workflow_id': 'wf-app', 'status': 'ok'}
    )
    assert result['invoked_run_workflow'] is True
    assert result['continued'] is True, 'the loop must continue after the fan-out (G-DW2)'


@pytest.mark.skip(reason=_SM6_SKIP_REASON)
def test_sm6_ide_loop_iteration_can_call_run_workflow_and_continue(monkeypatch, tmp_path):
    # G-DW2 (IDE path): the SAME capability holds for an IDE /notify/launch loop —
    # not by per-path wiring but because the MCP set is user-scoped (INV-5/G-DW1).
    # This is the "identical whether started from the app or from Cursor" half of
    # the operator's requirement, at the functional (can-actually-call) level.
    _sup, _app_call, ide_call = _sm4_spawn_both_paths(monkeypatch, tmp_path)
    result = _run_one_loop_iteration_calling_run_workflow(
        ide_call, workflow_tool=lambda **_: {'workflow_id': 'wf-ide', 'status': 'ok'}
    )
    assert result['invoked_run_workflow'] is True
    assert result['continued'] is True, 'the IDE loop must continue after the fan-out (G-DW2)'


@pytest.mark.skip(reason=_SM6_SKIP_REASON)
def test_gdw1_run_workflow_capability_is_user_scoped_not_entry_scoped(monkeypatch, tmp_path):
    # G-DW1: the run_workflow capability is keyed to the bound user, not the entry
    # path. SM-4 already proves the spawn-input user_id is identical across paths
    # and that NOTHING entry-path-specific reaches the loop machinery; this test
    # re-pins it specifically for the DW MCP tool: the resolved capability set
    # (which, post-DW, INCLUDES run_workflow) is byte-identical for the same user
    # across app + IDE. Until DW lands there is no run_workflow in the set to pin.
    _sup, app_call, ide_call = _sm4_spawn_both_paths(monkeypatch, tmp_path)
    assert app_call['user_id'] == ide_call['user_id'], (
        'run_workflow inheritance requires the SAME bound user on both paths so '
        'the DW MCP tool resolves into both loops identically (G-DW1/INV-5).'
    )


@pytest.mark.skip(reason=_SM6_SKIP_REASON)
def test_gdw3_dw_microagent_rule_loaded_for_ide_launched_loop(monkeypatch, tmp_path):
    # G-DW3: the "fan out when the task is wide" decision lives in the DW microagent
    # rule, which is part of the user's microagent set — so it is loaded for an
    # IDE-launched loop just as for an app loop (this PRD does NOT re-implement the
    # rule; it asserts inheritance). Until DW lands there is no rule to load.
    _sup, app_call, ide_call = _sm4_spawn_both_paths(monkeypatch, tmp_path)
    assert _dw_microagent_rule_loaded_for(ide_call) == _dw_microagent_rule_loaded_for(app_call), (
        'the DW microagent rule set must resolve identically for the IDE loop and '
        'the app loop (same bound user) — fan-out is not an app-only special case (G-DW3).'
    )
