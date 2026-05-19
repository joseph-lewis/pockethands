#!/usr/bin/env python3
"""
cursor_goal.py — per-chat objective tracker for Cursor.

Two entry points:
  1. Cursor hooks (called automatically):
       session-start-hook     reads stdin JSON, records the chat's session_id
       stop-hook              reads stdin JSON, updates tokens_used / time_used
  2. CLI commands (invoked by the /goal skill on user request):
       start | status | pause | resume | complete | list | log-tokens | event

Database: ~/.cursor/goal/goals.sqlite  (schema preserved; do not migrate)
Sessions: ~/.cursor/goal/sessions/<conversation_id>__<session_id>.json
Logs:     ~/.cursor/goal/cursor_goal.log  (for hook debugging — hooks must fail open)

The hooks are designed to FAIL OPEN: if anything goes wrong, they print '{}'
on stdout and exit 0 so Cursor doesn't stall.
"""
from __future__ import annotations

import argparse
import json
import os
import sqlite3
import sys
import time
import uuid
from pathlib import Path
from typing import Any

# ─────────────────────────────────────────────────────────────────────────────
# Paths
# ─────────────────────────────────────────────────────────────────────────────

GOAL_DIR = Path.home() / ".cursor" / "goal"
DB_PATH = GOAL_DIR / "goals.sqlite"
SESSIONS_DIR = GOAL_DIR / "sessions"
LOG_PATH = GOAL_DIR / "cursor_goal.log"

# ─────────────────────────────────────────────────────────────────────────────
# Logging (hook-safe — never raises)
# ─────────────────────────────────────────────────────────────────────────────


def log(msg: str) -> None:
    """Append a timestamped line to the goal log. Best-effort; never raises."""
    try:
        GOAL_DIR.mkdir(parents=True, exist_ok=True)
        with LOG_PATH.open("a", encoding="utf-8") as f:
            f.write(f"[{time.strftime('%Y-%m-%dT%H:%M:%S%z')}] {msg}\n")
    except Exception:
        pass


# ─────────────────────────────────────────────────────────────────────────────
# Database
# ─────────────────────────────────────────────────────────────────────────────


def db_connect() -> sqlite3.Connection:
    """Open the goals DB, creating tables if needed (schema must match existing)."""
    GOAL_DIR.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(str(DB_PATH))
    conn.row_factory = sqlite3.Row
    conn.execute(
        """
        CREATE TABLE IF NOT EXISTS goals (
            id TEXT PRIMARY KEY,
            session_id TEXT NOT NULL UNIQUE,
            objective TEXT NOT NULL,
            status TEXT NOT NULL CHECK(status IN ('active', 'paused', 'budget_limited', 'complete')),
            token_budget INTEGER,
            tokens_used INTEGER NOT NULL DEFAULT 0,
            time_used_seconds INTEGER NOT NULL DEFAULT 0,
            active_started_at INTEGER,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            completed_at INTEGER,
            source TEXT NOT NULL DEFAULT 'cursor',
            metadata_json TEXT NOT NULL DEFAULT '{}'
        )
        """
    )
    conn.execute(
        """
        CREATE TABLE IF NOT EXISTS events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            goal_id TEXT,
            session_id TEXT NOT NULL,
            event TEXT NOT NULL,
            detail TEXT,
            created_at INTEGER NOT NULL
        )
        """
    )
    conn.commit()
    return conn


def record_event(
    conn: sqlite3.Connection,
    session_id: str,
    event: str,
    detail: str | None = None,
    goal_id: str | None = None,
) -> None:
    """Append to the events table."""
    conn.execute(
        "INSERT INTO events (goal_id, session_id, event, detail, created_at) VALUES (?, ?, ?, ?, ?)",
        (goal_id, session_id, event, detail, int(time.time())),
    )
    conn.commit()


# ─────────────────────────────────────────────────────────────────────────────
# Session resolution
# ─────────────────────────────────────────────────────────────────────────────


