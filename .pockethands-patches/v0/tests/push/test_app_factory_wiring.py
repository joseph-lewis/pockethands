"""App-factory wiring tests for the live ``app_server`` FCM push subsystem.

PRD: ``.ralph/prd.md`` §Phase 6 / §2.2 / §2.4. The live server module
``openhands/app_server/app.py`` does two Phase-6 things:

1. Mounts the device-token router (``app.include_router(push_router)`` at
   ~L288), so ``POST /api/v1/push/device-tokens`` + ``/device-tokens/test``
   are served on the LIVE ``app_server`` app — NOT the deprecated
   ``server/app.py`` shim.
2. Appends ``_push_dispatcher_lifespan`` (~L141-193) which, gated on
   ``POCKETHANDS_FCM_ENABLED`` (default ON), builds the process-wide
   :class:`PushDispatcher` (FCM client from
   ``FIREBASE_SERVICE_ACCOUNT_JSON_PATH``, SQLite store from
   ``POCKETHANDS_FCM_DB_PATH``), wires the already-mounted router to it via
   :func:`configure_push_router`, then calls ``hooks.configure_hooks`` +
   ``hooks.register(app)``. The whole build is wrapped so a missing/invalid
   service-account JSON degrades to a logged no-op and NEVER crashes boot
   (§2.4).

The full ``openhands.app_server.app`` module pulls the entire OpenHands
package (mcp_server, tavily proxy, v1_router, …) so it only imports inside
the rebuilt container. This file therefore:

- runs a faithful, deterministic re-creation of the lifespan's build
  sequence using the SAME real push-module functions in the SAME order
  (FCM client mocked), which executes on any host that has fastapi +
  sqlalchemy; and
- adds one ``importorskip``-guarded test that asserts ``push_router`` is
  mounted on the *real* ``app_server`` ``app`` when that module is
  importable (the in-container run / Gate-6 acceptance).

Reuses the sibling ``tests/push/`` suite unchanged — the conftest already
prepends the v0 overlay root to ``sys.path`` and stubs ``user_auth``.
"""
from __future__ import annotations

import asyncio
import json

import pytest

# Same guard the rest of tests/push/ uses: the push modules import sqlalchemy
# (dispatcher/models) and fastapi (routes); skip cleanly on a host without them
# (the real gate runs in the rebuilt container).
pytest.importorskip("sqlalchemy")
pytest.importorskip("fastapi")

from fastapi import FastAPI  # noqa: E402

from openhands.server.push import config as push_config_mod  # noqa: E402
from openhands.server.push import hooks as hooks_mod  # noqa: E402
from openhands.server.push import models as models_mod  # noqa: E402
from openhands.server.push import routes as routes_mod  # noqa: E402
from openhands.server.push.dispatcher import PushDispatcher  # noqa: E402
from openhands.server.push.notify_routes import notify_router  # noqa: E402
from openhands.server.push.routes import push_router  # noqa: E402


# The two endpoints Phase 6 mounts on the live app_server app.
_DEVICE_TOKENS_PATH = "/api/v1/push/device-tokens"
_DEVICE_TOKENS_TEST_PATH = "/api/v1/push/device-tokens/test"

# GOCODE_NOTIFY_ENHANCEMENT §3.3 / T-S5: the Notify settings-sync endpoints
# (added to the already-mounted ``notify_router``) the app factory must serve.
_NOTIFY_SETTINGS_PATH = "/api/v1/notify/settings"
_NOTIFY_PROJECTS_PATH = "/api/v1/notify/settings/projects"
_NOTIFY_PROJECT_KEY_PATH = "/api/v1/notify/settings/projects/{repo_key}"
_NOTIFY_KEYS_KEY_PATH = "/api/v1/notify/keys/{key_id}"

# Surfaces hooks.register() may bind to (see push/hooks.py register()).
_KNOWN_SURFACES = {
    "openhands.app_server.event_callback",
    "openhands.events.stream.EventStream",
    "openhands.sdk.conversation",
    "manual",
}


