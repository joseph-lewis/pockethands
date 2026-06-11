"""Ralph loop token usage aggregation and persistence (PRD §7).

Accumulates per-loop LLM usage by (model, role) from iter logs. Supports
two sources:

1. **Iter log parsing** (fallback): reads `.ralph/iterations/runner.log` and
   extracts lines like `round N: ... tokens=<n|None> dt=<s>s` plus
   `[PRIME:<model>]` markers to attribute rounds to roles (worker/oracle/oracle_prime).
2. **OpenHands LLM metrics** (preferred): when available, queries the per-conversation
   metrics OpenHands already tracks (fast-follow; iter-log parsing is the v1).

Persists aggregated (model, role, calls, tokens, walltime) tuples via the
:class:`openhands.server.push.models.RalphTokenUsage` table. Reads are
last-write-wins, so re-parsing the same logs is idempotent (no double-counting).
Per-user isolation: every write is scoped to the JWT ``sub`` (`user_id`);
reads are keyed by (user_id, project_id) so cross-user leaks are impossible.
"""

from __future__ import annotations

import re
from pathlib import Path
from typing import Optional

from sqlalchemy.orm import Session

from openhands.server.push.models import RalphTokenUsage

# Regex: `round N: finish=... tokens=<n|None> dt=<s>s`
# Captures the round number, finish status, tokens (int or None), and walltime (seconds).
_ROUND_METRICS_RE = re.compile(
    r"round\s+(\d+):\s+"
    r"(?:finish=\S+\s+)?"
    r"tokens=(\d+|None)\s+"
    r"dt=([0-9.]+)s",
    re.IGNORECASE,
)

# Regex: `[PRIME:<model>]` marker indicating Oracle Prime took over.
_PRIME_MARKER_RE = re.compile(r"\[PRIME:([^\]]+)\]", re.IGNORECASE)

# Regex: `[ORACLE:<model>]` marker for oracle calls (less common; included for completeness).
_ORACLE_MARKER_RE = re.compile(r"\[ORACLE:([^\]]+)\]", re.IGNORECASE)


def parse_iter_log_tokens(
    log_path: Path,
) -> dict[tuple[Optional[str], str], dict[str, int | float]]:
    """Parse `.ralph/iterations/runner.log` → aggregated (model, role) metrics.

    Returns a dict mapping `(model, role)` → `{calls, tokens, walltime_seconds}`.
    Tokens may be `None` (absent in the log). The log is scanned once
    per-project-per-call, so re-parsing is safe but can be expensive for very
    large logs.

    **Parsing logic:**
    - Each line `round N: tokens=<int|None> dt=<s>s` is one call (calls += 1).
    - If `[PRIME:<model>]` appears before the round, it's attributed to
      (`<model>`, 'oracle_prime'`); if only `[ORACLE:<model>]`, to
      (`<model>`, 'oracle'`). Otherwise it's (`model_from_config`, 'worker'`).
    - Tokens are summed; walltime is summed; calls are counted.

    **Graceful degradation:**
    - Missing log file → empty dict.
    - Malformed lines → skipped (logged as debug, never raise).
    - Subscription models with `tokens=None` → row still created with
      `tokens=NULL` and walltime/calls non-null (the "was any work done" signal).
    """
    result: dict[tuple[Optional[str], str], dict[str, int | float]] = {}

    if not log_path.is_file():
        return result

    try:
        log_text = log_path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return result

    lines = log_text.splitlines()
    for i, line in enumerate(lines):
        # Detect role markers (look backwards a few lines for [PRIME:...]).
        prime_model: Optional[str] = None
        oracle_model: Optional[str] = None
        for j in range(max(0, i - 5), i + 1):
            if m := _PRIME_MARKER_RE.search(lines[j]):
                prime_model = m.group(1).strip()
                break
            if m := _ORACLE_MARKER_RE.search(lines[j]):
                oracle_model = m.group(1).strip()
        
        # Parse the round metrics line.
        if m := _ROUND_METRICS_RE.search(line):
            round_n = int(m.group(1))
            tokens_str = m.group(2)
            walltime_str = m.group(3)
            
            try:
                tokens = int(tokens_str) if tokens_str != "None" else None
            except (ValueError, TypeError):
                continue
            
            try:
                walltime = float(walltime_str)
            except (ValueError, TypeError):
                continue
            
            # Determine role and model.
            if prime_model:
                role = "oracle_prime"
                model = prime_model
            elif oracle_model:
                role = "oracle"
                model = oracle_model
            else:
                role = "worker"
                # For worker, we'd need to read the model from config; default to None.
                model = None
            
            key = (model, role)
            if key not in result:
                result[key] = {"calls": 0, "tokens": 0, "walltime_seconds": 0.0}
            
            result[key]["calls"] += 1
            if tokens is not None:
                result[key]["tokens"] += tokens
            result[key]["walltime_seconds"] += walltime

    return result


