"""T21 — backfill default mcp_opt_ins for None users (unit tests).

The critical invariant under test: a user whose ``mcp_opt_ins`` was NEVER set
(absent key or ``None``) gets the default set seeded; a user with an explicit
list — including an empty ``[]`` opt-out — is left completely untouched.
"""
from __future__ import annotations

import json
from pathlib import Path

import pytest

from openhands.agent_provisioning import backfill_optin_defaults as bf

DEFAULTS = ["sentinel", "obsidian", "mempalace", "playwright", "marionette"]


@pytest.fixture(autouse=True)
def _stub_default_names(monkeypatch):
    """Pin the default set so tests don't depend on a live catalog mount."""
    monkeypatch.setattr(bf, "_resolve_default_names", lambda: list(DEFAULTS))


def _write_user(root: Path, user: str, agent_settings: dict | None) -> Path:
    d = root / "users" / user
    d.mkdir(parents=True, exist_ok=True)
    settings: dict = {"user_id": user}
    if agent_settings is not None:
        settings["agent_settings"] = agent_settings
    p = d / "settings.json"
    p.write_text(json.dumps(settings, indent=2), encoding="utf-8")
    return p


def _load(p: Path) -> dict:
    return json.loads(p.read_text(encoding="utf-8"))


# ─── None / absent → seed ─────────────────────────────────────────────────────


def test_absent_key_is_seeded(tmp_path):
    p = _write_user(tmp_path, "github-1", {"model": "x"})  # no mcp_opt_ins key
    changed, seeded = bf.backfill_settings_file(p, DEFAULTS)
    assert changed is True
    assert seeded == DEFAULTS
    agent = _load(p)["agent_settings"]
    assert agent["mcp_opt_ins"] == DEFAULTS
    # history has one open entry per seeded name
    hist = agent["mcp_opt_in_history"]
    assert {h["name"] for h in hist} == set(DEFAULTS)
    assert all(h["opted_out_at"] is None for h in hist)


def test_explicit_none_is_seeded(tmp_path):
    p = _write_user(tmp_path, "github-2", {"mcp_opt_ins": None})
    changed, seeded = bf.backfill_settings_file(p, DEFAULTS)
    assert changed is True
    assert set(seeded) == set(DEFAULTS)
    assert _load(p)["agent_settings"]["mcp_opt_ins"] == DEFAULTS


# ─── [] / populated list → leave untouched ────────────────────────────────────


def test_empty_list_is_left_untouched(tmp_path):
    """``[]`` is a deliberate opt-out of everything — must NOT be re-seeded."""
    p = _write_user(tmp_path, "github-3", {"mcp_opt_ins": []})
    before = p.read_text(encoding="utf-8")
    changed, seeded = bf.backfill_settings_file(p, DEFAULTS)
    assert changed is False
    assert seeded == []
    assert p.read_text(encoding="utf-8") == before  # byte-for-byte unchanged


def test_populated_list_is_left_untouched(tmp_path):
    p = _write_user(tmp_path, "github-4", {"mcp_opt_ins": ["sentinel"]})
    before = p.read_text(encoding="utf-8")
    changed, seeded = bf.backfill_settings_file(p, DEFAULTS)
    assert changed is False
    assert seeded == []
    assert p.read_text(encoding="utf-8") == before


def test_no_agent_settings_is_not_seeded(tmp_path):
    """We never synthesize an agent_settings block — that's sign-in's job."""
    p = _write_user(tmp_path, "github-5", None)
    changed, seeded = bf.backfill_settings_file(p, DEFAULTS)
    assert changed is False
    assert seeded == []


# ─── Directory entrypoint + idempotency ───────────────────────────────────────


def test_dir_seeds_only_unset_users_and_writes_marker(tmp_path):
    _write_user(tmp_path, "github-a", {"model": "x"})            # seed
    _write_user(tmp_path, "github-b", {"mcp_opt_ins": []})       # leave
    _write_user(tmp_path, "github-c", {"mcp_opt_ins": ["obsidian"]})  # leave

    report = bf.backfill_settings_dir(tmp_path)
    assert report["status"] == "completed"
    assert report["files_scanned"] == 3
    assert report["files_seeded"] == 1
    assert set(report["per_user"]["github-a"]) == set(DEFAULTS)
    assert "github-b" not in report["per_user"]
    assert (tmp_path / bf.MARKER_FILENAME).exists()


def test_dir_is_idempotent_via_marker(tmp_path):
    _write_user(tmp_path, "github-a", {"model": "x"})
    first = bf.backfill_settings_dir(tmp_path)
    assert first["files_seeded"] == 1
    second = bf.backfill_settings_dir(tmp_path)
    assert second["status"] == "already_done"
    assert second["files_seeded"] == 0


def test_dir_skips_already_seeded_even_without_marker(tmp_path):
    """A hand-deleted marker can't double-seed: list value short-circuits."""
    _write_user(tmp_path, "github-a", {"model": "x"})
    bf.backfill_settings_dir(tmp_path)
    (tmp_path / bf.MARKER_FILENAME).unlink()  # simulate accidental marker delete
    report = bf.backfill_settings_dir(tmp_path)
    # github-a now has a list value → skipped; nothing re-seeded
    assert report["files_seeded"] == 0


# ─── Dry run ──────────────────────────────────────────────────────────────────


def test_dry_run_writes_nothing(tmp_path):
    p = _write_user(tmp_path, "github-a", {"model": "x"})
    before = p.read_text(encoding="utf-8")
    report = bf._dry_run_report(tmp_path)
    assert report["status"] == "dry_run"
    assert set(report["would_seed"]["github-a"]) == set(DEFAULTS)
    assert p.read_text(encoding="utf-8") == before
    assert not (tmp_path / bf.MARKER_FILENAME).exists()