def write_session_record(session_id: str, conversation_id: str | None, cwd: str | None) -> Path:
    """Write a session marker file so subsequent /goal commands can find this chat."""
    SESSIONS_DIR.mkdir(parents=True, exist_ok=True)
    # Filename: <conversation_id_prefix>__<session_id>.json
    # Conversation_id prefix lets the same Cursor window track distinct chats.
    conv_prefix = (conversation_id or "noconv")[:16]
    path = SESSIONS_DIR / f"{conv_prefix}__{session_id}.json"
    path.write_text(
        json.dumps(
            {
                "session_id": session_id,
                "conversation_id": conversation_id,
                "cwd": cwd,
                "recorded_at": int(time.time()),
            }
        ),
        encoding="utf-8",
    )
    return path


def resolve_current_session_id(cwd: str | None = None) -> str | None:
    """
    Best-effort: find the most recent session file matching this cwd (if provided),
    else the most recent session file overall. Used by CLI commands that don't
    receive session_id from Cursor.
    """
    if not SESSIONS_DIR.exists():
        return None
    files = sorted(SESSIONS_DIR.glob("*.json"), key=lambda p: p.stat().st_mtime, reverse=True)
    if not files:
        return None

    # Try cwd-match first
    if cwd:
        for f in files:
            try:
                data = json.loads(f.read_text(encoding="utf-8"))
                if data.get("cwd") == cwd:
                    return data.get("session_id")
            except Exception:
                continue

    # Fall back to most recent
    try:
        return json.loads(files[0].read_text(encoding="utf-8")).get("session_id")
    except Exception:
        return None


def get_goal_for_session(conn: sqlite3.Connection, session_id: str) -> sqlite3.Row | None:
    cur = conn.execute("SELECT * FROM goals WHERE session_id = ?", (session_id,))
    return cur.fetchone()


# ─────────────────────────────────────────────────────────────────────────────
# Hook handlers — MUST fail open
# ─────────────────────────────────────────────────────────────────────────────


def hook_session_start() -> None:
    """
    Cursor sessionStart hook. Receives JSON on stdin like:
      {
        "session_id": "...",
        "conversation_id": "...",
        "cwd": "...",
        ...
      }
    Records the session_id for later /goal commands.
    """
    output: dict[str, Any] = {}
    try:
        raw = sys.stdin.read()
        if raw.strip():
            data = json.loads(raw)
        else:
            data = {}

        session_id = data.get("session_id") or data.get("sessionId")
        conversation_id = data.get("conversation_id") or data.get("conversationId")
        cwd = data.get("cwd") or data.get("workspace_path") or os.getcwd()

        if session_id:
            write_session_record(session_id, conversation_id, cwd)
            log(f"sessionStart: recorded session_id={session_id} cwd={cwd}")
        else:
            log(f"sessionStart: no session_id in stdin; keys={list(data.keys())}")
    except Exception as e:
        log(f"sessionStart ERROR: {e!r}")

    # Always emit valid JSON
    print(json.dumps(output))


