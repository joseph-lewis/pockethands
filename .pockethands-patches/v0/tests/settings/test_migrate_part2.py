"""T-AP2-S2 — Part 2 settings migration unit tests (PRD §7.3)."""
from __future__ import annotations

import json
from pathlib import Path

import pytest

from openhands.agent_provisioning.migrate_part2 import (
    DBMCP_LEGACY_PROJECT_NAME,
    MARKER_FILENAME,
    PART1_CATALOG_NAMES,
    migrate_settings,
    migrate_settings_dir,
    migrate_settings_file,
)


# ─── Fixtures ────────────────────────────────────────────────────────────────


def _pre_part2_settings(
    user_id: str = "joseph-lewis",
    *,
    servers: dict[str, dict] | None = None,
) -> dict:
    """Synthetic pre-Part-2 user settings JSON (no Part 2 keys)."""
    if servers is None:
        servers = {
            "sentinel": {"url": "http://oh-mcp-sentinel:7777"},
            "obsidian": {"url": "http://oh-mcp-obsidian:3030"},
            "mempalace": {"url": "http://oh-mcp-mempalace:8000"},
            "dbmcp": {"url": "http://oh-mcp-dbmcp-joseph-lewis:5000"},
            "playwright": {"url": "http://oh-mcp-playwright-joseph-lewis:6001"},
        }
    return {
        "user_id": user_id,
        "github_id": "12345",
        "agent_settings": {
            "model": "claude-opus-4-7",
            "llm_api_key": "<redacted>",
            "mcp_config": {"servers": servers},
        },
    }


# ─── 1. Synthetic pre-Part-2 → all Part 2 fields populated ───────────────────


def test_full_pre_part2_migration_populates_all_five():
    settings = _pre_part2_settings()

    added = migrate_settings(settings)

    assert set(added) == set(PART1_CATALOG_NAMES)
    agent = settings["agent_settings"]
    assert sorted(agent["mcp_opt_ins"]) == sorted(PART1_CATALOG_NAMES)
    # All five resource blocks present with PRD-shaped contents.
    assert agent["mcp_resources"]["sentinel"] == {"project_prefix": "joseph-lewis"}
    assert agent["mcp_resources"]["obsidian"] == {
        "vault_path": "joseph-lewisDefault",
        "size_bytes": 0,
    }
    assert agent["mcp_resources"]["mempalace"] == {
        "palace_path": "/data/mempalace/joseph-lewis/palace.db",
        "size_bytes": 0,
    }
    assert agent["mcp_resources"]["playwright"] == {
        "container": "oh-mcp-playwright-joseph-lewis"
    }
    assert agent["mcp_resources"]["dbmcp"]["projects"] == [
        {
            "name": DBMCP_LEGACY_PROJECT_NAME,
            "container": (
                f"oh-mcp-dbmcp-joseph-lewis-{DBMCP_LEGACY_PROJECT_NAME}"
            ),
        }
    ]
    # History has one entry per opt-in, all with opted_out_at=None.
    assert len(agent["mcp_opt_in_history"]) == 5
    for entry in agent["mcp_opt_in_history"]:
        assert entry["name"] in PART1_CATALOG_NAMES
        assert entry["opted_in_at"].endswith("Z")
        assert entry["opted_out_at"] is None


# ─── 2. Second run is no-op ──────────────────────────────────────────────────


def test_migrate_settings_is_idempotent_on_same_dict():
    settings = _pre_part2_settings()
    migrate_settings(settings)
    snapshot = json.dumps(settings, sort_keys=True)

    added_second = migrate_settings(settings)

    assert added_second == []
    assert json.dumps(settings, sort_keys=True) == snapshot


# ─── 3. Partial servers — only what's there gets opted in ────────────────────


def test_partial_servers_only_opts_in_what_exists():
    settings = _pre_part2_settings(
        servers={"obsidian": {"url": "http://oh-mcp-obsidian:3030"}}
    )
    added = migrate_settings(settings)
    assert added == ["obsidian"]
    assert settings["agent_settings"]["mcp_opt_ins"] == ["obsidian"]
    assert "obsidian" in settings["agent_settings"]["mcp_resources"]
    # No spurious resources for unconfigured MCPs.
    for absent in ("sentinel", "mempalace", "dbmcp", "playwright"):
        assert absent not in settings["agent_settings"]["mcp_resources"]