# --------------------------------------------------------------------------
# Fakes
# --------------------------------------------------------------------------


class _RecordingFCMClient:
    """Stand-in for fcm_client.FCMClient — records sends, never touches FCM."""

    def __init__(self) -> None:
        self.sent: list[dict] = []

    async def send(self, message: dict) -> None:
        self.sent.append(message)


# --------------------------------------------------------------------------
# Module-global isolation
# --------------------------------------------------------------------------


@pytest.fixture(autouse=True)
def _preserve_module_globals():
    """Save/restore the push module globals this wiring mutates.

    ``hooks.configure_hooks``/``register`` and ``configure_push_router`` write
    process-wide module state; restoring it keeps these tests from leaking into
    the rest of the (single-process) tests/push/ suite.
    """
    saved = {
        (hooks_mod, "_dispatcher"): getattr(hooks_mod, "_dispatcher", None),
        (hooks_mod, "_registered_via"): getattr(hooks_mod, "_registered_via", None),
        (routes_mod, "_session_factory"): getattr(routes_mod, "_session_factory", None),
        (routes_mod, "_dispatcher"): getattr(routes_mod, "_dispatcher", None),
    }
    try:
        yield
    finally:
        for (mod, attr), value in saved.items():
            setattr(mod, attr, value)


# --------------------------------------------------------------------------
# Faithful re-creation of app_server/app.py::_push_dispatcher_lifespan
# --------------------------------------------------------------------------


def _build_push_subsystem(
    app: FastAPI,
    *,
    db_path: str,
    service_account_path: str | None,
    fcm_client_factory=None,
) -> dict:
    """Mirror the build body of ``_push_dispatcher_lifespan`` (app.py L143-184).

    Same calls, same order, same degrade-on-invalid-JSON branch — but with the
    FCM client injected (mocked) instead of a real :class:`FCMClient`, and a
    test-supplied db/service-account path instead of the env vars. Returns the
    built dispatcher + the surface ``hooks.register`` bound to.
    """
    try:
        push_config = push_config_mod.get_push_config(
            db_path=db_path, service_account_path=service_account_path
        )
    except push_config_mod.ServiceAccountConfigError:
        # Env var set but JSON unreadable/invalid: degrade to no-op (PRD §2.4).
        push_config = push_config_mod.get_push_config(
            db_path=db_path, service_account_path=""
        )

    engine = models_mod.make_engine(str(push_config.db_path))
    models_mod.init_db(engine)
    session_factory = models_mod.make_session_factory(engine)

    fcm_client = None
    if push_config.fcm_enabled and push_config.service_account is not None:
        factory = fcm_client_factory or (lambda _sa: _RecordingFCMClient())
        fcm_client = factory(push_config.service_account)

    dispatcher = PushDispatcher(
        config=push_config,
        fcm_client=fcm_client,
        session_factory=session_factory,
    )
    routes_mod.configure_push_router(
        session_factory=session_factory, dispatcher=dispatcher
    )
    hooks_mod.configure_hooks(dispatcher)
    registered_via = hooks_mod.register(app)
    return {
        "config": push_config,
        "dispatcher": dispatcher,
        "session_factory": session_factory,
        "registered_via": registered_via,
        "fcm_client": fcm_client,
    }


def _write_service_account(path) -> str:
    """Write a minimally-valid Firebase service-account JSON; return its path."""
    path.write_text(
        json.dumps(
            {
                "project_id": "pockethands-test",
                "private_key": "-----BEGIN PRIVATE KEY-----\\nFAKE\\n-----END PRIVATE KEY-----\\n",
                "client_email": "svc@pockethands-test.iam.gserviceaccount.com",
            }
        ),
        encoding="utf-8",
    )
    return str(path)


# --------------------------------------------------------------------------
# 1. push_router is mounted on the live app_server app
# --------------------------------------------------------------------------


