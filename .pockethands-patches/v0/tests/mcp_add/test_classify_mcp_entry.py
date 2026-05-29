"""Truth-table tests for the server-side §4.2 classifier (tracker T3).

`classify_mcp_entry` is the Python mirror of the Dart `classifyMcpEntry`
(pockethands/test/mcp_classify_test.dart). This file pins the SAME PRD §10.2
truth table on the Python side so the two implementations can never drift:

    "remote ok, stdio-local blocked, uvx-package allowed, localhost blocked,
     Windows path blocked"

plus the denylist + conservative-default + degenerate-shape branches.

Pure logic — no FastAPI, no network — so it runs anywhere pytest does, even
where the web stack isn't installed (see test_validate_router.py for the
endpoint-level 422 test that requires FastAPI).
"""
from __future__ import annotations

from openhands.server.agent_config_import.core import (
    _is_non_portable_mcp,
    classify_mcp_entry,
)


# ─── §4.2 truth table (mirrors the Dart truth table) ───────────────────────────

def test_remote_url_entry_is_portable() -> None:
    r = classify_mcp_entry(
        {
            "url": "https://mcp.example.com/shttp",
            "headers": {"Authorization": "Bearer xyz"},
        }
    )
    assert r["transport"] == "remote"
    assert r["portable"] is True
    assert r["reason"] is None


def test_stdio_absolute_host_path_is_blocked() -> None:
    r = classify_mcp_entry({"command": "/Users/joe/bin/my-mcp", "args": []})
    assert r["transport"] == "stdio"
    assert r["portable"] is False
    assert r["reason"]


def test_uvx_self_contained_package_is_allowed() -> None:
    r = classify_mcp_entry(
        {"command": "uvx", "args": ["mcp-server-fetch"], "env": {}}
    )
    assert r["transport"] == "stdio"
    assert r["portable"] is True
    assert r["reason"] is None


def test_stdio_referencing_localhost_is_blocked() -> None:
    r = classify_mcp_entry(
        {"command": "uvx", "args": ["mcp-proxy", "--url", "http://localhost:8080"]}
    )
    assert r["transport"] == "stdio"
    assert r["portable"] is False
    assert "localhost" in r["reason"]


def test_stdio_referencing_127_in_env_is_blocked() -> None:
    r = classify_mcp_entry(
        {
            "command": "uvx",
            "args": ["mcp-server-fetch"],
            "env": {"BASE_URL": "http://127.0.0.1:9000"},
        }
    )
    assert r["portable"] is False
    assert r["reason"]


def test_windows_backslash_host_path_is_blocked() -> None:
    r = classify_mcp_entry({"command": r"C:\tools\mcp.exe"})
    assert r["transport"] == "stdio"
    assert r["portable"] is False
    assert r["reason"]


def test_windows_forward_slash_host_path_is_blocked() -> None:
    r = classify_mcp_entry({"command": "C:/tools/mcp.exe"})
    assert r["portable"] is False


# ─── denylist + conservative default ───────────────────────────────────────────

def test_npx_playwright_mcp_is_blocked() -> None:
    r = classify_mcp_entry({"command": "npx", "args": ["@playwright/mcp"]})
    assert r["transport"] == "stdio"
    assert r["portable"] is False
    assert r["reason"]


def test_marionette_mcp_command_is_blocked() -> None:
    r = classify_mcp_entry({"command": "marionette_mcp"})
    assert r["portable"] is False


def test_dart_run_launcher_is_blocked() -> None:
    r = classify_mcp_entry({"command": "dart", "args": ["run", "some_mcp"]})
    assert r["portable"] is False


def test_host_path_arg_with_portable_runner_is_still_blocked() -> None:
    r = classify_mcp_entry(
        {"command": "npx", "args": ["/Users/joe/local-server.js"]}
    )
    assert r["portable"] is False


def test_unrecognised_stdio_command_is_conservatively_blocked() -> None:
    r = classify_mcp_entry({"command": "some-random-binary", "args": ["--serve"]})
    assert r["transport"] == "stdio"
    assert r["portable"] is False
    assert r["reason"]


# ─── degenerate shapes (total + never raises) ──────────────────────────────────

def test_entry_with_neither_url_nor_command_is_unknown_non_portable() -> None:
    r = classify_mcp_entry({})
    assert r["transport"] == "unknown"
    assert r["portable"] is False
    assert r["reason"]


def test_empty_url_falls_through_to_command_handling() -> None:
    r = classify_mcp_entry(
        {"url": "   ", "command": "uvx", "args": ["mcp-server-fetch"]}
    )
    assert r["transport"] == "stdio"
    assert r["portable"] is True


def test_non_dict_entry_is_unknown_non_portable() -> None:
    r = classify_mcp_entry("not a dict")  # type: ignore[arg-type]
    assert r["transport"] == "unknown"
    assert r["portable"] is False


# ─── _is_non_portable_mcp wrapper stays consistent with the classifier ─────────

def test_wrapper_returns_none_for_portable() -> None:
    assert _is_non_portable_mcp({"url": "https://x.example/shttp"}) is None
    assert _is_non_portable_mcp({"command": "uvx", "args": ["mcp-server-fetch"]}) is None


def test_wrapper_returns_reason_for_non_portable() -> None:
    reason = _is_non_portable_mcp({"command": "/Users/joe/bin/x"})
    assert isinstance(reason, str) and reason
    assert reason == classify_mcp_entry({"command": "/Users/joe/bin/x"})["reason"]