# ─── 4. Existing opt-ins are preserved (no duplicates) ───────────────────────


def test_existing_opt_in_is_not_duplicated():
    settings = _pre_part2_settings()
    settings["agent_settings"]["mcp_opt_ins"] = ["sentinel"]

    added = migrate_settings(settings)

    # sentinel was already there; the other four still get added.
    assert "sentinel" not in added
    assert set(added) == set(PART1_CATALOG_NAMES) - {"sentinel"}
    assert settings["agent_settings"]["mcp_opt_ins"].count("sentinel") == 1


# ─── 5. No mcp_config.servers → nothing added (brother case in-dict) ─────────


def test_no_servers_means_no_opt_ins():
    settings = {
        "user_id": "brother",
        "agent_settings": {"model": "claude-opus-4-7"},
    }
    added = migrate_settings(settings)
    assert added == []
    # Part 2 fields are still filled with empty defaults via the normalizer.
    assert settings["agent_settings"]["mcp_opt_ins"] == []
    assert settings["agent_settings"]["mcp_resources"] == {}
    assert settings["agent_settings"]["mcp_opt_in_history"] == []


# ─── 6. Missing agent_settings entirely → safe no-op ─────────────────────────


def test_missing_agent_settings_is_safe_noop():
    settings = {"user_id": "weirdo"}
    added = migrate_settings(settings)
    assert added == []
    # Migration must not invent the agent_settings key — it's owned by the
    # broader settings schema, not by Part 2.
    assert "agent_settings" not in settings


# ─── 7. File-level migration writes valid JSON, file content has new fields ─


def test_migrate_settings_file_writes_atomically_and_idempotent(tmp_path: Path):
    settings_file = tmp_path / "joseph-lewis.json"
    settings_file.write_text(
        json.dumps(_pre_part2_settings(), indent=2), encoding="utf-8"
    )

    changed_first, added_first = migrate_settings_file(settings_file)
    assert changed_first is True
    assert set(added_first) == set(PART1_CATALOG_NAMES)

    on_disk = json.loads(settings_file.read_text(encoding="utf-8"))
    agent = on_disk["agent_settings"]
    for f in ("mcp_opt_ins", "mcp_resources", "mcp_opt_in_history"):
        assert f in agent, f"Migrated file missing required Part 2 field: {f}"

    # Second run is a no-op at the file level.
    changed_second, added_second = migrate_settings_file(settings_file)
    assert changed_second is False
    assert added_second == []


# ─── 8. Directory-level entrypoint: marker + per-user report ────────────────


def test_migrate_settings_dir_writes_marker_and_reports(tmp_path: Path):
    (tmp_path / "joseph-lewis.json").write_text(
        json.dumps(_pre_part2_settings()), encoding="utf-8"
    )
    (tmp_path / "brother.json").write_text(
        json.dumps({"user_id": "brother", "agent_settings": {"model": "x"}}),
        encoding="utf-8",
    )

    report = migrate_settings_dir(tmp_path)

    assert report["status"] == "completed"
    assert report["files_scanned"] == 2
    # Both files mutate on disk — joseph gets opt-ins, brother gets the
    # empty Part 2 default keys persisted (PRD §7.3 requirement: "writes
    # all new Part 2 fields into the settings JSON").
    assert report["files_migrated"] == 2
    assert set(report["per_user"]["joseph-lewis"]) == set(PART1_CATALOG_NAMES)
    # Brother had no servers, so per_user entry is the empty added-list.
    assert report["per_user"]["brother"] == []

    # Marker file present after run.
    marker = tmp_path / MARKER_FILENAME
    assert marker.exists(), "Migration must write MIGRATION_PART2_DONE marker"
    assert marker.read_text(encoding="utf-8").strip().endswith("Z")

    # Brother's file actually has the new Part 2 keys on disk now.
    brother_on_disk = json.loads(
        (tmp_path / "brother.json").read_text(encoding="utf-8")
    )
    for f in ("mcp_opt_ins", "mcp_resources", "mcp_opt_in_history"):
        assert f in brother_on_disk["agent_settings"], (
            f"Brother's persisted settings missing required Part 2 field: {f}"
        )


# ─── 9. Re-running with marker present is a fast no-op ──────────────────────


