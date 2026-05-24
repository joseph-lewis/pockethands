"""Firebase Cloud Messaging HTTP v1 client.

PRD: `.ralph/prd.md` §1 (payload contract), §2.4 (FCM credentials), §5.3
(do not pull in ``firebase-admin``), §5.7 (must be async-safe).

This module owns exactly one responsibility: take a service-account JSON
mapping + a message dict and POST the dict to FCM HTTP v1, returning the
parsed JSON response. The OAuth2 access token is minted via ``google-auth``
from the service-account credentials and is cached on the client; it is
refreshed shortly before expiry (or eagerly if the cached token is already
expired).

Retry-with-backoff on 5xx is intentionally NOT done here — it lives in
``dispatcher.py`` (T-FCM-S6) where the per-token retry budget is shared
across topic + direct sends. This client raises :class:`FCMSendError` on
any non-2xx response so the dispatcher can branch on status code.

External deps are imported lazily so the module imports cleanly in CI
environments that don't have ``httpx`` / ``google-auth`` installed yet
(T-FCM-S23 adds them to ``requirements-dev.txt``). The mirror reason: the
runtime container may not have these deps at the moment Ralph generates
files; nothing in this iteration's gates exercises them.
"""

from __future__ import annotations

import asyncio
import threading
from datetime import datetime, timedelta, timezone
from typing import TYPE_CHECKING, Any, Mapping, Optional

if TYPE_CHECKING:  # pragma: no cover - typing-only imports
    import httpx


FCM_V1_ENDPOINT_TEMPLATE = "https://fcm.googleapis.com/v1/projects/{project_id}/messages:send"
FCM_OAUTH_SCOPE = "https://www.googleapis.com/auth/firebase.messaging"

# Refresh the cached OAuth2 token this many seconds before its declared
# expiry. google-auth's default skew is 30s; we use a slightly larger
# pad so a slow refresh roundtrip never lets a request go out with a
# just-expired token.
_TOKEN_REFRESH_SKEW_SECONDS = 60


class FCMClientError(Exception):
    """Base class for fcm_client errors."""


class FCMSendError(FCMClientError):
    """Raised when FCM returns a non-2xx response.

    Carries ``status_code`` + ``body`` so the dispatcher (T-FCM-S6) can
    decide whether to retry (5xx) or surface immediately (4xx).
    """

    def __init__(self, status_code: int, body: str):
        super().__init__(f"FCM send failed: HTTP {status_code}: {body[:512]}")
        self.status_code = status_code
        self.body = body


def _lazy_httpx():
    """Import ``httpx`` on first use.

    The overlay's ``requirements-dev.txt`` adds httpx in T-FCM-S23. We
    keep the import lazy so unrelated modules that touch ``fcm_client``
    at import time (e.g. ``__init__`` chains) don't explode in a stripped
    runtime.
    """
    try:
        import httpx  # noqa: WPS433 (intentional lazy import)
    except ImportError as exc:  # pragma: no cover - exercised via lazy paths
        raise FCMClientError(
            "httpx is required to send FCM messages; install httpx>=0.27.0",
        ) from exc
    return httpx


def _lazy_google_credentials():
    """Import google-auth pieces on first use.

    Returns ``(Credentials, Request)`` so the caller can build credentials
    from a service-account mapping AND construct the transport request
    object google-auth's ``Credentials.refresh()`` expects.
    """
    try:
        from google.auth.transport import requests as google_requests  # noqa: WPS433
        from google.oauth2 import service_account  # noqa: WPS433
    except ImportError as exc:  # pragma: no cover - exercised via lazy paths
        raise FCMClientError(
            "google-auth is required for FCM credential minting; "
            "install google-auth>=2.40.0",
        ) from exc
    return service_account.Credentials, google_requests.Request


def _utcnow() -> datetime:
    return datetime.now(timezone.utc)


