"""Unit tests for ``sentinel_proxy.main``.

Covers the T-AP2-RC3a-sentinel-proxy tracker exit criteria (a)-(f):

    (a) inbound rewrite  — projectIdOrName / name / projectId get the
        ``${user_safe_id}/`` prefix before forwarding.
    (b) outbound demangle — response project fields (including project fields
        inside an mcpo ``content[].text`` JSON string) are stripped back to
        the unprefixed value.
    (c) idempotency       — an already-prefixed value is NOT double-prefixed.
    (d) X-User-Id missing — 401 explicit refusal on every route.
    (e) adversarial user_safe_id (`.`, `..`, `/`, `\\`, empty, len>32) — 400.
    (f) two-user routing  — the same project name from `joseph-lewis` and
        `brother` rewrites to two distinct prefixed names.

The upstream ``oh-mcp-sentinel`` HTTP container is mocked via a deterministic
``FakeForwarder`` — no real network I/O.
"""
from __future__ import annotations

import collections
import json
from typing import Any

import pytest
from fastapi.testclient import TestClient

from sentinel_proxy import main as sp
from sentinel_proxy.main import (
    PROJECT_KEY_NAMES,
    SENTINEL_TOOL_NAMES,
    _add_prefix,
    _demangle,
    _demangle_text,
    _strip_prefix,
    create_app,
    rewrite_mcp_request,
    rewrite_tool_arguments,
)


# ---------------------------------------------------------------------------
# Fakes
# ---------------------------------------------------------------------------

class FakeForwarder:
    """In-memory ``Forwarder`` — records every forwarded (path, body) pair and
    returns queued responses (falling back to a benign empty envelope)."""

    def __init__(self) -> None:
        self.calls: list[tuple[str, dict[str, Any]]] = []
        self._responses: collections.deque[Any] = collections.deque()

    def queue(self, response: Any) -> None:
        self._responses.append(response)

    async def forward(self, path: str, body: dict[str, Any]) -> Any:
        self.calls.append((path, body))
        if self._responses:
            return self._responses.popleft()
        return {"jsonrpc": "2.0", "id": 1, "result": {"content": []}}

    @property
    def last_body(self) -> dict[str, Any]:
        return self.calls[-1][1]

    @property
    def last_path(self) -> str:
        return self.calls[-1][0]


def make_client(forwarder: FakeForwarder | None = None) -> tuple[TestClient, FakeForwarder]:
    fwd = forwarder or FakeForwarder()
    return TestClient(create_app(forwarder=fwd)), fwd


# Adversarial user_safe_id values — tracker exit criterion (e).
ADVERSARIAL_IDS = [".", "..", "a/b", "a\\b", "", "x" * 33]


# ---------------------------------------------------------------------------
# Pure-function tests — rewrite / demangle / idempotency
# ---------------------------------------------------------------------------

def test_add_prefix_prepends_when_absent():
    assert _add_prefix("OpenHandApp", "joseph-lewis/") == "joseph-lewis/OpenHandApp"


def test_add_prefix_idempotent_when_present():
    # Criterion (c): already-prefixed value is left untouched.
    assert _add_prefix("joseph-lewis/OpenHandApp", "joseph-lewis/") == "joseph-lewis/OpenHandApp"


def test_add_prefix_passes_non_strings_through():
    assert _add_prefix(42, "joseph-lewis/") == 42
    assert _add_prefix(None, "joseph-lewis/") is None


def test_strip_prefix_removes_when_present():
    assert _strip_prefix("joseph-lewis/OpenHandApp", "joseph-lewis/") == "OpenHandApp"


def test_strip_prefix_noop_when_absent():
    # An unprefixed / cross-user name is never mangled.
    assert _strip_prefix("OpenHandApp", "joseph-lewis/") == "OpenHandApp"
    assert _strip_prefix("brother/Other", "joseph-lewis/") == "brother/Other"


