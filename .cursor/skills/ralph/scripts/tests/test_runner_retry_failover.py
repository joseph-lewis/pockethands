#!/usr/bin/env python3
"""Unit tests for Oracle Prime PRD T6c — runner-level exponential-backoff retry
(§4.8.1) + automatic dead-pool-429 model failover (§4.8.2).

Exercises the real `ralph_runner.chat_complete` retry/failover wrapper by
stubbing the single-attempt HTTP seam (`_chat_complete_once`) with a scripted
per-model response sequence, and no-op'ing the backoff sleep. Asserts the five
"Done when" cases from the tracker:

  (i)   429 + Retry-After            → backoff-retry SAME model, NO failover.
  (ii)  429 "no live workers"        → exhaust per-model budget → failover to the
                                       next sibling, which returns 200 → success,
                                       NO exception (so zero consecutive_failures).
  (iii) 401                          → NOT retried AND NOT failed-over (immediate).
  (iv)  network fault                → NOT failed-over (immediate).
  (v)   all fallbacks exhausted      → exactly ONE failure (one exception).

Run: python3 -m pytest test_runner_retry_failover.py   (or run directly).
"""
from __future__ import annotations

import importlib.util
import sys
from pathlib import Path

import pytest

# --- load ralph_runner.py by path (it lives one dir up) ----------------------
_RUNNER_PATH = Path(__file__).resolve().parent.parent / "ralph_runner.py"
_spec = importlib.util.spec_from_file_location("ralph_runner", _RUNNER_PATH)
assert _spec and _spec.loader
rr = importlib.util.module_from_spec(_spec)
sys.modules["ralph_runner"] = rr
_spec.loader.exec_module(rr)


# --- scripted HTTP double -----------------------------------------------------
class _Action:
    """One scripted outcome for a single _chat_complete_once call."""

    @staticmethod
    def ok(tag="resp"):
        return ("ok", {"choices": [{"message": {"content": tag}}]})

    @staticmethod
    def http(status, body="", retry_after=None):
        return ("http", status, body, retry_after)

    @staticmethod
    def net(reason="connection refused"):
        return ("net", reason)


def _install_double(monkeypatch, scripts, default=None):
    """scripts: dict model->list[action]. Each call pops the next action for that
    model; when its list is empty `default` (an action) is used. Records the
    ordered list of models actually called in `calls`."""
    calls: list[str] = []
    state = {m: list(actions) for m, actions in scripts.items()}

    def fake_once(endpoint, api_key, model, messages, tools, max_tokens, temperature, insecure):
        calls.append(model)
        seq = state.get(model, [])
        action = seq.pop(0) if seq else (default if default is not None else _Action.ok())
        kind = action[0]
        if kind == "ok":
            return action[1]
        if kind == "http":
            _, status, body, retry_after = action
            raise rr.ChatHTTPError(status, body, retry_after)
        if kind == "net":
            raise rr.ChatNetworkError(action[1])
        raise AssertionError(f"bad scripted action {action!r}")

    monkeypatch.setattr(rr, "_chat_complete_once", fake_once)
    monkeypatch.setattr(rr, "_backoff_sleep", lambda *_a, **_k: None)
    return calls


def _call(**kw):
    base = dict(
        endpoint="http://x",
        api_key="k",
        model="cp/primary",
        messages=[],
        tools=[],
        max_tokens=10,
        temperature=-1.0,
        insecure=False,
    )
    base.update(kw)
    return rr.chat_complete(**base)


# --- (i) rate-limit 429 with Retry-After → retry, NO failover -----------------
def test_rate_limit_429_retries_same_model_no_failover(monkeypatch):
    calls = _install_double(
        monkeypatch,
        {
            "cp/primary": [_Action.http(429, "slow down", retry_after="0"), _Action.ok("after-retry")],
            "cp/sibling": [_Action.ok("sibling")],
        },
    )
    resp = _call(fallback_models=["cp/sibling"], max_retries=4)
    assert resp["choices"][0]["message"]["content"] == "after-retry"
    # retried the SAME model; the sibling was NEVER touched (no failover).
    assert calls == ["cp/primary", "cp/primary"]
    assert "cp/sibling" not in calls


