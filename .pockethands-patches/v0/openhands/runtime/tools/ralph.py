"""MCP tool wrappers for the server-side Ralph autonomous-loop API (T-RP-J7).

PocketHands Phase J — the eleven tools from PRD §8.2 that the OpenHands
runtime agent invokes when a Ralph microagent (PRD §8.1) routes a `/ralph*`
command:

  6 core   — ralph_start, ralph_status, ralph_progress, ralph_stream,
             ralph_stop, ralph_answer
  4 queue  — ralph_queue_list, ralph_queue_add, ralph_queue_remove,
             ralph_queue_clear
  1 review — ralph_review

Each tool is a thin async wrapper over the matching `/api/v1/ralph/...` REST
endpoint (`openhands.server.routes.ralph`, T-RP-J6) — agent → tool → REST →
supervisor → bash. No loop logic is reimplemented here.

Design notes
------------
* **Per-project invariant (PRD §8.2).** Every tool resolves `project_id` from
  the conversation context via `get_current_project_id()`. It is *never* a
  user-facing argument — this mirrors the Cursor skill's "always derived from
  ``$PWD``" rule and stops the agent from writing to the wrong project's queue.
* **Testability.** All HTTP I/O goes through a pluggable `RalphHttpClient`.
  The default (`HttpxRalphClient`) talks to the live server; unit/integration
  tests inject a recording or `TestClient`-backed fake via
  `configure_http_client()` so no WSL / tmux / live server is needed.
* **Error surface.** Non-2xx responses are returned as a dict carrying an
  ``error`` key and ``_http_status`` (rather than raised) so a microagent can
  branch on them — e.g. `/ralph-stream`'s 404/429 edge cases (PRD §8.1.3).
  Transport failures (connection refused, DNS) raise `RalphToolError`.
"""
from __future__ import annotations

import json
import os
from typing import Any, AsyncIterator, Callable, Optional

#: Default base URL of the Ralph REST API (PRD §8.2). Overridable via the
#: ``RALPH_API_BASE`` env var (the integration tests point it at a TestClient).
RALPH_API_BASE_DEFAULT = 'http://localhost:8080/api/v1/ralph'

#: Env var the default project resolver reads.
PROJECT_ID_ENV = 'OPENHANDS_PROJECT_ID'


class RalphToolError(RuntimeError):
    """Raised for unrecoverable tool failures (no project context, transport
    error). HTTP-status errors are returned as dicts, not raised — see module
    docstring."""


def _api_base() -> str:
    return os.environ.get('RALPH_API_BASE', RALPH_API_BASE_DEFAULT).rstrip('/')


# --------------------------------------------------------------------------
# Project-id resolution (PRD §8.2 per-project invariant)
# --------------------------------------------------------------------------

def _default_project_resolver() -> Optional[str]:
    value = os.environ.get(PROJECT_ID_ENV)
    return value.strip() if value and value.strip() else None


_project_resolver: Callable[[], Optional[str]] = _default_project_resolver


def configure_project_resolver(resolver: Callable[[], Optional[str]]) -> None:
    """Install the callable that maps the current conversation → project_id.

    The OpenHands runtime wires this to its conversation context at startup;
    tests use it to pin a deterministic project id.
    """
    global _project_resolver
    _project_resolver = resolver


def get_current_project_id() -> str:
    """Resolve the current project id, or raise `RalphToolError` if unknown.

    Never sourced from a tool argument — see the per-project invariant in the
    module docstring.
    """
    project_id = _project_resolver()
    if not project_id:
        raise RalphToolError(
            'no current project_id — the conversation has no project context '
            f'(set {PROJECT_ID_ENV} or call configure_project_resolver)'
        )
    return project_id


# --------------------------------------------------------------------------
# HTTP client abstraction
# --------------------------------------------------------------------------

def _wrap_result(status_code: int, body: Any) -> dict:
    """Normalise an HTTP response into a dict the agent can branch on."""
    if isinstance(body, dict):
        result = dict(body)
    else:
        result = {'result': body}
    if status_code >= 400:
        result.setdefault('error', 'http_error')
        result['_http_status'] = status_code
    return result


