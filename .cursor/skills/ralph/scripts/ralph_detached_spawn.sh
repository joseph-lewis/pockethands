#!/usr/bin/env bash
# ralph_detached_spawn.sh — fully detach a child process from this shell session.
#
# Usage: ralph_detached_spawn.sh <output_log> <executable> [args...]
#
# Why: When ralph_watchdog.sh is run by launchd, its children inherit launchd's
# session group. When the watchdog process exits, launchd may reap the session,
# killing children that should survive. Even `nohup` doesn't help because launchd
# uses XPC semantics, not process groups.
#
# Solution: a proper double-fork with os.setsid() in between, written in Python so
# we don't depend on `setsid(1)` being installed (macOS doesn't ship it).
#
# After this script returns, the spawned process has:
#   - PPID = 1 (init/launchd)
#   - New session, new process group
#   - stdin = /dev/null
#   - stdout/stderr = $output_log (appended)
#   - exec'd as the requested executable
#
# This script exits immediately after spawning — the caller doesn't block.

set -uo pipefail

if [[ $# -lt 2 ]]; then
  echo "usage: $0 <output_log> <executable> [args...]" >&2
  exit 2
fi

OUTPUT_LOG="$1"; shift
EXECUTABLE="$1"; shift

# Validate output log path is writable. Touch it to ensure the dir exists.
mkdir -p "$(dirname "$OUTPUT_LOG")"
: >> "$OUTPUT_LOG" || { echo "cannot write to $OUTPUT_LOG" >&2; exit 3; }

# Write a self-contained Python double-fork script to a temp file.
# This avoids heredoc-inside-subshell parsing issues (bash 3.2/5.x differences
# when `( ... <<HEREDOC ... HEREDOC ) &` appears inside a nohup bash -c "..." string).
# Using a temp file means no bash variable expansion inside the Python code at all.
# Write to a stable temp path alongside the output log so it survives until
# the grandchild process has had a chance to exec. Python self-deletes the
# file as its last act before execvp, so no cleanup needed from bash.
PY_TMPFILE="${OUTPUT_LOG%.log}_spawn_helper.py"

cat > "$PY_TMPFILE" << 'PYEOF'
#!/usr/bin/env python3
"""Double-fork daemon launcher. Argv: <output_log> <executable> [args...]"""
import os, sys

output_log = sys.argv[1]
exec_args  = sys.argv[2:]

# First fork — detach from launching shell.
pid = os.fork()
if pid > 0:
    os._exit(0)   # parent exits immediately

# First child — become session leader.
os.setsid()

# Second fork — ensures we're NOT a session leader (can't reacquire a tty).
pid = os.fork()
if pid > 0:
    os._exit(0)

# Grandchild — reopen all stdio descriptors.
fd = os.open('/dev/null', os.O_RDONLY)
os.dup2(fd, 0)
os.close(fd)

log_fd = os.open(output_log, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o644)
os.dup2(log_fd, 1)
os.dup2(log_fd, 2)
os.close(log_fd)

# Log startup line so callers can verify the grandchild actually started.
sys.stdout.write(
    f"[ralph_detached_spawn] grandchild pid={os.getpid()} ppid={os.getppid()} starting: {exec_args}\n"
)
sys.stdout.flush()

# Self-cleanup: remove the helper script before exec (the grandchild will
# replace this process image anyway, so the file is no longer needed).
try:
    os.unlink(sys.argv[0])
except OSError:
    pass

# Exec the target — replaces this process image entirely.
os.execvp(exec_args[0], exec_args)
PYEOF

# Now do the double-fork dance by running the temp Python file.
# The Python script itself does the forking — we don't need `&` at the shell level.
# We still run it in the background so this script returns instantly (first fork
# exits quickly but the grandchild may take a moment to start).
/usr/bin/python3 "$PY_TMPFILE" "$OUTPUT_LOG" "$EXECUTABLE" "$@" &
# Disown the background job so it doesn't get a SIGHUP when this shell exits.
disown $! 2>/dev/null || true

exit 0