# --- (ii) dead-pool 429 → failover to sibling that returns 200 -----------------
def test_dead_pool_429_fails_over_to_sibling(monkeypatch):
    calls = _install_double(
        monkeypatch,
        {
            # primary always reports a dead pool (no Retry-After)
            "cp/primary": [],
            "cp/sibling": [_Action.ok("rescued")],
        },
        default=_Action.http(429, "no live workers for model", retry_after=None),
    )
    # cp/sibling has its own non-default script, so override default only hits primary.
    resp = _call(fallback_models=["cp/sibling"], max_retries=2)
    assert resp["choices"][0]["message"]["content"] == "rescued"
    # primary tried (1 + max_retries) times, THEN advanced to the sibling.
    assert calls.count("cp/primary") == 3  # initial + 2 retries
    assert calls[-1] == "cp/sibling"


# --- (iii) 401 → never retried, never failed-over -----------------------------
def test_401_immediate_no_retry_no_failover(monkeypatch):
    calls = _install_double(
        monkeypatch,
        {
            "cp/primary": [_Action.http(401, "unauthorized")],
            "cp/sibling": [_Action.ok("sibling")],
        },
    )
    with pytest.raises(rr.ChatHTTPError) as ei:
        _call(fallback_models=["cp/sibling"], max_retries=4)
    assert ei.value.status == 401
    assert calls == ["cp/primary"]          # one attempt only
    assert "cp/sibling" not in calls         # no failover


# --- (iv) network fault → never failed-over -----------------------------------
def test_network_fault_no_failover(monkeypatch):
    calls = _install_double(
        monkeypatch,
        {
            "cp/primary": [_Action.net("DNS failure")],
            "cp/sibling": [_Action.ok("sibling")],
        },
    )
    with pytest.raises(rr.ChatNetworkError):
        _call(fallback_models=["cp/sibling"], max_retries=4)
    assert calls == ["cp/primary"]          # bubbles up immediately
    assert "cp/sibling" not in calls


# --- (v) all fallbacks exhausted → exactly ONE failure ------------------------
def test_all_fallbacks_exhausted_single_failure(monkeypatch):
    # every model is a dead pool; with max_retries=1 each model is tried twice.
    calls = _install_double(
        monkeypatch,
        {},
        default=_Action.http(429, "no live workers for model", retry_after=None),
    )
    with pytest.raises(rr.ChatHTTPError) as ei:
        _call(fallback_models=["cp/fb1", "cp/fb2"], max_retries=1)
    assert ei.value.status == 429
    # all three models attempted in order; raised exactly once (pytest.raises).
    assert "cp/primary" in calls and "cp/fb1" in calls and "cp/fb2" in calls
    assert calls.index("cp/primary") < calls.index("cp/fb1") < calls.index("cp/fb2")


# --- backoff/Retry-After helper sanity ---------------------------------------
def test_retry_delay_honors_retry_after_and_caps():
    assert rr._retry_delay("5", 1) == 5.0
    # exponential when no header: 2,4,8...
    assert rr._retry_delay(None, 1) == 2.0
    assert rr._retry_delay(None, 2) == 4.0
    # capped at RETRY_BACKOFF_CAP_SEC
    assert rr._retry_delay(None, 20) == float(rr.RETRY_BACKOFF_CAP_SEC)
    assert rr._retry_delay(str(rr.RETRY_BACKOFF_CAP_SEC + 100), 1) == float(rr.RETRY_BACKOFF_CAP_SEC)


def test_dead_pool_detection():
    assert rr._is_dead_pool("Error: no live workers for model cp/x")
    assert not rr._is_dead_pool("rate limit exceeded, retry later")


if __name__ == "__main__":
    raise SystemExit(pytest.main([__file__, "-v"]))
