"""T-GL-S22 — Idempotent applier for the PocketHands GitLab OAuth overlay.

Runs during the WSL rebuild flow against the patch at
`.pockethands-patches/v0/openhands/server/app.py.patch` (T-GL-S23). The
patch wires the GitLab OAuth router and linked-providers router into the
upstream FastAPI app factory at `openhands/server/app.py` (PRD §3.1).

When the FCM overlay (T-FCM-S21/S22) is already present in the same patch
file as an earlier fenced block, T-GL-S23 APPENDS this GitLab OAuth block
to the end of that file. The applier consequently looks for a body hunk
whose addition lines contain BOTH the GitLab OAuth begin/end fences —
not the FCM ones — so re-running the FCM applier and this applier on the
same target/patch pair is safe in either order.

Idempotency contract:
- The patch body contains a fenced marker block:
    # POCKETHANDS_GITLAB_OAUTH_PATCH_V1 — begin
    ...
    # POCKETHANDS_GITLAB_OAUTH_PATCH_V1 — end
- If the substring `POCKETHANDS_GITLAB_OAUTH_PATCH_V1` is already present
  in the target file, the applier short-circuits with `already_applied` —
  rerunning the rebuild flow (or this script directly) is safe.

This script intentionally avoids depending on the system `patch` binary OR
third-party libs (`unidiff` etc.) so it works in slim WSL containers
without extra setup. It parses the unified-diff hunks itself, locates the
GitLab-OAuth-fenced body block, and appends it to the target file. Any
prior FCM hunks in the same patch file are ignored — this applier only
applies its own block (the FCM applier handles the FCM block).

Mirrors the structure of `tool/apply_push_overlay.py` (T-FCM-S22):
argparse CLI, atomic write via tempfile + os.replace, structured report
dict, importable worker function, JSON stdout summary.
"""
from __future__ import annotations

import argparse
import json
import logging
import os
import sys
import tempfile
from pathlib import Path
from typing import Any

logger = logging.getLogger(__name__)


# ─── Constants (must match app.py.patch fences) ───────────────────────────────

# The substring whose presence in the target file means "already applied".
# Appears in both fences of the GitLab OAuth block in app.py.patch.
MARKER = "POCKETHANDS_GITLAB_OAUTH_PATCH_V1"

BEGIN_FENCE = "POCKETHANDS_GITLAB_OAUTH_PATCH_V1 — begin"
END_FENCE = "POCKETHANDS_GITLAB_OAUTH_PATCH_V1 — end"


# ─── File helpers ─────────────────────────────────────────────────────────────


