"""Pydantic v2 request/response schemas for the push device-token endpoints.

PRD: `.ralph/prd.md` §1 (payload contract — `platform` is one of
`android` / `ios` / `web`) and §2.3 (per-user isolation — the server reads
`user_id` from the JWT `sub` claim, never from the body). To make that
isolation rule unspoofable at the schema layer we forbid extra fields, so
a client cannot smuggle a `user_id` body field through.
"""

from __future__ import annotations

from typing import Literal

from pydantic import BaseModel, ConfigDict, Field


Platform = Literal["android", "ios", "web"]


class RegisterTokenRequest(BaseModel):
    """Body for `POST /api/v1/push/device-tokens`.

    `unregister=True` removes the row keyed by `(user_id_from_jwt, token)`;
    otherwise the row is upserted.
    """

    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)

    token: str = Field(min_length=1, max_length=4096)
    platform: Platform
    unregister: bool = False


class RegisterTokenResponse(BaseModel):
    model_config = ConfigDict(extra="forbid")

    ok: bool


__all__ = [
    "Platform",
    "RegisterTokenRequest",
    "RegisterTokenResponse",
]