def hook_stop() -> None:
    """
    Cursor stop hook (fires after every agent turn). Receives JSON on stdin.
    Cursor's stop-hook stdin contract varies by version, so we look in many places
    for the token count and just fail open if we can't find it.

    Looks for tokens used in this turn under common key names:
        - input_tokens, output_tokens, total_tokens, tokens_used
        - usage.{input,output,total}_tokens

    Updates the goal's tokens_used and time_used_seconds accordingly.
    Returns a followup_message ONLY if the goal hits its budget cap.
    """
    output: dict[str, Any] = {}
    try:
        raw = sys.stdin.read()
        data = json.loads(raw) if raw.strip() else {}

        session_id = data.get("session_id") or data.get("sessionId")
        if not session_id:
            log("stopHook: no session_id; bailing")
            print(json.dumps(output))
            return

        # Extract token count from any of the known shapes
        tokens_in_turn = 0
        usage = data.get("usage") or {}
        for key in ("total_tokens", "tokens_used", "tokens"):
            v = data.get(key) or usage.get(key)
            if isinstance(v, (int, float)) and v > 0:
                tokens_in_turn = int(v)
                break
        if tokens_in_turn == 0:
            input_tok = data.get("input_tokens", 0) or usage.get("input_tokens", 0) or 0
            output_tok = data.get("output_tokens", 0) or usage.get("output_tokens", 0) or 0
            if isinstance(input_tok, (int, float)) and isinstance(output_tok, (int, float)):
                tokens_in_turn = int(input_tok) + int(output_tok)

        # Time delta
        turn_seconds = 0
        for key in ("turn_seconds", "elapsed_seconds", "duration_seconds"):
            v = data.get(key)
            if isinstance(v, (int, float)) and v >= 0:
                turn_seconds = int(v)
                break

        conn = db_connect()
        goal = get_goal_for_session(conn, session_id)
        if goal is None:
            # No goal for this session — nothing to do, just record session marker
            log(f"stopHook: no goal for session {session_id}; tokens_in_turn={tokens_in_turn}")
            conn.close()
            print(json.dumps(output))
            return

        if goal["status"] in ("complete", "paused"):
            log(f"stopHook: goal {goal['id']} is {goal['status']}; not updating")
            conn.close()
            print(json.dumps(output))
            return

        new_tokens = (goal["tokens_used"] or 0) + tokens_in_turn
        new_time = (goal["time_used_seconds"] or 0) + turn_seconds
        new_status = goal["status"]
        followup_message: str | None = None

        budget = goal["token_budget"]
        if budget and new_tokens >= budget and new_status == "active":
            new_status = "budget_limited"
            followup_message = (
                f"⚠️ Goal budget hit: {new_tokens:,} / {budget:,} tokens used on objective "
                f"'{goal['objective']}'. Status set to 'budget_limited'. "
                f"To continue, run `goal status` then either `goal complete`, "
                f"or start a new goal with a higher budget."
            )

        conn.execute(
            """
            UPDATE goals
            SET tokens_used = ?, time_used_seconds = ?, status = ?, updated_at = ?
            WHERE id = ?
            """,
            (new_tokens, new_time, new_status, int(time.time()), goal["id"]),
        )
        record_event(
            conn,
            session_id,
            "tokens_added" if not followup_message else "budget_limited",
            f"+{tokens_in_turn} tokens (total {new_tokens}/{budget or '∞'})",
            goal["id"],
        )
        conn.commit()
        conn.close()

        log(f"stopHook: goal={goal['id']} +{tokens_in_turn} tokens → {new_tokens}/{budget or '∞'}")

        if followup_message:
            output["followup_message"] = followup_message
    except Exception as e:
        log(f"stopHook ERROR: {e!r}")

    print(json.dumps(output))


# ─────────────────────────────────────────────────────────────────────────────
# CLI commands
# ─────────────────────────────────────────────────────────────────────────────


def fmt_goal(goal: sqlite3.Row) -> str:
    """Pretty-print a goal record."""
    budget = goal["token_budget"]
    tok = goal["tokens_used"] or 0
    pct = (tok / budget * 100) if budget else None
    pct_str = f" ({pct:.1f}%)" if pct is not None else ""

    elapsed = goal["time_used_seconds"] or 0
    h, rem = divmod(elapsed, 3600)
    m, s = divmod(rem, 60)
    time_str = f"{h}h{m:02}m{s:02}s" if h else (f"{m}m{s:02}s" if m else f"{s}s")

    created = time.strftime("%Y-%m-%d %H:%M", time.localtime(goal["created_at"]))

    return (
        f"  Goal:      {goal['objective']}\n"
        f"  Status:    {goal['status']}\n"
        f"  Tokens:    {tok:,} / {budget:,}{pct_str}\n"
        if budget
        else f"  Goal:      {goal['objective']}\n"
        f"  Status:    {goal['status']}\n"
        f"  Tokens:    {tok:,} (no budget)\n"
    ) + (
        f"  Time used: {time_str}\n"
        f"  Created:   {created}\n"
        f"  Goal id:   {goal['id']}\n"
        f"  Session:   {goal['session_id']}\n"
    )