def _atomic_write_text(path: Path, payload: str) -> None:
    """Atomic file write: temp-in-same-dir + os.replace()."""
    fd, tmp_path = tempfile.mkstemp(
        dir=str(path.parent),
        prefix=path.name + ".",
        suffix=".tmp",
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(payload)
        os.replace(tmp_path, path)
    except Exception:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        raise


# ─── Patch parser ─────────────────────────────────────────────────────────────


def _parse_addition_hunks(patch_text: str) -> list[list[str]]:
    """Return one list-of-content-lines per hunk in a unified diff.

    Only `+` addition lines are kept; the leading `+` is stripped. Context
    (` `), deletion (`-`), and metadata (`---`, `+++`, `@@`) lines are
    dropped. Pre-hunk preamble lines (e.g. the patch's leading comment
    block) are also dropped because they precede the first `@@`.
    """
    hunks: list[list[str]] = []
    current: list[str] | None = None
    for raw in patch_text.splitlines():
        if raw.startswith("+++") or raw.startswith("---"):
            # Per-file headers can appear mid-stream in multi-file diffs; treat
            # them as terminators of the previous hunk's capture window.
            if current is not None:
                hunks.append(current)
                current = None
            continue
        if raw.startswith("@@"):
            if current is not None:
                hunks.append(current)
            current = []
            continue
        if current is None:
            continue
        if raw.startswith("+"):
            current.append(raw[1:])
    if current is not None:
        hunks.append(current)
    return hunks


def _find_body_hunk(hunks: list[list[str]]) -> list[str] | None:
    """Return the hunk whose additions contain both fence lines, else None."""
    for hunk in hunks:
        joined = "\n".join(hunk)
        if BEGIN_FENCE in joined and END_FENCE in joined:
            return hunk
    return None


# ─── Per-target applier ───────────────────────────────────────────────────────


def apply_overlay(target_path: Path, patch_path: Path) -> dict[str, Any]:
    """Apply (or detect a prior application of) the GitLab OAuth overlay.

    Report shape:
        {
          "status": "applied"            # marker absent → body appended + written
                  | "already_applied"    # marker present → no-op (idempotent re-run)
                  | "target_missing"     # target file does not exist
                  | "patch_missing"      # patch file does not exist
                  | "patch_malformed",   # patch lacks the begin/end body fence
          "target": str(target_path),
          "patch":  str(patch_path),
          "bytes_appended": int,
          "errors": {key: error_message},
        }
    """
    target_path = Path(target_path)
    patch_path = Path(patch_path)
    report: dict[str, Any] = {
        "target": str(target_path),
        "patch": str(patch_path),
        "bytes_appended": 0,
        "errors": {},
    }

    if not patch_path.exists():
        report["status"] = "patch_missing"
        report["errors"]["patch"] = f"patch file not found: {patch_path}"
        logger.error("apply_gitlab_oauth_overlay: %s", report["errors"]["patch"])
        return report

    if not target_path.exists():
        report["status"] = "target_missing"
        report["errors"]["target"] = f"target file not found: {target_path}"
        logger.error("apply_gitlab_oauth_overlay: %s", report["errors"]["target"])
        return report

    target_text = target_path.read_text(encoding="utf-8")
    if MARKER in target_text:
        report["status"] = "already_applied"
        logger.info(
            "apply_gitlab_oauth_overlay: marker %r already present in %s — skipping.",
            MARKER,
            target_path,
        )
        return report

    patch_text = patch_path.read_text(encoding="utf-8")
    hunks = _parse_addition_hunks(patch_text)
    body_hunk = _find_body_hunk(hunks)
    if body_hunk is None:
        report["status"] = "patch_malformed"
        report["errors"]["patch"] = (
            f"patch missing the {BEGIN_FENCE!r}…{END_FENCE!r} body fence"
        )
        logger.error("apply_gitlab_oauth_overlay: %s", report["errors"]["patch"])
        return report

    addition_block = "\n".join(body_hunk)
    new_text = target_text if target_text.endswith("\n") else target_text + "\n"
    new_text += "\n" + addition_block + "\n"

    _atomic_write_text(target_path, new_text)
    report["status"] = "applied"
    report["bytes_appended"] = len(new_text) - len(target_text)
    logger.info(
        "apply_gitlab_oauth_overlay: appended %d bytes to %s",
        report["bytes_appended"],
        target_path,
    )
    return report


# ─── CLI entrypoint ───────────────────────────────────────────────────────────


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description=(
            "Apply the PocketHands GitLab OAuth overlay (T-GL-S23) to "
            "openhands/server/app.py. Idempotent — safe to re-run."
        )
    )
    parser.add_argument(
        "target",
        help=(
            "Path to the upstream OpenHands app.py to patch in-place "
            "(e.g. /app/openhands/server/app.py inside the container)."
        ),
    )
    parser.add_argument(
        "patch",
        help=(
            "Path to app.py.patch "
            "(usually .pockethands-patches/v0/openhands/server/app.py.patch)."
        ),
    )
    parser.add_argument(
        "-v", "--verbose", action="store_true", help="Enable debug logging."
    )
    args = parser.parse_args(argv)

    logging.basicConfig(
        level=logging.DEBUG if args.verbose else logging.INFO,
        format="%(levelname)s: %(message)s",
    )

    report = apply_overlay(Path(args.target), Path(args.patch))
    sys.stdout.write(json.dumps(report, indent=2) + "\n")
    # Exit non-zero on hard failures so the rebuild flow halts early.
    if report["status"] in {"target_missing", "patch_missing", "patch_malformed"}:
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