class FCMClient:
    """Async-safe Firebase HTTP v1 client.

    Parameters
    ----------
    service_account:
        Parsed service-account JSON (the same shape ``config.load_service_account``
        returns). Must include ``project_id``, ``private_key``, and
        ``client_email`` per ``config.REQUIRED_SERVICE_ACCOUNT_KEYS``.
    project_id:
        Optional override for the Firebase project id used in the FCM v1
        endpoint. Defaults to ``service_account["project_id"]``.
    transport:
        Optional ``httpx.AsyncBaseTransport``. Production code leaves this
        as ``None`` so httpx connects to FCM directly; tests pass an
        ``httpx.MockTransport`` to assert on the outbound request without
        touching the network (T-FCM-S19's mocking surface).
    timeout:
        Per-request timeout in seconds. Defaults to 10s.
    credentials:
        Optional pre-built ``google.oauth2.service_account.Credentials``
        instance. Tests pass a mock here to stub out
        ``Credentials.refresh()``. When ``None`` (production), we construct
        one from ``service_account`` lazily.
    now:
        Optional callable returning a timezone-aware ``datetime`` — lets
        tests advance "time" without monkey-patching the module.
    """

    def __init__(
        self,
        *,
        service_account: Mapping[str, Any],
        project_id: Optional[str] = None,
        transport: Optional["httpx.AsyncBaseTransport"] = None,
        timeout: float = 10.0,
        credentials: Optional[Any] = None,
        now: Optional[Any] = None,
    ) -> None:
        if not project_id:
            project_id = service_account.get("project_id")
        if not project_id:
            raise FCMClientError(
                "FCM project_id missing — pass project_id= or supply a "
                "service_account mapping that includes 'project_id'",
            )
        self._service_account = dict(service_account)
        self._project_id = project_id
        self._transport = transport
        self._timeout = timeout
        self._now = now or _utcnow
        self._credentials = credentials
        self._refresh_lock = asyncio.Lock()
        self._creds_init_lock = threading.Lock()

    @property
    def project_id(self) -> str:
        return self._project_id

    @property
    def endpoint(self) -> str:
        return FCM_V1_ENDPOINT_TEMPLATE.format(project_id=self._project_id)

    def _ensure_credentials(self) -> Any:
        """Construct the google-auth ``Credentials`` lazily (sync, thread-safe).

        We don't construct credentials in ``__init__`` because that would
        force every importer to have ``google-auth`` installed, even
        modules that only register the client for later use.
        """
        if self._credentials is not None:
            return self._credentials
        with self._creds_init_lock:
            if self._credentials is not None:  # double-checked under lock
                return self._credentials
            Credentials, _ = _lazy_google_credentials()
            self._credentials = Credentials.from_service_account_info(
                self._service_account, scopes=[FCM_OAUTH_SCOPE]
            )
        return self._credentials

    def _token_is_fresh(self, credentials: Any) -> bool:
        """Return True iff the cached OAuth2 token is usable for the next send.

        "Usable" = there is a token AND its expiry is at least
        ``_TOKEN_REFRESH_SKEW_SECONDS`` in the future. We deliberately
        avoid relying on google-auth's ``credentials.expired`` because
        that drops to 30s skew; the larger pad protects us against slow
        FCM roundtrips landing right at the boundary.
        """
        token = getattr(credentials, "token", None)
        expiry = getattr(credentials, "expiry", None)
        if not token or expiry is None:
            return False
        if expiry.tzinfo is None:
            # google-auth stores expiry as a naive UTC datetime; lift to
            # aware so the comparison below is well-defined.
            expiry = expiry.replace(tzinfo=timezone.utc)
        return self._now() + timedelta(seconds=_TOKEN_REFRESH_SKEW_SECONDS) < expiry

    async def _get_access_token(self) -> str:
        """Return a fresh OAuth2 bearer token, minting/refreshing as needed.

        The lock serializes concurrent refreshes — if two coroutines call
        ``send()`` simultaneously on a cold client, only one
        ``Credentials.refresh()`` actually fires.
        """
        credentials = self._ensure_credentials()
        if self._token_is_fresh(credentials):
            return credentials.token
        async with self._refresh_lock:
            if self._token_is_fresh(credentials):  # re-check after acquiring lock
                return credentials.token
            _, Request = _lazy_google_credentials()
            request = Request()
            await asyncio.to_thread(credentials.refresh, request)
        token = getattr(credentials, "token", None)
        if not token:
            raise FCMClientError(
                "google-auth Credentials.refresh() returned without a token",
            )
        return token

    async def send(self, message: Mapping[str, Any]) -> dict:
        """POST ``{"message": message}`` to FCM HTTP v1 and return the JSON body.

        Raises :class:`FCMSendError` on any non-2xx response — including
        5xx, which the dispatcher (T-FCM-S6) retries with exponential
        backoff. Non-JSON 2xx responses raise :class:`FCMClientError`.
        """
        httpx = _lazy_httpx()
        token = await self._get_access_token()
        headers = {
            "Authorization": f"Bearer {token}",
            "Content-Type": "application/json; charset=utf-8",
        }
        payload = {"message": dict(message)}
        client_kwargs: dict[str, Any] = {"timeout": self._timeout}
        if self._transport is not None:
            client_kwargs["transport"] = self._transport
        async with httpx.AsyncClient(**client_kwargs) as client:
            response = await client.post(self.endpoint, json=payload, headers=headers)
        if response.status_code >= 400:
            raise FCMSendError(response.status_code, response.text)
        if not response.content:
            return {}
        try:
            return response.json()
        except ValueError as exc:
            raise FCMClientError(
                f"FCM returned non-JSON 2xx response: {response.text[:512]}",
            ) from exc


__all__ = [
    "FCMClient",
    "FCMClientError",
    "FCMSendError",
    "FCM_OAUTH_SCOPE",
    "FCM_V1_ENDPOINT_TEMPLATE",
]