def test_push_router_include_mounts_device_token_endpoints():
    """The exact include app.py does (``app.include_router(push_router)``) mounts
    both Phase-6 device-token endpoints under ``/api/v1/push``."""
    app = FastAPI()
    app.include_router(push_router)

    paths = {route.path for route in app.routes if hasattr(route, "path")}
    assert _DEVICE_TOKENS_PATH in paths
    assert _DEVICE_TOKENS_TEST_PATH in paths


def test_push_router_prefix_is_api_v1_push():
    """Guards against a prefix regression (the symbol is the prefixed router)."""
    assert push_router.prefix == "/api/v1/push"


def test_live_app_server_app_mounts_push_router():
    """Faithful in-container check: the REAL app_server app serves the endpoints.

    Skips on a host that can't import the full OpenHands package; runs in the
    rebuilt container (Gate-6 acceptance)."""
    app_module = pytest.importorskip("openhands.app_server.app")
    app = app_module.app
    paths = {route.path for route in app.routes if hasattr(route, "path")}
    assert _DEVICE_TOKENS_PATH in paths
    assert _DEVICE_TOKENS_TEST_PATH in paths


# --------------------------------------------------------------------------
# 2. the lifespan builds a dispatcher + registers the hook (FCM mocked)
# --------------------------------------------------------------------------


def test_lifespan_build_creates_dispatcher_and_registers_hook(tmp_path):
    app = FastAPI()
    sa_path = _write_service_account(tmp_path / "sa.json")
    db_path = str(tmp_path / "push.db")

    built = _build_push_subsystem(
        app, db_path=db_path, service_account_path=sa_path
    )

    # A dispatcher was built and, because a (mock) FCM client + valid SA are
    # present, it is live (fcm_enabled True).
    assert isinstance(built["dispatcher"], PushDispatcher)
    assert built["dispatcher"].fcm_enabled is True

    # The state-change hook is registered against some real surface.
    assert hooks_mod.is_registered() is True
    assert built["registered_via"] in _KNOWN_SURFACES
    assert hooks_mod.registered_via() == built["registered_via"]

    # The router is wired to the same store + dispatcher (so /device-tokens
    # no longer 503s once mounted).
    assert routes_mod._dispatcher is built["dispatcher"]
    assert routes_mod._session_factory is built["session_factory"]


def test_lifespan_dispatcher_routes_sends_through_mocked_fcm(tmp_path):
    """FCM mocked: a fired event reaches the injected client (no network)."""
    app = FastAPI()
    sa_path = _write_service_account(tmp_path / "sa.json")
    db_path = str(tmp_path / "push.db")
    recorder = _RecordingFCMClient()

    built = _build_push_subsystem(
        app,
        db_path=db_path,
        service_account_path=sa_path,
        fcm_client_factory=lambda _sa: recorder,
    )

    # No device tokens registered → only the conversation-topic leg fires (=1).
    successes = asyncio.run(
        built["dispatcher"].send_for_event(
            user_id="github:42",
            conversation_id="550e8400-e29b-41d4-a716-446655440000",
            kind="finished",
            title="Agent finished",
        )
    )
    assert successes == 1
    assert len(recorder.sent) == 1
    assert recorder.sent[0]["data"]["kind"] == "finished"


# --------------------------------------------------------------------------
# 3. missing / invalid service-account JSON → app still boots, dispatcher no-op
# --------------------------------------------------------------------------


def test_missing_service_account_json_boots_with_noop_dispatcher(tmp_path):
    """No service-account path set → build completes, dispatcher is a no-op."""
    app = FastAPI()
    db_path = str(tmp_path / "push.db")

    # service_account_path="" mirrors "env var unset" → no exception, no FCM.
    built = _build_push_subsystem(
        app, db_path=db_path, service_account_path=""
    )

    assert built["config"].fcm_enabled is False
    assert built["dispatcher"].fcm_enabled is False
    # The hook + router still wire up so the rest of the subsystem is live.
    assert hooks_mod.is_registered() is True
    assert routes_mod._session_factory is built["session_factory"]


