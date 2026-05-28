"""Smoke test for the OAuth-hardening suite scaffolding (T-OH-S2).

A single dummy assertion that confirms the import path resolves and the
conftest collects cleanly inside the container (and locally). The real
fix tests land in T-OH-S3..S8:

* ``test_state_ttl.py``       — Fix A (T-OH-S3)
* ``test_state_store.py``     — Fix D (T-OH-S4)
* ``test_friendly_retry.py``  — Fix B (T-OH-S5)
* ``test_refresh_tokens.py``  — Fix C part 1 (T-OH-S6)
* ``test_refresh_endpoint.py``— Fix C part 2 (T-OH-S7)
* ``test_gitlab_refresher.py``— Fix C part 3 (T-OH-S8)
"""
from __future__ import annotations


def test_scaffolding_collects() -> None:
    """If this passes, the suite collects and conftest imported cleanly."""
    assert True is True
