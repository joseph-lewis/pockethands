#!/usr/bin/env python3
"""
ralph_runner.py — minimal tool-using LLM agent against an OpenAI-compatible
endpoint (designed for 9router → Claude Opus, but stack-agnostic).

This replaces `cursor-agent` as the per-iteration runner inside the Ralph loop.
cursor-agent cannot use custom models (only Cursor's first-party model menu),
so we go direct to the OpenAI Chat Completions API exposed by 9router.

Usage:
    ralph_runner.py --prompt-file PROMPT.md
                    [--workspace DIR]
                    [--endpoint https://localhost:20128/v1]
                    [--api-key sk-...]      # or set RALPH_API_KEY env
                    [--model cc/claude-opus-4-7]
                    [--max-rounds 60]       # tool-call rounds before giving up
                    [--max-tokens 4096]
                    [--temperature 0]
                    [--insecure]            # accept self-signed cert (default ON for localhost)
                    [--verbose]             # log every round to stderr

Exit code:
    0 — agent printed one of the RALPH_* exit markers and exited cleanly.
    1 — max rounds exhausted or other recoverable error (log has details).
    2 — fatal configuration error (no API key, endpoint unreachable, etc.).

The agent's final assistant message is printed to stdout. The exit marker
(if any) is extracted from anywhere in the final message — the bash driver
greps for RALPH_(ITER_OK|ITER_FAIL|QUESTION|ALL_DONE|WRONG_BRANCH|BLOCKED|ORACLE_OK|ORACLE_DUPLICATE|ORACLE_FAIL)
the same way it would with cursor-agent.
"""

from __future__ import annotations

import argparse
import json
import os
import threading
import re
import ssl
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

# --------------------------------------------------------------------------- #
# Constants
# --------------------------------------------------------------------------- #

DEFAULT_ENDPOINT = "https://localhost:20128/v1"
DEFAULT_MODEL = "cc/claude-opus-4-7"
DEFAULT_MAX_ROUNDS = 60
DEFAULT_MAX_TOKENS = 8192
DEFAULT_TEMPERATURE = -1.0  # -1 means "do not send the field at all" (opus 4.x rejects temperature)
REQUEST_TIMEOUT_SEC = 300  # per-API-call
# How often (seconds) the API call emits a liveness heartbeat to stderr while a
# model request is in flight, so the loop's hang-watchdog (which measures
# agent.log byte-growth) does not false-kill an iter that is legitimately
# waiting on a slow/cold model call (incident 2026-06-07). Override via
# RALPH_API_HEARTBEAT_SEC.
API_HEARTBEAT_SEC = int(os.environ.get("RALPH_API_HEARTBEAT_SEC", "20"))

EXIT_MARKERS = (
    "RALPH_ITER_OK",
    "RALPH_ITER_FAIL",
    "RALPH_QUESTION",
    "RALPH_ALL_DONE",
    "RALPH_WRONG_BRANCH",
    "RALPH_BLOCKED",
    "RALPH_ORACLE_OK",
    "RALPH_ORACLE_DUPLICATE",
    "RALPH_ORACLE_FAIL",
)

# --------------------------------------------------------------------------- #
# Logging
# --------------------------------------------------------------------------- #


class Log:
    """Tiny stderr logger gated by --verbose."""

    enabled = False

    @classmethod
    def info(cls, msg: str) -> None:
        if cls.enabled:
            sys.stderr.write(f"[runner] {msg}\n")
            sys.stderr.flush()

    @classmethod
    def err(cls, msg: str) -> None:
        sys.stderr.write(f"[runner ERROR] {msg}\n")
        sys.stderr.flush()


# --------------------------------------------------------------------------- #
# Tool definitions and implementations
# --------------------------------------------------------------------------- #