def test_migrate_settings_dir_skips_when_marker_present(tmp_path: Path):
    settings_file = tmp_path / "joseph-lewis.json"
    settings_file.write_text(
        json.dumps(_pre_part2_settings()), encoding="utf-8"
    )

    first = migrate_settings_dir(tmp_path)
    assert first["status"] == "completed"
    first_file_mtime = settings_file.stat().st_mtime_ns
    marker_first_mtime = (tmp_path / MARKER_FILENAME).stat().st_mtime_ns

    second = migrate_settings_dir(tmp_path)
    assert second["status"] == "already_done"
    assert second["files_scanned"] == 0
    assert second["files_migrated"] == 0
    # Settings file untouched on second run.
    assert settings_file.stat().st_mtime_ns == first_file_mtime
    # Marker untouched on second run.
    assert (tmp_path / MARKER_FILENAME).stat().st_mtime_ns == marker_first_mtime


# ─── 10. Marker is written even when no files needed migration ──────────────


def test_marker_written_even_when_no_migration_needed(tmp_path: Path):
    # Empty dir.
    report = migrate_settings_dir(tmp_path)
    assert report["status"] == "completed"
    assert report["files_scanned"] == 0
    assert (tmp_path / MARKER_FILENAME).exists()


# ─── 11. Invalid JSON in dir doesn't crash whole migration ──────────────────


def test_invalid_json_file_is_skipped_with_error_recorded(tmp_path: Path):
    (tmp_path / "joseph-lewis.json").write_text(
        json.dumps(_pre_part2_settings()), encoding="utf-8"
    )
    bad_file = tmp_path / "corrupt.json"
    bad_file.write_text("{this is not json", encoding="utf-8")

    report = migrate_settings_dir(tmp_path)

    # Per-file errors must NOT mark the run as "completed" — a done-marker
    # on a partial run would suppress retries that operators rely on.
    assert report["status"] == "completed_with_errors"
    assert report["files_scanned"] == 2
    assert report["files_migrated"] == 1
    assert "corrupt.json" in report["errors"]
    assert "JSONDecodeError" in report["errors"]["corrupt.json"]
    # Marker NOT written when there were errors.
    assert not (tmp_path / MARKER_FILENAME).exists()


# ─── 12. user_safe_id falls back gracefully ─────────────────────────────────


def test_user_safe_id_falls_back_to_github_id_then_unknown():
    no_user_id = _pre_part2_settings()
    del no_user_id["user_id"]
    # github_id remains — should be used as the safe id.
    migrate_settings(no_user_id)
    res = no_user_id["agent_settings"]["mcp_resources"]
    assert res["obsidian"]["vault_path"] == "12345Default"
    assert res["sentinel"]["project_prefix"] == "12345"

    # Now strip github_id too — must fall through to "unknown" without crash.
    truly_anonymous = _pre_part2_settings()
    del truly_anonymous["user_id"]
    del truly_anonymous["github_id"]
    migrate_settings(truly_anonymous)
    assert (
        truly_anonymous["agent_settings"]["mcp_resources"]["sentinel"][
            "project_prefix"
        ]
        == "unknown"
    )


# ─── 15. Path-traversal user_safe_id is rejected (T-AP-E5 guardrail) ────────


@pytest.mark.parametrize(
    "hostile_id",
    [
        # Original path-traversal forms.
        "..", ".", "", "../../other-user", "joseph/lewis", "joseph\\lewis",
        # Shell / container metacharacters (Sentinel #xbtdu4 hardening).
        "foo;rm -rf /", "foo$(id)", "foo`whoami`", "foo bar", "foo\nbar",
        "foo:tag", "joseph_lewis",  # underscore is outside Part 1's allowlist
        "a" * 33,  # exceeds 32-char cap
        # Unicode / non-ASCII — Part 1's regex strips these.
        "joséph", "user🙃",
        # Leading-hyphen CLI-option-confusable (Sentinel #iv98s hardening).
        "-n", "--help", "-foo",
    ],
)
def test_hostile_user_safe_id_falls_through_to_unknown(hostile_id: str):
    settings = _pre_part2_settings(user_id=hostile_id)
    # Strip the github_id fallback too so the only available value is hostile.
    del settings["github_id"]

    migrate_settings(settings)

    # Hostile id must not be interpolated into any resource path.
    res = settings["agent_settings"]["mcp_resources"]
    assert res["sentinel"]["project_prefix"] == "unknown"
    assert res["mempalace"]["palace_path"] == "/data/mempalace/unknown/palace.db"
    assert res["obsidian"]["vault_path"] == "unknownDefault"
    assert res["playwright"]["container"] == "oh-mcp-playwright-unknown"