def parse_sse_block(block: str) -> Optional[dict]:
    """Parse one SSE frame (text between blank lines) into `{event, data}`.

    Returns ``None`` for an empty/comment-only block. `data` is JSON-decoded
    when possible, else kept as the raw string.
    """
    block = block.strip('\n')
    if not block.strip():
        return None
    event = 'message'
    data_lines: list[str] = []
    for line in block.splitlines():
        if line.startswith(':'):  # SSE comment / heartbeat colon-line
            continue
        if line.startswith('event:'):
            event = line[len('event:'):].strip()
        elif line.startswith('data:'):
            data_lines.append(line[len('data:'):].lstrip())
    if not data_lines and event == 'message':
        return None
    raw = '\n'.join(data_lines)
    try:
        data: Any = json.loads(raw) if raw else {}
    except (ValueError, TypeError):
        data = raw
    return {'event': event, 'data': data}


class HttpxRalphClient:
    """Default `RalphHttpClient` — talks to the live server over httpx.

    `httpx` is imported lazily so this module imports cleanly in environments
    that only run the injected-fake tests (e.g. a Mac Ralph iter).
    """

    def __init__(self, base: Optional[str] = None, timeout: float = 30.0) -> None:
        self._base = (base or _api_base()).rstrip('/')
        self._timeout = timeout

    def _httpx(self):  # pragma: no cover - thin import shim
        try:
            import httpx
        except ImportError as exc:  # pragma: no cover
            raise RalphToolError(
                'httpx is required for the default Ralph HTTP client'
            ) from exc
        return httpx

    async def get(self, path: str, params: dict) -> dict:
        httpx = self._httpx()
        try:
            async with httpx.AsyncClient(timeout=self._timeout) as client:
                resp = await client.get(self._base + path, params=params)
                return _wrap_result(resp.status_code, _safe_json(resp))
        except httpx.HTTPError as exc:  # pragma: no cover - transport error
            raise RalphToolError(f'GET {path} failed: {exc}') from exc

    async def post(self, path: str, body: dict) -> dict:
        httpx = self._httpx()
        try:
            async with httpx.AsyncClient(timeout=self._timeout) as client:
                resp = await client.post(self._base + path, json=body)
                return _wrap_result(resp.status_code, _safe_json(resp))
        except httpx.HTTPError as exc:  # pragma: no cover - transport error
            raise RalphToolError(f'POST {path} failed: {exc}') from exc

    async def get_sse(
        self, path: str, params: dict
    ) -> AsyncIterator[dict]:
        """Open an SSE stream, yielding one `{event, data}` dict per frame."""
        httpx = self._httpx()
        try:
            async with httpx.AsyncClient(timeout=None) as client:
                async with client.stream(
                    'GET', self._base + path, params=params
                ) as resp:
                    if resp.status_code >= 400:
                        await resp.aread()
                        yield {
                            'event': 'error',
                            'data': _wrap_result(
                                resp.status_code, _safe_json(resp)
                            ),
                        }
                        return
                    block: list[str] = []
                    async for line in resp.aiter_lines():
                        if line == '':
                            frame = parse_sse_block('\n'.join(block))
                            block = []
                            if frame is not None:
                                yield frame
                        else:
                            block.append(line)
                    if block:
                        frame = parse_sse_block('\n'.join(block))
                        if frame is not None:
                            yield frame
        except httpx.HTTPError as exc:  # pragma: no cover - transport error
            raise RalphToolError(f'GET(SSE) {path} failed: {exc}') from exc


def _safe_json(resp: Any) -> Any:
    try:
        return resp.json()
    except (ValueError, TypeError):  # pragma: no cover - non-JSON body
        return {'raw': getattr(resp, 'text', '')}


_client: Optional[Any] = None


def configure_http_client(client: Any) -> None:
    """Install the process-wide `RalphHttpClient` (tests inject a fake)."""
    global _client
    _client = client


def _get_client() -> Any:
    global _client
    if _client is None:
        _client = HttpxRalphClient()
    return _client


# --------------------------------------------------------------------------
# The eleven tools (PRD §8.2)
# --------------------------------------------------------------------------

async def ralph_start(
    prd_markdown: str,
    branch_suffix: str = '',
    model_override: Optional[str] = None,
) -> dict:
    """Start a Ralph loop on the current project. Returns the loop_id and
    tracker summary. `prd_markdown` is the base64-encoded PRD file."""
    return await _get_client().post(
        '/start',
        {
            'project_id': get_current_project_id(),
            'prd_markdown': prd_markdown,
            'branch_suffix': branch_suffix,
            'model_override': model_override,
        },
    )