def test_rewrite_mcp_request_rewrites_only_arguments_not_tool_name():
    # CRITICAL: params.name is the TOOL name on a tools/call envelope and must
    # NOT be prefixed; only params.arguments project fields get rewritten.
    payload = {
        "jsonrpc": "2.0",
        "id": 7,
        "method": "tools/call",
        "params": {
            "name": "sentinel_list_runs",
            "arguments": {"projectIdOrName": "OpenHandApp", "limit": 5},
        },
    }
    out = rewrite_mcp_request(payload, "joseph-lewis/")
    assert out["params"]["name"] == "sentinel_list_runs"  # untouched
    assert out["params"]["arguments"]["projectIdOrName"] == "joseph-lewis/OpenHandApp"
    assert out["params"]["arguments"]["limit"] == 5
    # input not mutated
    assert payload["params"]["arguments"]["projectIdOrName"] == "OpenHandApp"


def test_rewrite_mcp_request_noop_without_arguments():
    payload = {"jsonrpc": "2.0", "id": 1, "method": "tools/list"}
    assert rewrite_mcp_request(payload, "joseph-lewis/") == payload


def test_rewrite_tool_arguments_covers_all_project_keys():
    args = {"projectIdOrName": "A", "name": "B", "projectId": "C", "other": "D"}
    out = rewrite_tool_arguments(args, "joseph-lewis/")
    assert out["projectIdOrName"] == "joseph-lewis/A"
    assert out["name"] == "joseph-lewis/B"
    assert out["projectId"] == "joseph-lewis/C"
    assert out["other"] == "D"  # non-project field untouched


def test_rewrite_recurses_into_nested_structures():
    args = {"runs": [{"projectIdOrName": "X"}, {"projectIdOrName": "Y"}]}
    out = rewrite_tool_arguments(args, "joseph-lewis/")
    assert [r["projectIdOrName"] for r in out["runs"]] == [
        "joseph-lewis/X", "joseph-lewis/Y",
    ]


def test_demangle_strips_prefix_from_nested_fields():
    obj = {"result": {"runs": [{"name": "joseph-lewis/OpenHandApp", "runId": "r1"}]}}
    out = _demangle(obj, "joseph-lewis/")
    assert out["result"]["runs"][0]["name"] == "OpenHandApp"
    assert out["result"]["runs"][0]["runId"] == "r1"


def test_demangle_text_unwraps_and_demangles_embedded_json():
    inner = json.dumps({"projectIdOrName": "joseph-lewis/OpenHandApp", "count": 3})
    out = _demangle_text(inner, "joseph-lewis/")
    assert json.loads(out) == {"projectIdOrName": "OpenHandApp", "count": 3}


def test_demangle_text_leaves_plain_text_untouched():
    assert _demangle_text("just a message", "joseph-lewis/") == "just a message"


# ---------------------------------------------------------------------------
# (a) inbound rewrite — via /mcp and a per-tool route
# ---------------------------------------------------------------------------

def test_a_inbound_rewrite_via_mcp_route():
    client, fwd = make_client()
    body = {
        "jsonrpc": "2.0",
        "id": 1,
        "method": "tools/call",
        "params": {
            "name": "sentinel_ensure_project",
            "arguments": {"name": "OpenHandApp", "projectId": "p1"},
        },
    }
    resp = client.post("/mcp", json=body, headers={"X-User-Id": "joseph-lewis"})
    assert resp.status_code == 200
    fwd_args = fwd.last_body["params"]["arguments"]
    assert fwd_args["name"] == "joseph-lewis/OpenHandApp"
    assert fwd_args["projectId"] == "joseph-lewis/p1"
    assert fwd.last_path == "/mcp"