# ─── 17. Top-level non-dict JSON is caught and reported, not crashed ───────


def test_top_level_non_dict_settings_become_per_file_errors(tmp_path: Path):
    (tmp_path / "joseph-lewis.json").write_text(
        json.dumps(_pre_part2_settings()), encoding="utf-8"
    )
    # Valid JSON but wrong top-level shape — must NOT abort the whole run.
    (tmp_path / "list.json").write_text("[1, 2, 3]", encoding="utf-8")
    (tmp_path / "null.json").write_text("null", encoding="utf-8")
    (tmp_path / "string.json").write_text('"hello"', encoding="utf-8")

    report = migrate_settings_dir(tmp_path)

    assert report["status"] == "completed_with_errors"
    assert report["files_scanned"] == 4
    assert report["files_migrated"] == 1
    for bad in ("list.json", "null.json", "string.json"):
        assert bad in report["errors"], (
            f"Wrongly-shaped JSON {bad} must be recorded as a per-file error"
        )
    # joseph still migrated correctly.
    assert set(report["per_user"]["joseph-lewis"]) == set(PART1_CATALOG_NAMES)


# ─── 18. Marker-write failure is surfaced, not silently swallowed ──────────


def test_marker_write_failure_is_reported(tmp_path: Path, monkeypatch):
    (tmp_path / "joseph-lewis.json").write_text(
        json.dumps(_pre_part2_settings()), encoding="utf-8"
    )

    real_write_text = Path.write_text

    def selective_oserror(self: Path, *args, **kwargs):
        if self.name == MARKER_FILENAME:
            raise OSError("simulated marker write failure")
        return real_write_text(self, *args, **kwargs)

    monkeypatch.setattr(Path, "write_text", selective_oserror)

    report = migrate_settings_dir(tmp_path)

    assert report["status"] == "completed_marker_failed"
    # Files were still migrated despite the marker failure.
    assert report["files_migrated"] == 1
    assert set(report["per_user"]["joseph-lewis"]) == set(PART1_CATALOG_NAMES)
    # Marker entry surfaced in errors.
    assert "<marker>" in report["errors"]
    assert "OSError" in report["errors"]["<marker>"]
    # And the marker file is absent on disk so the next run retries.
    assert not (tmp_path / MARKER_FILENAME).exists()


# ─── 16. Atomic-write residue: no .tmp files left behind ───────────────────


def test_atomic_write_leaves_no_temp_files(tmp_path: Path):
    settings_file = tmp_path / "joseph-lewis.json"
    settings_file.write_text(
        json.dumps(_pre_part2_settings(), indent=2), encoding="utf-8"
    )

    migrate_settings_file(settings_file)

    # Parent dir contains exactly the original file — no orphan *.tmp files
    # from the atomic-replace dance.
    entries = sorted(p.name for p in tmp_path.iterdir())
    assert entries == ["joseph-lewis.json"]
    # File is still valid JSON and parses cleanly.
    json.loads(settings_file.read_text(encoding="utf-8"))


# ─── 13. Unknown servers in mcp_config don't pollute opt_ins ────────────────


def test_unknown_servers_are_ignored(tmp_path: Path):
    settings = _pre_part2_settings(
        servers={
            "sentinel": {"url": "http://oh-mcp-sentinel:7777"},
            "future_mcp": {"url": "http://something-new:9999"},
            "another": {"url": "http://yet-another:10000"},
        }
    )
    added = migrate_settings(settings)
    # Only `sentinel` is a known Part 1 entry.
    assert added == ["sentinel"]
    assert settings["agent_settings"]["mcp_opt_ins"] == ["sentinel"]


# ─── 14. CLI smoke test (covers main() entrypoint) ──────────────────────────


def test_cli_main_runs_against_empty_dir(tmp_path: Path, capsys):
    from openhands.agent_provisioning.migrate_part2 import main

    rc = main([str(tmp_path)])
    assert rc == 0
    out = capsys.readouterr().out
    report = json.loads(out)
    assert report["status"] == "completed"
    assert (tmp_path / MARKER_FILENAME).exists()


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(pytest.main([__file__, "-v"]))