def _lenient_json_loads(blob: str) -> Any:
    """json.loads, but tolerant of INVALID backslash escapes.

    A model's run_shell command often contains shell/regex backslash escapes
    that are valid in a shell but ILLEGAL in JSON — e.g. grep 'a\\|b\\|c',
    sed '\\.x', grep '\\d+'. Strict json.loads rejects the whole tool call on
    the first \\| (incident 2026-06-07). This tries strict first, then doubles
    any backslash that is NOT a valid JSON escape (" \\ / b f n r t u) so it
    becomes a literal backslash, then retries. Valid escapes are left alone.
    """
    try:
        return json.loads(blob)
    except Exception:
        pass
    valid_next = set('"\\/bfnrtu')
    out: list[str] = []
    i = 0
    n = len(blob)
    while i < n:
        ch = blob[i]
        if ch == "\\" and i + 1 < n:
            nxt = blob[i + 1]
            if nxt in valid_next:
                out.append(ch)
                out.append(nxt)
                i += 2
                continue
            out.append("\\\\")
            i += 1
            continue
        out.append(ch)
        i += 1
    return json.loads("".join(out))

def tool_specs(workspace: Path) -> list[dict[str, Any]]:
    """OpenAI-format tool specs. The model sees these as available functions."""
    return [
        {
            "type": "function",
            "function": {
                "name": "read_file",
                "description": (
                    "Read a UTF-8 text file from disk. Path is relative to workspace "
                    "unless absolute. Returns up to 200_000 bytes; longer files are "
                    "truncated with a note. Use this BEFORE editing any file."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "path": {"type": "string", "description": "File path."},
                        "offset": {"type": "integer", "description": "Byte offset to start (default 0)."},
                        "limit": {"type": "integer", "description": "Max bytes to return (default 200000)."},
                    },
                    "required": ["path"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "write_file",
                "description": (
                    "Write (or overwrite) a UTF-8 text file. Creates parent dirs as "
                    "needed. Use for creating new files. To edit existing files, "
                    "prefer edit_file."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "path": {"type": "string"},
                        "content": {"type": "string"},
                    },
                    "required": ["path", "content"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "edit_file",
                "description": (
                    "Replace `old_string` with `new_string` exactly once in the named "
                    "file. Fails if old_string does not appear exactly once. Preserves "
                    "all whitespace and indentation. This is the SAFE way to edit."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "path": {"type": "string"},
                        "old_string": {"type": "string"},
                        "new_string": {"type": "string"},
                    },
                    "required": ["path", "old_string", "new_string"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "run_shell",
                "description": (
                    "Run a shell command in the workspace. Captures combined stdout+stderr. "
                    "Truncates output to 50_000 bytes. Default timeout 300 s. Use for "
                    "running tests, lint, git, flutter create, etc."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "command": {"type": "string"},
                        "timeout_sec": {"type": "integer", "description": "Default 300."},
                    },
                    "required": ["command"],
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "list_dir",
                "description": "List directory entries (non-recursive). Use to explore the repo.",
                "parameters": {
                    "type": "object",
                    "properties": {
                        "path": {"type": "string", "description": "Directory path (default workspace root)."},
                    },
                },
            },
        },
        {
            "type": "function",
            "function": {
                "name": "done",
                "description": (
                    "Signal that you have finished your task. Must be the LAST tool "
                    "call you make. The `exit_marker` field MUST be one of the "
                    "documented RALPH_* markers from your prompt (e.g. RALPH_ITER_OK, "
                    "RALPH_ITER_FAIL, RALPH_QUESTION, RALPH_ALL_DONE, "
                    "RALPH_ORACLE_OK, etc.). Include a one-line summary in "
                    "`summary`. After this tool is called, the agent process exits."
                ),
                "parameters": {
                    "type": "object",
                    "properties": {
                        "exit_marker": {
                            "type": "string",
                            "enum": list(EXIT_MARKERS),
                        },
                        "summary": {
                            "type": "string",
                            "description": "One-line human-readable summary of what you did.",
                        },
                    },
                    "required": ["exit_marker", "summary"],
                },
            },
        },
    ]


def _resolve(workspace: Path, path: str) -> Path:
    p = Path(path)
    if not p.is_absolute():
        p = workspace / p
    return p.resolve()


def t_read_file(workspace: Path, args: dict[str, Any]) -> str:
    path = _resolve(workspace, args["path"])
    offset = int(args.get("offset", 0))
    limit = int(args.get("limit", 200_000))
    if not path.exists():
        return f"ERROR: file not found: {path}"
    if not path.is_file():
        return f"ERROR: not a file: {path}"
    try:
        data = path.read_bytes()
    except Exception as e:
        return f"ERROR: read failed: {e}"
    chunk = data[offset : offset + limit]
    try:
        text = chunk.decode("utf-8", errors="replace")
    except Exception as e:
        return f"ERROR: decode failed: {e}"
    truncated = ""
    if offset + limit < len(data):
        truncated = f"\n\n[... file truncated; {len(data) - offset - limit} bytes remaining; ask for offset={offset + limit} to continue ...]"
    return f"[file: {path}, bytes {offset}-{offset + len(chunk)} of {len(data)}]\n{text}{truncated}"


def t_write_file(workspace: Path, args: dict[str, Any]) -> str:
    path = _resolve(workspace, args["path"])
    content = args["content"]
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
    except Exception as e:
        return f"ERROR: write failed: {e}"
    return f"OK: wrote {len(content)} chars to {path}"


def t_edit_file(workspace: Path, args: dict[str, Any]) -> str:
    path = _resolve(workspace, args["path"])
    old = args["old_string"]
    new = args["new_string"]
    if not path.exists():
        return f"ERROR: file not found: {path}"
    try:
        text = path.read_text(encoding="utf-8")
    except Exception as e:
        return f"ERROR: read failed: {e}"
    count = text.count(old)
    if count == 0:
        return f"ERROR: old_string not found in {path}. (file is {len(text)} chars; check whitespace/indentation)"
    if count > 1:
        return f"ERROR: old_string appears {count} times in {path}. Make it more unique (include more surrounding context)."
    new_text = text.replace(old, new, 1)
    try:
        path.write_text(new_text, encoding="utf-8")
    except Exception as e:
        return f"ERROR: write failed: {e}"
    return f"OK: replaced 1 occurrence in {path}"


def t_run_shell(workspace: Path, args: dict[str, Any]) -> str:
    command = args["command"]
    timeout = int(args.get("timeout_sec", 300))
    try:
        proc = subprocess.run(
            command,
            shell=True,
            cwd=str(workspace),
            capture_output=True,
            text=True,
            timeout=timeout,
        )
    except subprocess.TimeoutExpired:
        return f"ERROR: command timed out after {timeout} s\n[command: {command}]"
    except Exception as e:
        return f"ERROR: command failed to start: {e}"
    combined = proc.stdout + ("\n--- stderr ---\n" + proc.stderr if proc.stderr else "")
    if len(combined) > 50_000:
        combined = combined[:50_000] + f"\n\n[... output truncated; {len(combined) - 50_000} bytes hidden ...]"
    return f"[exit: {proc.returncode}]\n{combined}"


def t_list_dir(workspace: Path, args: dict[str, Any]) -> str:
    path = _resolve(workspace, args.get("path", "."))
    if not path.exists():
        return f"ERROR: not found: {path}"
    if not path.is_dir():
        return f"ERROR: not a directory: {path}"
    try:
        entries = sorted(path.iterdir(), key=lambda p: (not p.is_dir(), p.name.lower()))
    except Exception as e:
        return f"ERROR: list failed: {e}"
    lines = []
    for e in entries[:500]:
        kind = "d" if e.is_dir() else "f"
        size = e.stat().st_size if e.is_file() else 0
        lines.append(f"{kind}  {e.name:60s}  {size:>10d}" if kind == "f" else f"{kind}  {e.name}/")
    if len(entries) > 500:
        lines.append(f"... ({len(entries) - 500} more entries truncated)")
    return f"[dir: {path}]\n" + "\n".join(lines)


TOOL_IMPL = {
    "read_file": t_read_file,
    "write_file": t_write_file,
    "edit_file": t_edit_file,
    "run_shell": t_run_shell,
    "list_dir": t_list_dir,
    # `done` is special-cased — it's not in TOOL_IMPL because it terminates the loop.
}


# --------------------------------------------------------------------------- #
# OpenAI Chat Completions client (stdlib only — no requests dependency)
# --------------------------------------------------------------------------- #


def _make_ssl_context(insecure: bool) -> ssl.SSLContext | None:
    if not insecure:
        return None
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    return ctx


# --------------------------------------------------------------------------- #
# Reliability — exponential-backoff retry + automatic model failover
# (Oracle Prime PRD §4.8.1 / §4.8.2, T6c).
#
# Two DISTINCT problems handled here, both shared by the worker/oracle/Prime
# calls because they all go through this one HTTP seam:
#   §4.8.1 retry   — a transient 429 (rate-limit, has Retry-After) or 5xx must NOT
#                    count as a hard failure; back off and retry the SAME model.
#   §4.8.2 failover — a dead-pool 429 ("no live workers for model", NO Retry-After)
#                    means THIS model's worker pool is down; retrying it is futile,
#                    so after exhausting its per-model retry budget, advance to the
#                    next sibling in `fallback_models` (same key, same base-url).
#
# Discrimination (PRD §4.8.2 table — do NOT failover on the wrong signal):
#   429 + Retry-After          → retry, NEVER failover (rate-limit, will recover)
#   429 "no live workers"      → retry per-model budget, THEN failover (pool down)
#   5xx                        → retry, NEVER failover (transient, not model-specific)
#   401/403/4xx (non-429)      → NEVER retry, NEVER failover (permanent / same key)
#   network fault (DNS/refused)→ NEVER retry, NEVER failover (hits all models)
# --------------------------------------------------------------------------- #

RETRY_MAX_ATTEMPTS = 4      # per-model transient-retry budget (§4.8.1)
RETRY_BACKOFF_CAP_SEC = 30  # exponential backoff ceiling


class ChatHTTPError(RuntimeError):
    """An HTTP error response from the chat endpoint (status + body captured)."""

    def __init__(self, status: int, body: str, retry_after: str | None = None) -> None:
        self.status = status
        self.body = body
        self.retry_after = retry_after
        # Keep the legacy message shape so callers that string-match the body
        # (e.g. the temperature-deprecation retry in run_agent) still work.
        super().__init__(f"HTTP {status} from endpoint: {body}")


class ChatNetworkError(RuntimeError):
    """A network-layer failure (DNS / connection refused / timeout)."""

    def __init__(self, reason: Any) -> None:
        self.reason = reason
        super().__init__(f"Network error reaching endpoint: {reason}")


def _backoff_sleep(seconds: float) -> None:
    """Indirection point so tests can monkeypatch the sleep to a no-op."""
    time.sleep(seconds)


def _retry_delay(retry_after: str | None, attempt: int) -> float:
    """Honor a Retry-After header when present; else exponential backoff
    (2s, 4s, 8s, …) capped at RETRY_BACKOFF_CAP_SEC."""
    if retry_after is not None:
        try:
            return min(float(retry_after), float(RETRY_BACKOFF_CAP_SEC))
        except (TypeError, ValueError):
            pass
    return float(min(2 ** attempt, RETRY_BACKOFF_CAP_SEC))


def _is_dead_pool(body: str) -> bool:
    """A 429 whose body says the model's worker pool is empty (§4.8.2)."""
    return "no live workers" in (body or "").lower()


def _chat_complete_once(
    endpoint: str,
    api_key: str,
    model: str,
    messages: list[dict[str, Any]],
    tools: list[dict[str, Any]],
    max_tokens: int,
    temperature: float,
    insecure: bool,
) -> dict[str, Any]:
    """Make ONE non-streaming Chat Completions API call. Returns parsed JSON.
    Raises ChatHTTPError on an HTTP error status, ChatNetworkError on a network
    fault — so the retry/failover layer can discriminate by signal."""
    payload: dict[str, Any] = {
        "model": model,
        "messages": messages,
        "tools": tools,
        "max_tokens": max_tokens,
        "stream": False,
    }
    # Some Anthropic models (opus-4.x) reject `temperature` as deprecated.
    # Only include it when the caller explicitly set a non-default value.
    if temperature is not None and temperature >= 0:
        payload["temperature"] = temperature
    body = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        url=f"{endpoint.rstrip('/')}/chat/completions",
        data=body,
        method="POST",
        headers={
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
        },
    )
    ctx = _make_ssl_context(insecure)
    # API-CALL LIVENESS HEARTBEAT (2026-06-07): urlopen() is fully blocking; a
    # cold bridge worker can take 30-200s to first byte with ZERO log output, so
    # the loop's byte-growth hang-watchdog would false-kill the iter mid-call.
    # Emit an unconditional liveness line to stderr (-> agent.log) every
    # API_HEARTBEAT_SEC so the watchdog sees the iter is alive.
    _api_hb_stop = threading.Event()
    _api_hb_start = time.time()

    def _api_heartbeat() -> None:
        while not _api_hb_stop.wait(API_HEARTBEAT_SEC):
            _waited = int(time.time() - _api_hb_start)
            sys.stderr.write(
                f"[runner] waiting on model API "
                f"(model='{model}', {_waited}s elapsed, timeout {REQUEST_TIMEOUT_SEC}s)\n"
            )
            sys.stderr.flush()

    _api_hb = threading.Thread(target=_api_heartbeat, daemon=True)
    _api_hb.start()
    try:
        with urllib.request.urlopen(req, timeout=REQUEST_TIMEOUT_SEC, context=ctx) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as e:
        err_body = e.read().decode("utf-8", errors="replace")
        retry_after = None
        try:
            retry_after = e.headers.get("Retry-After")
        except Exception:
            retry_after = None
        raise ChatHTTPError(e.code, err_body, retry_after) from None
    except urllib.error.URLError as e:
        raise ChatNetworkError(e.reason) from None
    finally:
        _api_hb_stop.set()
        _api_hb.join(timeout=2)


def chat_complete(
    endpoint: str,
    api_key: str,
    model: str,
    messages: list[dict[str, Any]],
    tools: list[dict[str, Any]],
    max_tokens: int,
    temperature: float,
    insecure: bool,
    fallback_models: list[str] | None = None,
    max_retries: int = RETRY_MAX_ATTEMPTS,
) -> dict[str, Any]:
    """Chat Completions call WITH transient-retry (§4.8.1) + model failover
    (§4.8.2). Tries `[model] + fallback_models` in order; each model gets its own
    retry budget. Returns the first successful response. A request that succeeds
    after retries is a SUCCESS (no exception) — only an exhausted try-list raises,
    so the driver counts at most ONE failure no matter how many models/retries
    were attempted. Network faults and permanent (auth/bad-request) errors bubble
    up immediately without failover."""
    try_list = [model] + [m for m in (fallback_models or []) if m and m.strip()]
    last_exc: Exception | None = None

    for idx, m in enumerate(try_list):
        is_last_model = idx == len(try_list) - 1
        attempt = 0
        while True:
            try:
                return _chat_complete_once(
                    endpoint, api_key, m, messages, tools, max_tokens, temperature, insecure
                )
            except ChatNetworkError:
                # Network faults hit every model equally — never retry, never
                # failover (PRD §4.8.2). Bubble up immediately = one failure.
                raise
            except ChatHTTPError as e:
                last_exc = e
                retryable = e.status == 429 or 500 <= e.status <= 599
                if not retryable:
                    # 401/403/400/other 4xx — permanent; never retry/failover.
                    raise
                dead_pool = (
                    e.status == 429 and e.retry_after is None and _is_dead_pool(e.body)
                )
                attempt += 1
                if attempt <= max_retries:
                    Log.info(
                        f"transient HTTP {e.status} from '{m}' "
                        f"(retry {attempt}/{max_retries}, dead_pool={dead_pool})"
                    )
                    _backoff_sleep(_retry_delay(e.retry_after, attempt))
                    continue
                # Per-model budget exhausted. Failover ONLY on a dead-pool 429 and
                # only if a sibling remains; plain rate-limit / 5xx do NOT failover.
                if dead_pool and not is_last_model:
                    Log.info(f"model '{m}' dead pool — failing over to next sibling")
                    break  # advance to the next model in try_list
                raise  # no failover applicable, or no siblings left

    # try_list is never empty (always has the primary), so a break can only happen
    # when a sibling follows; this is reached only if the list somehow drained.
    if last_exc is not None:
        raise last_exc
    raise RuntimeError("chat_complete: empty model try-list")


# --------------------------------------------------------------------------- #
# Main agent loop
# --------------------------------------------------------------------------- #


def trim_long(s: str, n: int = 200) -> str:
    s = s.replace("\n", " ⏎ ")
    return s if len(s) <= n else s[:n] + " …"


def run_agent(
    prompt: str,
    workspace: Path,
    endpoint: str,
    api_key: str,
    model: str,
    max_rounds: int,
    max_tokens: int,
    temperature: float,
    insecure: bool,
    env_passthrough: dict[str, str],
    fallback_models: list[str] | None = None,
) -> int:
    """Run the tool-calling loop. Returns process exit code."""
    # Build the system message: re-state the agent's purpose + env. The user's
    # actual prompt is the first user message.
    system_msg = (
        "You are an autonomous coding agent running ONE iteration of a Ralph loop. "
        "Follow the user's prompt strictly. Use the provided tools to read, edit, "
        "and run shell commands. When you have finished (success OR failure OR "
        "raised a question), you MUST call the `done` tool with the appropriate "
        "RALPH_* exit_marker. Do NOT print clarification requests; if you cannot "
        "proceed, follow the prompt's question-raising protocol and exit "
        "RALPH_QUESTION via the done tool.\n\n"
        f"Workspace: {workspace}\n"
    )
    # If the driver passed Ralph-specific env vars, expose them in the system msg.
    if env_passthrough:
        env_lines = "\n".join(f"  {k}={v}" for k, v in env_passthrough.items())
        system_msg += f"\nRelevant environment:\n{env_lines}\n"

    messages: list[dict[str, Any]] = [
        {"role": "system", "content": system_msg},
        {"role": "user", "content": prompt},
    ]
    tools = tool_specs(workspace)

    final_text = ""
    exit_marker_called: str | None = None

    for round_num in range(1, max_rounds + 1):
        Log.info(f"round {round_num}: calling API ({len(messages)} msgs)")
        t0 = time.time()
        try:
            resp = chat_complete(
                endpoint=endpoint,
                api_key=api_key,
                model=model,
                messages=messages,
                tools=tools,
                max_tokens=max_tokens,
                temperature=temperature,
                insecure=insecure,
                fallback_models=fallback_models,
            )
        except Exception as e:
            err_str = str(e)
            # Handle deprecated-temperature error by retrying without it.
            if "temperature" in err_str.lower() and "deprecat" in err_str.lower():
                Log.info(f"round {round_num}: server rejects temperature; retrying without it")
                try:
                    resp = chat_complete(
                        endpoint=endpoint,
                        api_key=api_key,
                        model=model,
                        messages=messages,
                        tools=tools,
                        max_tokens=max_tokens,
                        temperature=-1.0,  # signal: omit field
                        insecure=insecure,
                        fallback_models=fallback_models,
                    )
                    # Stick with no-temp for the rest of the loop.
                    temperature = -1.0
                except Exception as e2:
                    Log.err(f"API retry (no-temp) also failed at round {round_num}: {e2}")
                    print(f"\n[RUNNER FATAL] API call failed: {e2}", flush=True)
                    return 2
            else:
                Log.err(f"API call failed at round {round_num}: {e}")
                time.sleep(5)
                try:
                    resp = chat_complete(
                        endpoint=endpoint,
                        api_key=api_key,
                        model=model,
                        messages=messages,
                        tools=tools,
                        max_tokens=max_tokens,
                        temperature=temperature,
                        insecure=insecure,
                        fallback_models=fallback_models,
                    )
                except Exception as e2:
                    Log.err(f"API retry also failed at round {round_num}: {e2}")
                    print(f"\n[RUNNER FATAL] API unreachable: {e2}", flush=True)
                    return 2

        dt = time.time() - t0
        choice = resp["choices"][0]
        msg = choice["message"]
        usage = resp.get("usage", {})
        Log.info(
            f"round {round_num}: finish={choice.get('finish_reason')} "
            f"tokens={usage.get('total_tokens')} dt={dt:.1f}s"
        )

        # Append the assistant message to history.
        # NOTE: some providers omit `content` when only tool_calls are present.
        assistant_record: dict[str, Any] = {
            "role": "assistant",
            "content": msg.get("content") or "",
        }
        if "tool_calls" in msg and msg["tool_calls"]:
            assistant_record["tool_calls"] = msg["tool_calls"]
        messages.append(assistant_record)

        if msg.get("content"):
            final_text = msg["content"]

        tool_calls = msg.get("tool_calls") or []

        if not tool_calls:
            # No tool call this round = model is done talking.
            # If it didn't call `done`, we treat as failure: print whatever text
            # it returned (which may contain an inline RALPH_* marker) and exit.
            Log.info("no tool calls; agent emitted plain text and stopped")
            break

        # Execute each tool call and append its result.
        for tc in tool_calls:
            fn = tc.get("function", {})
            name = fn.get("name", "")
            raw_args = fn.get("arguments", "{}")
            try:
                # Lenient: tolerate shell/regex backslash escapes (\| \. \d) in
                # the tool args that strict json rejects (incident 2026-06-07).
                args = _lenient_json_loads(raw_args) if isinstance(raw_args, str) else raw_args
            except Exception as e:
                args = {}
                err_result = f"ERROR: invalid JSON args: {e} | raw: {raw_args[:500]}"
                Log.info(f"  tool {name} got bad args: {trim_long(raw_args)}")
                messages.append(
                    {
                        "role": "tool",
                        "tool_call_id": tc["id"],
                        "content": err_result,
                    }
                )
                continue

            Log.info(f"  tool {name}({trim_long(json.dumps(args))})")

            if name == "done":
                # Terminal tool. Capture marker, ack it, then exit the loop.
                marker = args.get("exit_marker", "")
                summary = args.get("summary", "")
                if marker not in EXIT_MARKERS:
                    err = (
                        f"ERROR: exit_marker '{marker}' is not in {EXIT_MARKERS}. "
                        "Call done() again with a valid marker."
                    )
                    Log.info(f"  done: invalid marker '{marker}', asking model to retry")
                    messages.append(
                        {"role": "tool", "tool_call_id": tc["id"], "content": err}
                    )
                    continue
                exit_marker_called = marker
                ack = f"OK: marker={marker} summary={summary}"
                messages.append({"role": "tool", "tool_call_id": tc["id"], "content": ack})
                # Print marker + summary so the bash driver can grep stdout.
                print(f"\n{marker}", flush=True)
                if summary:
                    print(f"# summary: {summary}", flush=True)
                return 0

            impl = TOOL_IMPL.get(name)
            if not impl:
                result = f"ERROR: unknown tool '{name}'"
            else:
                try:
                    result = impl(workspace, args)
                except Exception as e:
                    result = f"ERROR: tool {name} raised: {e}"

            # Truncate tool results too — the model doesn't need 100KB+ blobs.
            if len(result) > 80_000:
                result = result[:80_000] + f"\n[... result truncated; {len(result) - 80_000} bytes hidden ...]"

            messages.append(
                {"role": "tool", "tool_call_id": tc["id"], "content": result}
            )

        # Loop and let the model see the tool results.

    # If we fall out here, either max_rounds hit or model stopped without `done`.
    if exit_marker_called is None:
        # Try to extract a marker from the last text the model emitted.
        for m in EXIT_MARKERS:
            if m in final_text:
                print(f"\n{m}", flush=True)
                Log.info(f"extracted marker {m} from final assistant text (no done tool call)")
                return 0
        Log.err(f"agent stopped after {round_num} rounds without calling done()")
        print(f"\n[RUNNER FAIL] No exit marker; last text:\n{final_text[:2000]}", flush=True)
        return 1
    return 0


# --------------------------------------------------------------------------- #
# CLI entry point
# --------------------------------------------------------------------------- #


def main() -> int:
    p = argparse.ArgumentParser(description="Ralph loop runner (OpenAI-compatible tool agent)")
    p.add_argument("--prompt-file", required=True, help="Path to the prompt markdown.")
    p.add_argument("--workspace", default=".", help="Workspace dir (default: cwd).")
    p.add_argument("--endpoint", default=os.environ.get("RALPH_ENDPOINT", DEFAULT_ENDPOINT))
    p.add_argument("--api-key", default=os.environ.get("RALPH_API_KEY"))
    p.add_argument("--model", default=os.environ.get("RALPH_MODEL", DEFAULT_MODEL))
    p.add_argument("--max-rounds", type=int, default=DEFAULT_MAX_ROUNDS)
    p.add_argument("--max-tokens", type=int, default=DEFAULT_MAX_TOKENS)
    p.add_argument("--temperature", type=float, default=DEFAULT_TEMPERATURE)
    p.add_argument("--insecure", action="store_true", help="Accept self-signed TLS.")
    p.add_argument(
        "--fallback-models",
        default=os.environ.get("RALPH_FALLBACK_MODELS", ""),
        help="CSV of sibling model strings tried (in order) when the primary "
        "exhausts its retry budget on a dead-pool 429 (Oracle Prime PRD §4.8.2).",
    )
    p.add_argument("--verbose", action="store_true")
    args = p.parse_args()

    Log.enabled = args.verbose

    if not args.api_key:
        Log.err("--api-key is required (or set RALPH_API_KEY env var)")
        return 2

    workspace = Path(args.workspace).resolve()
    if not workspace.is_dir():
        Log.err(f"workspace dir not found: {workspace}")
        return 2

    prompt_path = Path(args.prompt_file)
    if not prompt_path.exists():
        Log.err(f"prompt file not found: {prompt_path}")
        return 2
    prompt = prompt_path.read_text(encoding="utf-8")

    # Auto-enable insecure when targeting localhost (9router uses self-signed cert).
    insecure = args.insecure or ("localhost" in args.endpoint) or ("127.0.0.1" in args.endpoint)

    # Pass through RALPH_* env vars to the agent so the oracle can find its question file etc.
    env_passthrough = {k: v for k, v in os.environ.items() if k.startswith("RALPH_") and k not in ("RALPH_API_KEY",)}

    Log.info(f"workspace={workspace}")
    Log.info(f"endpoint={args.endpoint} model={args.model} insecure={insecure}")
    fallback_models = [m.strip() for m in (args.fallback_models or "").split(",") if m.strip()]
    Log.info(f"max_rounds={args.max_rounds} max_tokens={args.max_tokens}")
    if fallback_models:
        Log.info(f"fallback_models={fallback_models}")

    return run_agent(
        prompt=prompt,
        workspace=workspace,
        endpoint=args.endpoint,
        api_key=args.api_key,
        model=args.model,
        max_rounds=args.max_rounds,
        max_tokens=args.max_tokens,
        temperature=args.temperature,
        insecure=insecure,
        env_passthrough=env_passthrough,
        fallback_models=fallback_models,
    )


if __name__ == "__main__":
    sys.exit(main())