def test_a_inbound_rewrite_via_per_tool_route():
    client, fwd = make_client()
    resp = client.post(
        "/sentinel_list_runs",
        json={"projectIdOrName": "OpenHandApp"},
        headers={"X-User-Id": "joseph-lewis"},
    )
    assert resp.status_code == 200
    assert fwd.last_path == "/sentinel_list_runs"
    assert fwd.last_body["projectIdOrName"] == "joseph-lewis/OpenHandApp"


# ---------------------------------------------------------------------------
# (b) outbound demangle
# ---------------------------------------------------------------------------

def test_b_outbound_demangle_top_level_fields():
    fwd = FakeForwarder()
    fwd.queue({"projectIdOrName": "joseph-lewis/OpenHandApp", "runs": 4})
    client, _ = make_client(fwd)
    resp = client.post(
        "/sentinel_list_runs",
        json={"projectIdOrName": "OpenHandApp"},
        headers={"X-User-Id": "joseph-lewis"},
    )
    assert resp.status_code == 200
    assert resp.json() == {"projectIdOrName": "OpenHandApp", "runs": 4}


def test_b_outbound_demangle_inside_mcpo_content_text():
    # mcpo wraps the tool result as result.content[].text — a JSON string.
    inner = json.dumps({"name": "joseph-lewis/OpenHandApp", "runId": "abc"})
    fwd = FakeForwarder()
    fwd.queue({
        "jsonrpc": "2.0",
        "id": 1,
        "result": {"content": [{"type": "text", "text": inner}]},
    })
    client, _ = make_client(fwd)
    resp = client.post(
        "/mcp",
        json={"jsonrpc": "2.0", "id": 1, "method": "tools/call",
              "params": {"name": "sentinel_get_run", "arguments": {}}},
        headers={"X-User-Id": "joseph-lewis"},
    )
    assert resp.status_code == 200
    text = resp.json()["result"]["content"][0]["text"]
    assert json.loads(text) == {"name": "OpenHandApp", "runId": "abc"}


# ---------------------------------------------------------------------------
# (c) idempotency — already-prefixed value is not double-prefixed
# ---------------------------------------------------------------------------

def test_c_idempotency_via_per_tool_route():
    client, fwd = make_client()
    resp = client.post(
        "/sentinel_list_runs",
        json={"projectIdOrName": "joseph-lewis/OpenHandApp"},
        headers={"X-User-Id": "joseph-lewis"},
    )
    assert resp.status_code == 200
    # Not "joseph-lewis/joseph-lewis/OpenHandApp".
    assert fwd.last_body["projectIdOrName"] == "joseph-lewis/OpenHandApp"


def test_c_idempotency_roundtrip_rewrite_then_demangle():
    args = {"projectIdOrName": "OpenHandApp"}
    once = rewrite_tool_arguments(args, "joseph-lewis/")
    twice = rewrite_tool_arguments(once, "joseph-lewis/")
    assert once == twice == {"projectIdOrName": "joseph-lewis/OpenHandApp"}
    assert _demangle(twice, "joseph-lewis/") == {"projectIdOrName": "OpenHandApp"}


# ---------------------------------------------------------------------------
# (d) X-User-Id missing → 401 on every route
# ---------------------------------------------------------------------------

def test_d_missing_header_401_on_mcp():
    client, _ = make_client()
    resp = client.post("/mcp", json={"jsonrpc": "2.0", "id": 1, "method": "tools/list"})
    assert resp.status_code == 401


@pytest.mark.parametrize("tool_name", SENTINEL_TOOL_NAMES)
def test_d_missing_header_401_on_every_tool_route(tool_name):
    client, _ = make_client()
    resp = client.post(f"/{tool_name}", json={})
    assert resp.status_code == 401


# ---------------------------------------------------------------------------
# (e) adversarial user_safe_id → 400 on every route
# ---------------------------------------------------------------------------