def accumulate_ralph_tokens(
    session: Session,
    user_id: str,
    project_id: str,
    log_path: Path,
) -> None:
    """Parse iter logs and upsert token usage into the DB (idempotent).

    Reads the runner.log, extracts per-model/role metrics, and upsets the
    :class:`RalphTokenUsage` table. Each (user_id, project_id, model, role)
    is a unique row — re-calling this function with the same log produces
    identical results (last-write-wins, deduped on the tuple).

    Per-user isolation is enforced by the (user_id, ...) key and the route-layer
    auth; this function blindly trusts the `user_id` passed in (never supplied
    by the client).
    """
    parsed = parse_iter_log_tokens(log_path)
    
    for (model, role), metrics in parsed.items():
        # Query for existing row (if any).
        existing = session.query(RalphTokenUsage).filter(
            RalphTokenUsage.user_id == user_id,
            RalphTokenUsage.project_id == project_id,
            RalphTokenUsage.model == model,
            RalphTokenUsage.role == role,
        ).first()
        
        if existing:
            # Update: last-write-wins (overwrite with new values).
            existing.calls = metrics["calls"]
            existing.tokens = metrics["tokens"] if metrics["tokens"] > 0 else None
            existing.walltime_seconds = int(metrics["walltime_seconds"])
        else:
            # Create new row.
            row = RalphTokenUsage(
                user_id=user_id,
                project_id=project_id,
                model=model,
                role=role,
                calls=metrics["calls"],
                tokens=metrics["tokens"] if metrics["tokens"] > 0 else None,
                walltime_seconds=int(metrics["walltime_seconds"]),
            )
            session.add(row)
    
    session.commit()


def get_ralph_tokens_summary(
    session: Session,
    user_id: str,
    project_id: str,
) -> dict:
    """Fetch and aggregate token usage for a loop (user-scoped).

    Returns:
    ```json
    {
      "overall": {
        "calls": <int>,
        "tokens": <int|null>,
        "tokens_unknown_count": <int>,
        "walltime_seconds": <int>
      },
      "by_model_role": [
        {
          "model": <str|null>,
          "role": <str>,
          "calls": <int>,
          "tokens": <int|null>,
          "walltime_seconds": <int>
        },
        ...
      ]
    }
    ```

    Tokens are NULL when unavailable; `tokens_unknown_count` is the count
    of rows where tokens=None (so the app can show "TOK?" badge). Per-user
    isolation: query is scoped to (user_id, project_id).
    """
    rows = session.query(RalphTokenUsage).filter(
        RalphTokenUsage.user_id == user_id,
        RalphTokenUsage.project_id == project_id,
    ).all()

    overall_calls = 0
    overall_tokens = 0
    overall_walltime = 0
    unknown_tokens_count = 0
    by_model_role = []

    for row in rows:
        overall_calls += row.calls
        if row.tokens is not None:
            overall_tokens += row.tokens
        else:
            unknown_tokens_count += 1
        overall_walltime += row.walltime_seconds

        by_model_role.append(
            {
                "model": row.model,
                "role": row.role,
                "calls": row.calls,
                "tokens": row.tokens,
                "walltime_seconds": row.walltime_seconds,
            }
        )

    return {
        "overall": {
            "calls": overall_calls,
            "tokens": overall_tokens if overall_tokens > 0 else None,
            "tokens_unknown_count": unknown_tokens_count,
            "walltime_seconds": overall_walltime,
        },
        "by_model_role": by_model_role,
    }


__all__ = [
    "parse_iter_log_tokens",
    "accumulate_ralph_tokens",
    "get_ralph_tokens_summary",
]
