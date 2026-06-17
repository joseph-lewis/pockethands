"""GoCode deploy/build FCM notification helper — overlay patch (PRD §3.B3).

Best-effort Firebase Cloud Messaging for deploy/build terminal states.

This module is imported by the deploy/build flows to emit
``deploy_done`` / ``deploy_failed`` / ``build_done`` / ``build_failed``
push notifications when a job reaches a terminal state.

IMPORTANT: ``firebase_admin`` is imported LAZILY inside ``_ensure_firebase``,
never at module scope. Importing it at module level breaks pytest collection on
hosts where the package (or its native deps) is absent — see guardrail GL/iter-8.
The public entrypoint ``_send_fcm_notification`` NEVER raises: any failure
(missing token, Firebase not configured, network error) is swallowed and logged
so it can never block or crash a deploy/build job.
"""

from __future__ import annotations

import logging
import os
from typing import Dict, Optional

logger = logging.getLogger(__name__)

#: Notification kinds this module knows how to emit. Extends the base notify
#: kinds with the four deploy/build terminal kinds (PRD §3.B3).
NOTIFY_KINDS = frozenset(
    {
        "deploy_done",
        "deploy_failed",
        "build_done",
        "build_failed",
    }
)

#: Human-readable copy per kind: (title, body). Used to build the FCM payload.
_KIND_COPY = {
    "deploy_done": ("Deploy complete", "Your web deploy finished successfully."),
    "deploy_failed": ("Deploy failed", "Your web deploy did not complete."),
    "build_done": ("Build complete", "Your APK build finished successfully."),
    "build_failed": ("Build failed", "Your APK build did not complete."),
}

# Module-level init flag, reset by tests via ``deploy_mod._firebase_initialized = False``.
_firebase_initialized = False


def _ensure_firebase() -> bool:
    """Initialise the default Firebase app once (best-effort, lazy).

    Returns True if Firebase is usable, False otherwise. NEVER raises.
    ``firebase_admin`` is imported here, not at module scope, on purpose.
    """
    global _firebase_initialized
    if _firebase_initialized:
        return True
    try:
        import firebase_admin
        from firebase_admin import credentials

        try:
            firebase_admin.get_app()
            _firebase_initialized = True
            return True
        except ValueError:
            pass

        cred_path = os.environ.get("GOOGLE_APPLICATION_CREDENTIALS")
        if cred_path and os.path.exists(cred_path):
            firebase_admin.initialize_app(credentials.Certificate(cred_path))
        else:
            firebase_admin.initialize_app()
        _firebase_initialized = True
        return True
    except Exception as exc:
        logger.warning("Firebase init failed (FCM will be skipped): %s", exc)
        return False


def _send_fcm_notification(
    fcm_token: Optional[str],
    kind: str,
    job_id: str,
    repo_id: str = "",
) -> bool:
    """Send a single best-effort FCM data+notification message.

    Never raises. Returns True if the send was dispatched, False if it was
    skipped or failed (missing token, unknown kind, Firebase unavailable, or a
    network/POST error). A failing POST must NEVER throw — it can only ever log.
    """
    if not fcm_token:
        return False
    if kind not in NOTIFY_KINDS:
        logger.warning("FCM notify skipped: unknown kind %r", kind)
        return False
    try:
        if not _ensure_firebase():
            return False

        from firebase_admin import messaging

        title, body = _KIND_COPY[kind]
        message = messaging.Message(
            token=fcm_token,
            notification=messaging.Notification(title=title, body=body),
            data={
                "kind": kind,
                "job_id": str(job_id),
                "repo_id": str(repo_id or ""),
            },
        )
        messaging.send(message)
        return True
    except Exception as exc:
        # A failing POST (or any other error) is non-fatal: log and move on.
        logger.warning("FCM notify failed (non-fatal) kind=%s: %s", kind, exc)
        return False
