"""T-AP2-S5 — unit tests for the Sentinel-project namespace migration script.

Proves `T-AP2-S5-2026-05-22-migrate.sh` correct against synthetic *populated*
SQLite fixtures (the live server-side Sentinel DB is empty — see the audit
`T-AP2-S5-2026-05-22.md` — so these fixtures stand in for the non-vacuous case).

Coverage:
  1. forward migration prefixes every project, count + runs survive
  2. migration is idempotent (re-run does not double-prefix)
  3. rollback restores the exact pre-migration state
  4. an already-prefixed project is left untouched (mixed fixture)
  5. empty `projects` table -> vacuous success (exit 0)
  6. absent DB file -> vacuous success (exit 0)
  7. DB with no `projects` table -> vacuous success (exit 0)

Run:  python -m pytest docs/audits/T-AP2-S5-2026-05-22-test.py -v
"""
from __future__ import annotations

import sqlite3
import subprocess
import sys
from pathlib import Path

import pytest

SCRIPT = Path(__file__).with_name("T-AP2-S5-2026-05-22-migrate.sh")
PREFIX = "joseph-lewis/"


def run_migrate(*args: str) -> subprocess.CompletedProcess:
    """Invoke the migration shell script and capture its result."""
    return subprocess.run(
        ["bash", str(SCRIPT), *args],
        capture_output=True,
        text=True,
    )


def make_db(path: Path, project_names: list[str]) -> None:
    """Create a synthetic Sentinel-shaped SQLite DB.

    Mirrors Sentinel's split of a stable random `id` from the human `name`,
    plus a `runs` table keyed on `project_id` so the test can prove the
    rename does not disturb run rows.
    """
    conn = sqlite3.connect(path)
    conn.execute(
        "CREATE TABLE projects (id TEXT PRIMARY KEY, name TEXT UNIQUE NOT NULL)"
    )
    conn.execute(
        "CREATE TABLE runs (id TEXT PRIMARY KEY, project_id TEXT NOT NULL,"
        " FOREIGN KEY(project_id) REFERENCES projects(id))"
    )
    for i, name in enumerate(project_names):
        pid = f"pid{i:04d}"
        conn.execute("INSERT INTO projects (id, name) VALUES (?, ?)", (pid, name))
        # two runs per project, keyed on the stable id (never renamed)
        conn.execute("INSERT INTO runs (id, project_id) VALUES (?, ?)", (f"run{i}a", pid))
        conn.execute("INSERT INTO runs (id, project_id) VALUES (?, ?)", (f"run{i}b", pid))
    conn.commit()
    conn.close()


def names(path: Path) -> list[str]:
    conn = sqlite3.connect(path)
    rows = [r[0] for r in conn.execute("SELECT name FROM projects ORDER BY id")]
    conn.close()
    return rows


def run_rows(path: Path) -> list[tuple[str, str]]:
    conn = sqlite3.connect(path)
    rows = list(conn.execute("SELECT id, project_id FROM runs ORDER BY id"))
    conn.close()
    return rows


# --------------------------------------------------------------------------


def test_forward_migration_prefixes_all_projects(tmp_path):
    db = tmp_path / "sentinel.db"
    originals = ["OpenHandApp", "alerc8", "MVRAssistDB"]
    make_db(db, originals)
    pre_runs = run_rows(db)

    res = run_migrate(str(db))

    assert res.returncode == 0, res.stdout + res.stderr
    assert names(db) == [f"{PREFIX}{n}" for n in originals]
    # project count unchanged; run rows (keyed on id) untouched.
    assert len(names(db)) == len(originals)
    assert run_rows(db) == pre_runs
    assert "FAIL=0" in res.stdout


def test_migration_is_idempotent(tmp_path):
    db = tmp_path / "sentinel.db"
    make_db(db, ["OpenHandApp", "alerc8"])

    first = run_migrate(str(db))
    after_first = names(db)
    second = run_migrate(str(db))
    after_second = names(db)

    assert first.returncode == 0, first.stdout + first.stderr
    assert second.returncode == 0, second.stdout + second.stderr
    # second run is a no-op: no `joseph-lewis/joseph-lewis/` double prefix.
    assert after_first == after_second == ["joseph-lewis/OpenHandApp", "joseph-lewis/alerc8"]
    assert "idempotent no-op" in second.stdout


def test_rollback_restores_pre_migration_state(tmp_path):
    db = tmp_path / "sentinel.db"
    originals = ["OpenHandApp", "alerc8", "MVRAssistDB"]
    make_db(db, originals)

    fwd = run_migrate(str(db))
    assert fwd.returncode == 0, fwd.stdout
    assert names(db) == [f"{PREFIX}{n}" for n in originals]

    back = run_migrate("--rollback", str(db))
    assert back.returncode == 0, back.stdout + back.stderr
    assert names(db) == originals  # exact pre-migration names restored


def test_rollback_without_backup_fails(tmp_path):
    db = tmp_path / "sentinel.db"
    make_db(db, ["OpenHandApp"])
    # no forward run -> no .bak file exists
    res = run_migrate("--rollback", str(db))
    assert res.returncode == 1
    assert "no rollback backup found" in res.stdout


def test_already_prefixed_project_not_double_prefixed(tmp_path):
    db = tmp_path / "sentinel.db"
    # mixed fixture: one project already migrated, one not
    make_db(db, ["joseph-lewis/OpenHandApp", "alerc8"])

    res = run_migrate(str(db))

    assert res.returncode == 0, res.stdout + res.stderr
    assert sorted(names(db)) == ["joseph-lewis/OpenHandApp", "joseph-lewis/alerc8"]


def test_empty_projects_table_is_vacuous_success(tmp_path):
    db = tmp_path / "sentinel.db"
    make_db(db, [])  # projects table exists, zero rows

    res = run_migrate(str(db))

    assert res.returncode == 0, res.stdout + res.stderr
    assert "PRE=0 POST=0" in res.stdout or "idempotent no-op" in res.stdout
    assert names(db) == []


def test_absent_db_is_vacuous_success(tmp_path):
    db = tmp_path / "does-not-exist.db"
    assert not db.exists()

    res = run_migrate(str(db))

    assert res.returncode == 0, res.stdout + res.stderr
    assert "does not exist" in res.stdout
    assert "FAIL=0" in res.stdout


def test_db_without_projects_table_is_vacuous_success(tmp_path):
    db = tmp_path / "sentinel.db"
    conn = sqlite3.connect(db)
    conn.execute("CREATE TABLE unrelated (x INTEGER)")
    conn.commit()
    conn.close()

    res = run_migrate(str(db))

    assert res.returncode == 0, res.stdout + res.stderr
    assert "no 'projects' table" in res.stdout


if __name__ == "__main__":
    sys.exit(pytest.main([__file__, "-v"]))