async def ralph_status() -> dict:
    """Lightweight status poll for the active Ralph loop (or `no_loop`).
    Cheap — use for "is it still going?"; backs the dashboard tile."""
    return await _get_client().get(
        '/status', {'project_id': get_current_project_id()}
    )


async def ralph_progress() -> dict:
    """Rich morning-after report — tracker, recent activity, questions +
    oracle answers, failed iters with lessons, hangs, sentinel verdicts,
    commit log, attention items. Backs `/ralph-progress`."""
    return await _get_client().get(
        '/progress', {'project_id': get_current_project_id()}
    )


async def ralph_stream(
    duration_sec: int = 120,
    interval_sec: int = 3,
    lines: int = 80,
) -> AsyncIterator[dict]:
    """Open a continuous SSE stream of the running iter's live tmux pane
    (read-only). Yields `header`/`lines`/`footer`/`rollover`/`heartbeat`/
    `extension`/`end` events as they arrive — already diffed server-side, so
    no client dedup. Backs `/ralph-stream`."""
    client = _get_client()
    async for event in client.get_sse(
        '/stream',
        {
            'project_id': get_current_project_id(),
            'duration_sec': duration_sec,
            'interval_sec': interval_sec,
            'lines': lines,
        },
    ):
        yield event


async def ralph_stop(graceful: bool = True) -> dict:
    """Stop the active Ralph loop on the current project."""
    return await _get_client().post(
        '/stop',
        {'project_id': get_current_project_id(), 'graceful': graceful},
    )


async def ralph_answer(question_id: str, answer_markdown: str) -> dict:
    """Answer a paused oracle question, resuming the loop."""
    return await _get_client().post(
        '/answer',
        {
            'project_id': get_current_project_id(),
            'question_id': question_id,
            'answer_markdown': answer_markdown,
        },
    )


async def ralph_queue_list() -> dict:
    """List PRDs queued on the current project. Backs `/ralph-queue` and
    `/ralph-queue-list`."""
    return await _get_client().get(
        '/queue', {'project_id': get_current_project_id()}
    )


async def ralph_queue_add(
    prd_markdown: str,
    prd_filename: str,
    init_args: Optional[list[str]] = None,
) -> dict:
    """Append a PRD (base64) to the END of the current project's queue. It
    runs when the active loop finishes cleanly. Backs `/ralph-queue-add`."""
    return await _get_client().post(
        '/queue/add',
        {
            'project_id': get_current_project_id(),
            'prd_markdown': prd_markdown,
            'prd_filename': prd_filename,
            'init_args': list(init_args or []),
        },
    )


async def ralph_queue_remove(target: str) -> dict:
    """Remove one entry from the current project's queue. `target` is a
    1-based position (e.g. "1") or a full entry id. Backs
    `/ralph-queue-remove`."""
    return await _get_client().post(
        '/queue/remove',
        {'project_id': get_current_project_id(), 'target': target},
    )


async def ralph_queue_clear() -> dict:
    """Clear ALL pending entries from the current project's queue. Does not
    affect the running loop. Backs `/ralph-queue-clear`."""
    return await _get_client().post(
        '/queue/clear', {'project_id': get_current_project_id()}
    )


async def ralph_review(archive_slug: Optional[str] = None) -> dict:
    """Report on an ARCHIVED Ralph run. With no slug, returns the list of
    available archives; with a slug, returns the `ralph_progress()` shape
    pointed at that archive. Backs `/ralph-review`."""
    params: dict[str, str] = {'project_id': get_current_project_id()}
    if archive_slug:
        params['archive'] = archive_slug
    return await _get_client().get('/review', params)


# --------------------------------------------------------------------------
# Tool registry — specs + registration
# --------------------------------------------------------------------------

def _obj(properties: dict, required: list[str]) -> dict:
    return {
        'type': 'object',
        'properties': properties,
        'required': required,
        'additionalProperties': False,
    }