@pytest.mark.parametrize("bad_id", ADVERSARIAL_IDS)
def test_e_adversarial_id_400_on_mcp(bad_id):
    client, _ = make_client()
    resp = client.post(
        "/mcp",
        json={"jsonrpc": "2.0", "id": 1, "method": "tools/list"},
        headers={"X-User-Id": bad_id},
    )
    assert resp.status_code == 400


@pytest.mark.parametrize("bad_id", ADVERSARIAL_IDS)
def test_e_adversarial_id_400_on_tool_route(bad_id):
    client, _ = make_client()
    resp = client.post("/sentinel_list_runs", json={}, headers={"X-User-Id": bad_id})
    assert resp.status_code == 400


def test_e_adversarial_id_never_reaches_forwarder():
    client, fwd = make_client()
    for bad_id in ADVERSARIAL_IDS:
        client.post("/sentinel_list_runs", json={}, headers={"X-User-Id": bad_id})
    assert fwd.calls == []  # rejected before any forwarding


# ---------------------------------------------------------------------------
# (f) two-user routing — same project name → two distinct prefixed names
# ---------------------------------------------------------------------------

def test_f_two_user_routing_distinct_prefixes():
    client, fwd = make_client()
    client.post(
        "/sentinel_list_runs",
        json={"projectIdOrName": "OpenHandApp"},
        headers={"X-User-Id": "joseph-lewis"},
    )
    client.post(
        "/sentinel_list_runs",
        json={"projectIdOrName": "OpenHandApp"},
        headers={"X-User-Id": "brother"},
    )
    sent = [body["projectIdOrName"] for _, body in fwd.calls]
    assert sent == ["joseph-lewis/OpenHandApp", "brother/OpenHandApp"]
    assert sent[0] != sent[1]


def test_f_two_user_routing_via_mcp_route():
    client, fwd = make_client()
    for uid in ("joseph-lewis", "brother"):
        client.post(
            "/mcp",
            json={"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                  "params": {"name": "sentinel_list_runs",
                             "arguments": {"projectIdOrName": "OpenHandApp"}}},
            headers={"X-User-Id": uid},
        )
    sent = [b["params"]["arguments"]["projectIdOrName"] for _, b in fwd.calls]
    assert sent == ["joseph-lewis/OpenHandApp", "brother/OpenHandApp"]


# ---------------------------------------------------------------------------
# Additional coverage — health, route enumeration, bad-body, stateless design
# ---------------------------------------------------------------------------

def test_health_needs_no_auth():
    client, _ = make_client()
    resp = client.get("/health")
    assert resp.status_code == 200
    assert resp.json() == {"status": "ok"}


@pytest.mark.parametrize("tool_name", SENTINEL_TOOL_NAMES)
def test_every_tool_route_exists_and_returns_200(tool_name):
    client, _ = make_client()
    resp = client.post(f"/{tool_name}", json={}, headers={"X-User-Id": "joseph-lewis"})
    assert resp.status_code == 200


def test_tool_route_rejects_non_object_body_422():
    client, _ = make_client()
    resp = client.post(
        "/sentinel_list_runs", json=[1, 2, 3], headers={"X-User-Id": "joseph-lewis"},
    )
    assert resp.status_code == 422


def test_openapi_doc_enumerates_every_tool_route():
    client, _ = make_client()
    paths = client.get("/openapi.json").json()["paths"]
    for tool_name in SENTINEL_TOOL_NAMES:
        assert f"/{tool_name}" in paths
    assert "/mcp" in paths and "/health" in paths


def test_project_key_names_are_the_documented_set():
    # Guards the PRD §4.3 + oracle-authorized contract from silent drift.
    assert set(PROJECT_KEY_NAMES) == {"projectIdOrName", "name", "projectId"}


def test_stateless_no_session_artifacts():
    # Per the oracle authorization the proxy is STATELESS — no SessionManager,
    # no reaper, no .sessions.json. Assert none of those leaked in.
    assert not hasattr(sp, "SessionManager")
    assert not hasattr(sp, "_SESSIONS_FILE_NAME")