def cmd_start(args: argparse.Namespace) -> int:
    session_id = args.session_id or resolve_current_session_id(args.cwd)
    if not session_id:
        print(
            "ERROR: no session_id available. The sessionStart hook may not have run yet.\n"
            "Pass --session-id explicitly, or start a new chat in Cursor.",
            file=sys.stderr,
        )
        return 2

    conn = db_connect()
    existing = get_goal_for_session(conn, session_id)
    if existing and existing["status"] != "complete":
        print(
            f"This chat already has an {existing['status']} goal:\n{fmt_goal(existing)}\n"
            f"Use 'goal complete' first, or 'goal status' to see progress.",
            file=sys.stderr,
        )
        conn.close()
        return 2

    goal_id = str(uuid.uuid4())
    now = int(time.time())
    conn.execute(
        """
        INSERT INTO goals
            (id, session_id, objective, status, token_budget, tokens_used,
             time_used_seconds, active_started_at, created_at, updated_at, source, metadata_json)
        VALUES (?, ?, ?, 'active', ?, 0, 0, ?, ?, ?, 'cursor', ?)
        ON CONFLICT(session_id) DO UPDATE SET
            objective = excluded.objective,
            status = 'active',
            token_budget = excluded.token_budget,
            tokens_used = 0,
            time_used_seconds = 0,
            active_started_at = excluded.active_started_at,
            updated_at = excluded.updated_at,
            metadata_json = excluded.metadata_json
        """,
        (
            goal_id,
            session_id,
            args.objective,
            args.budget,
            now,
            now,
            now,
            json.dumps({"time_budget_seconds": args.time_budget} if args.time_budget else {}),
        ),
    )
    conn.commit()
    record_event(conn, session_id, "goal_started", f"objective='{args.objective}' budget={args.budget}", goal_id)

    goal = get_goal_for_session(conn, session_id)
    conn.close()
    print("✓ Goal started.")
    print(fmt_goal(goal))
    return 0


def cmd_status(args: argparse.Namespace) -> int:
    session_id = args.session_id or resolve_current_session_id(args.cwd)
    if not session_id:
        print("ERROR: no session_id available.", file=sys.stderr)
        return 2

    conn = db_connect()
    goal = get_goal_for_session(conn, session_id)
    conn.close()
    if not goal:
        print(f"No goal set for the current chat session ({session_id}).")
        print("To start one:  goal start --objective \"...\" --budget 50000")
        return 0

    print(fmt_goal(goal))
    if goal["token_budget"]:
        pct = (goal["tokens_used"] or 0) / goal["token_budget"] * 100
        if pct >= 90:
            print(f"⚠️ You're at {pct:.0f}% of budget — consider wrapping up or bumping the cap.")
        elif pct >= 75:
            print(f"⚠️ {pct:.0f}% of budget used.")
    return 0


def _update_status(args: argparse.Namespace, new_status: str, event_name: str) -> int:
    session_id = args.session_id or resolve_current_session_id(args.cwd)
    if not session_id:
        print("ERROR: no session_id available.", file=sys.stderr)
        return 2

    conn = db_connect()
    goal = get_goal_for_session(conn, session_id)
    if not goal:
        print(f"No goal exists for this chat session ({session_id}).", file=sys.stderr)
        conn.close()
        return 2

    now = int(time.time())
    completed_at = now if new_status == "complete" else goal["completed_at"]
    conn.execute(
        "UPDATE goals SET status = ?, updated_at = ?, completed_at = ? WHERE id = ?",
        (new_status, now, completed_at, goal["id"]),
    )
    record_event(conn, session_id, event_name, None, goal["id"])
    conn.commit()
    updated = get_goal_for_session(conn, session_id)
    conn.close()
    print(f"✓ Goal {new_status}.")
    print(fmt_goal(updated))
    return 0


def cmd_pause(args: argparse.Namespace) -> int:
    return _update_status(args, "paused", "goal_paused")


def cmd_resume(args: argparse.Namespace) -> int:
    return _update_status(args, "active", "goal_resumed")


def cmd_complete(args: argparse.Namespace) -> int:
    return _update_status(args, "complete", "goal_completed")


def cmd_list(args: argparse.Namespace) -> int:
    conn = db_connect()
    cur = conn.execute(
        "SELECT * FROM goals ORDER BY created_at DESC LIMIT ?",
        (args.limit,),
    )
    rows = cur.fetchall()
    conn.close()
    if not rows:
        print("No goals on record.")
        return 0
    print(f"=== Recent goals ({len(rows)}) ===\n")
    for r in rows:
        print(fmt_goal(r))
        print()
    return 0


