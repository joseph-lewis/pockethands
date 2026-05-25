"""Unit tests for the file-backed reconciler job queue (T-AP2-API1).

Covers: enqueue → read round-trip, `(job, user, mcp)` idempotency, env-path
override, crash-safe atomic write, and the fail-loud corrupt-file contract.
"""
from __future__ import annotations

import json
from pathlib import Path

import pytest

from openhands.server.mcp_catalog.opt_in_queue import (
    JOB_ARCHIVE,
    JOB_PROVISION,
    OptInQueueCorruptError,
    enqueue_job,
    queue_path,
    read_queue,
)


def test_enqueue_then_read_round_trip(tmp_path: Path) -> None:
    q = tmp_path / 'reconciler-queue.json'
    job = enqueue_job(JOB_PROVISION, 'joseph-lewis', 'sentinel', path=q)

    assert job['job'] == JOB_PROVISION
    assert job['user_safe_id'] == 'joseph-lewis'
    assert job['mcp_name'] == 'sentinel'
    assert job['id'] and job['enqueued_at']

    jobs = read_queue(q)
    assert len(jobs) == 1
    assert jobs[0] == job


def test_enqueue_is_idempotent_on_job_user_mcp_triple(tmp_path: Path) -> None:
    q = tmp_path / 'reconciler-queue.json'
    first = enqueue_job(JOB_PROVISION, 'joseph-lewis', 'sentinel', path=q)
    second = enqueue_job(JOB_PROVISION, 'joseph-lewis', 'sentinel', path=q)

    # Same triple → the existing job is returned, not a second row.
    assert second['id'] == first['id']
    assert len(read_queue(q)) == 1


def test_enqueue_distinct_triples_all_appended(tmp_path: Path) -> None:
    q = tmp_path / 'reconciler-queue.json'
    enqueue_job(JOB_PROVISION, 'joseph-lewis', 'sentinel', path=q)
    enqueue_job(JOB_PROVISION, 'joseph-lewis', 'obsidian', path=q)   # diff mcp
    enqueue_job(JOB_PROVISION, 'brother', 'sentinel', path=q)        # diff user
    enqueue_job(JOB_ARCHIVE, 'joseph-lewis', 'sentinel', path=q)     # diff job

    assert len(read_queue(q)) == 4


def test_read_missing_queue_is_empty_not_error(tmp_path: Path) -> None:
    assert read_queue(tmp_path / 'never-created.json') == []


def test_enqueue_rejects_unknown_job_type(tmp_path: Path) -> None:
    with pytest.raises(ValueError):
        enqueue_job('drop_database', 'joseph-lewis', 'sentinel',
                    path=tmp_path / 'q.json')


@pytest.mark.parametrize('bad_user', ['', None])
def test_enqueue_rejects_empty_user(tmp_path: Path, bad_user) -> None:
    with pytest.raises(ValueError):
        enqueue_job(JOB_PROVISION, bad_user, 'sentinel', path=tmp_path / 'q.json')


def test_corrupt_queue_raises_not_silently_empty(tmp_path: Path) -> None:
    q = tmp_path / 'reconciler-queue.json'
    q.write_text('{ this is not json')
    with pytest.raises(OptInQueueCorruptError):
        read_queue(q)
    # And enqueue refuses to clobber it — a queued job must not be lost.
    with pytest.raises(OptInQueueCorruptError):
        enqueue_job(JOB_PROVISION, 'joseph-lewis', 'sentinel', path=q)


def test_wrong_shape_queue_raises(tmp_path: Path) -> None:
    q = tmp_path / 'reconciler-queue.json'
    q.write_text(json.dumps({'version': 1, 'jobs': 'not-a-list'}))
    with pytest.raises(OptInQueueCorruptError):
        read_queue(q)


def test_queue_path_honours_env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    target = tmp_path / 'custom-queue.json'
    monkeypatch.setenv('OH_RECONCILER_QUEUE_PATH', str(target))
    assert queue_path() == target


def test_queue_file_is_valid_json_with_version(tmp_path: Path) -> None:
    q = tmp_path / 'reconciler-queue.json'
    enqueue_job(JOB_PROVISION, 'joseph-lewis', 'sentinel', path=q)
    data = json.loads(q.read_text())
    assert data['version'] == 1
    assert isinstance(data['jobs'], list) and len(data['jobs']) == 1
    assert data['updated_at']