def test_noop_dispatcher_send_returns_zero(tmp_path):
    """A no-op dispatcher swallows sends and returns 0 (never raises)."""
    app = FastAPI()
    db_path = str(tmp_path / "push.db")
    built = _build_push_subsystem(app, db_path=db_path, service_account_path="")

    sent = asyncio.run(
        built["dispatcher"].send_for_event(
            user_id="github:42",
            conversation_id="550e8400-e29b-41d4-a716-446655440000",
            kind="finished",
        )
    )
    assert sent == 0


def test_invalid_service_account_json_degrades_does_not_crash(tmp_path):
    """A present-but-broken JSON file degrades to no-op instead of crashing boot.

    Mirrors app.py's ``except ServiceAccountConfigError`` branch (L146-154)."""
    app = FastAPI()
    bad = tmp_path / "bad.json"
    bad.write_text("{ this is not valid json", encoding="utf-8")
    db_path = str(tmp_path / "push.db")

    # _build_push_subsystem catches ServiceAccountConfigError and retries with
    # an empty path, exactly like the lifespan — so this must NOT raise.
    built = _build_push_subsystem(
        app, db_path=db_path, service_account_path=str(bad)
    )

    assert built["config"].fcm_enabled is False
    assert built["dispatcher"].fcm_enabled is False


# --------------------------------------------------------------------------
# 4. GOCODE_NOTIFY_ENHANCEMENT T-S5 — Notify settings-sync routes are
#    reachable on the app factory.
#
#    ``notify_router`` itself was already mounted on the live ``app_server``
#    app (``app.include_router(notify_router)``) when the base gocode-notify
#    pairing/send endpoints landed. T-S4 added the §3.3 settings-sync
#    endpoints to that SAME router, so the include the app factory already
#    performs serves them too. These tests pin that contract: the new
#    settings/projects/keys-rename paths must appear on the real app factory,
#    not just on an ad-hoc TestClient app.
# --------------------------------------------------------------------------


def _route_methods_by_path(app) -> dict:
    """Map each mounted route path → the set of HTTP methods it serves."""
    by_path: dict = {}
    for route in app.routes:
        path = getattr(route, "path", None)
        if path is None:
            continue
        by_path.setdefault(path, set()).update(getattr(route, "methods", set()) or set())
    return by_path


def test_notify_router_prefix_is_api_v1_notify():
    """Guards against a prefix regression on the settings-bearing router."""
    assert notify_router.prefix == "/api/v1/notify"


def test_notify_router_include_mounts_settings_endpoints():
    """The exact include the app factory does (``include_router(notify_router)``)
    mounts every §3.3 settings-sync path with its expected methods."""
    app = FastAPI()
    app.include_router(notify_router)

    by_path = _route_methods_by_path(app)

    # GET + PUT on the global settings blob.
    assert {"GET", "PUT"} <= by_path.get(_NOTIFY_SETTINGS_PATH, set())
    # GET the per-project override list.
    assert "GET" in by_path.get(_NOTIFY_PROJECTS_PATH, set())
    # PUT + DELETE a single per-project override.
    assert {"PUT", "DELETE"} <= by_path.get(_NOTIFY_PROJECT_KEY_PATH, set())
    # PATCH renames a connected machine's label.
    assert "PATCH" in by_path.get(_NOTIFY_KEYS_KEY_PATH, set())


def test_live_app_server_app_mounts_notify_settings_routes():
    """Faithful in-container check: the REAL app_server app serves the new
    Notify settings-sync endpoints (T-S5 acceptance).

    Skips on a host that can't import the full OpenHands package; runs in the
    rebuilt container."""
    app_module = pytest.importorskip("openhands.app_server.app")
    app = app_module.app
    by_path = _route_methods_by_path(app)

    assert {"GET", "PUT"} <= by_path.get(_NOTIFY_SETTINGS_PATH, set())
    assert "GET" in by_path.get(_NOTIFY_PROJECTS_PATH, set())
    assert {"PUT", "DELETE"} <= by_path.get(_NOTIFY_PROJECT_KEY_PATH, set())
    assert "PATCH" in by_path.get(_NOTIFY_KEYS_KEY_PATH, set())