def cmd_log_tokens(args: argparse.Namespace) -> int:
    session_id = args.session_id or resolve_current_session_id(args.cwd)
    if not session_id:
        print("ERROR: no session_id available.", file=sys.stderr)
        return 2
    conn = db_connect()
    goal = get_goal_for_session(conn, session_id)
    if not goal:
        print("No goal for this session.", file=sys.stderr)
        conn.close()
        return 2
    new_total = (goal["tokens_used"] or 0) + args.tokens
    conn.execute(
        "UPDATE goals SET tokens_used = ?, updated_at = ? WHERE id = ?",
        (new_total, int(time.time()), goal["id"]),
    )
    record_event(conn, session_id, "manual_tokens_logged", f"+{args.tokens}", goal["id"])
    conn.commit()
    conn.close()
    print(f"✓ Logged {args.tokens:,} tokens. New total: {new_total:,}")
    return 0


def cmd_event(args: argparse.Namespace) -> int:
    session_id = args.session_id or resolve_current_session_id(args.cwd)
    if not session_id:
        print("ERROR: no session_id available.", file=sys.stderr)
        return 2
    conn = db_connect()
    goal = get_goal_for_session(conn, session_id)
    record_event(
        conn,
        session_id,
        "user_note",
        args.note,
        goal["id"] if goal else None,
    )
    conn.close()
    print(f"✓ Event logged: {args.note}")
    return 0


# ─────────────────────────────────────────────────────────────────────────────
# Entry point
# ─────────────────────────────────────────────────────────────────────────────


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="cursor_goal", description="Cursor /goal tracker")
    sub = parser.add_subparsers(dest="cmd", required=True)

    # Hooks (no extra args — they read stdin from Cursor)
    sub.add_parser("session-start-hook")
    sub.add_parser("stop-hook")

    # Shared CLI args
    def add_session_args(p: argparse.ArgumentParser) -> None:
        p.add_argument("--session-id", default=None, help="Explicit session_id (else most recent)")
        p.add_argument("--cwd", default=os.getcwd(), help="Working dir for session lookup")

    p_start = sub.add_parser("start", help="Start a new goal for the current chat")
    p_start.add_argument("--objective", required=True)
    p_start.add_argument("--budget", type=int, default=None, help="Token budget (optional)")
    p_start.add_argument("--time-budget", type=int, default=None, help="Time budget in seconds (optional)")
    add_session_args(p_start)
    p_start.set_defaults(func=cmd_start)

    p_status = sub.add_parser("status", help="Show current chat's goal")
    add_session_args(p_status)
    p_status.set_defaults(func=cmd_status)

    p_pause = sub.add_parser("pause", help="Pause current goal")
    add_session_args(p_pause)
    p_pause.set_defaults(func=cmd_pause)

    p_resume = sub.add_parser("resume", help="Resume current goal")
    add_session_args(p_resume)
    p_resume.set_defaults(func=cmd_resume)

    p_complete = sub.add_parser("complete", help="Mark current goal complete")
    add_session_args(p_complete)
    p_complete.set_defaults(func=cmd_complete)

    p_list = sub.add_parser("list", help="List recent goals")
    p_list.add_argument("--limit", type=int, default=10)
    p_list.set_defaults(func=cmd_list)

    p_log = sub.add_parser("log-tokens", help="Manually log tokens used")
    p_log.add_argument("--tokens", type=int, required=True)
    add_session_args(p_log)
    p_log.set_defaults(func=cmd_log_tokens)

    p_event = sub.add_parser("event", help="Append a note to the goal's event log")
    p_event.add_argument("--note", required=True)
    add_session_args(p_event)
    p_event.set_defaults(func=cmd_event)

    args = parser.parse_args(argv)

    # Dispatch hooks (must always exit 0 — fail open)
    if args.cmd == "session-start-hook":
        try:
            hook_session_start()
        except Exception as e:
            log(f"FATAL session-start: {e!r}")
            print("{}")
        return 0

    if args.cmd == "stop-hook":
        try:
            hook_stop()
        except Exception as e:
            log(f"FATAL stop-hook: {e!r}")
            print("{}")
        return 0

    # CLI dispatch
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