#: MCP tool specifications (PRD §8.2). `project_id` is intentionally absent
#: from every input schema — it is auto-resolved, never user-supplied.
RALPH_TOOL_SPECS: list[dict] = [
    {
        'name': 'ralph_start',
        'description': ralph_start.__doc__,
        'inputSchema': _obj(
            {
                'prd_markdown': {
                    'type': 'string',
                    'description': 'base64-encoded PRD markdown file',
                },
                'branch_suffix': {'type': 'string'},
                'model_override': {'type': ['string', 'null']},
            },
            ['prd_markdown'],
        ),
    },
    {
        'name': 'ralph_status',
        'description': ralph_status.__doc__,
        'inputSchema': _obj({}, []),
    },
    {
        'name': 'ralph_progress',
        'description': ralph_progress.__doc__,
        'inputSchema': _obj({}, []),
    },
    {
        'name': 'ralph_stream',
        'description': ralph_stream.__doc__,
        'inputSchema': _obj(
            {
                'duration_sec': {'type': 'integer', 'minimum': 30,
                                 'maximum': 3600},
                'interval_sec': {'type': 'integer', 'minimum': 2,
                                 'maximum': 10},
                'lines': {'type': 'integer', 'minimum': 20, 'maximum': 200},
            },
            [],
        ),
    },
    {
        'name': 'ralph_stop',
        'description': ralph_stop.__doc__,
        'inputSchema': _obj({'graceful': {'type': 'boolean'}}, []),
    },
    {
        'name': 'ralph_answer',
        'description': ralph_answer.__doc__,
        'inputSchema': _obj(
            {
                'question_id': {'type': 'string'},
                'answer_markdown': {'type': 'string'},
            },
            ['question_id', 'answer_markdown'],
        ),
    },
    {
        'name': 'ralph_queue_list',
        'description': ralph_queue_list.__doc__,
        'inputSchema': _obj({}, []),
    },
    {
        'name': 'ralph_queue_add',
        'description': ralph_queue_add.__doc__,
        'inputSchema': _obj(
            {
                'prd_markdown': {
                    'type': 'string',
                    'description': 'base64-encoded PRD markdown file',
                },
                'prd_filename': {'type': 'string'},
                'init_args': {'type': 'array', 'items': {'type': 'string'}},
            },
            ['prd_markdown', 'prd_filename'],
        ),
    },
    {
        'name': 'ralph_queue_remove',
        'description': ralph_queue_remove.__doc__,
        'inputSchema': _obj({'target': {'type': 'string'}}, ['target']),
    },
    {
        'name': 'ralph_queue_clear',
        'description': ralph_queue_clear.__doc__,
        'inputSchema': _obj({}, []),
    },
    {
        'name': 'ralph_review',
        'description': ralph_review.__doc__,
        'inputSchema': _obj({'archive_slug': {'type': ['string', 'null']}},
                            []),
    },
]

#: name → coroutine/async-generator function, for direct dispatch.
RALPH_TOOLS: dict[str, Callable[..., Any]] = {
    'ralph_start': ralph_start,
    'ralph_status': ralph_status,
    'ralph_progress': ralph_progress,
    'ralph_stream': ralph_stream,
    'ralph_stop': ralph_stop,
    'ralph_answer': ralph_answer,
    'ralph_queue_list': ralph_queue_list,
    'ralph_queue_add': ralph_queue_add,
    'ralph_queue_remove': ralph_queue_remove,
    'ralph_queue_clear': ralph_queue_clear,
    'ralph_review': ralph_review,
}


def register_ralph_tools(registry: Any) -> list[str]:
    """Register all eleven Ralph tools into the OpenHands runtime tool
    registry.

    Tolerant of the registry's exact API — supports an object exposing
    ``register_tool(spec, fn)``, one exposing ``register(name, fn, spec)``,
    or a `MutableMapping` (``registry[name] = fn``). Returns the registered
    tool names. Idempotent at the data level — the same specs/functions are
    re-registered on a repeat call.
    """
    registered: list[str] = []
    for spec in RALPH_TOOL_SPECS:
        name = spec['name']
        fn = RALPH_TOOLS[name]
        if hasattr(registry, 'register_tool'):
            registry.register_tool(spec, fn)
        elif hasattr(registry, 'register'):
            registry.register(name, fn, spec)
        elif hasattr(registry, '__setitem__'):
            registry[name] = fn
        else:
            raise RalphToolError(
                f'unsupported tool registry type: {type(registry)!r}'
            )
        registered.append(name)
    return registered
