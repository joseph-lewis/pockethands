"""Pydantic wire models for the PocketHands→Sentinel sync calls.

POCKETHANDS_SENTINEL_MULTI_TENANT PRD §3.1, §5.4, §5.5. These model the
request bodies the sync service POSTs/PUTs to Sentinel's ``/v1/me/*`` routes and
the provider object Sentinel returns.

Downstream tasks import these by these exact names — keep them stable:

  * ``client.py`` (P1.4 / PRD §5.4):
    ``from .models import CreateProviderBody, UpdateUserSettingsBody, ProviderResponse``
  * ``service.py`` (P1.5 / PRD §5.5):
    ``from .models import CreateProviderBody, UpdateUserSettingsBody``

Why the alias dance: the OUTBOUND bodies are CONSTRUCTED with snake_case Python
field names (service.py §5.5 does
``CreateProviderBody(base_url=..., api_token=..., set_as_user_default=True)``)
and SERIALIZED with ``model_dump(by_alias=True)`` (client.py §5.4) so the WIRE
keys are exactly what Sentinel's ``/v1/me/providers`` route expects (PRD §3.1
step 3)::

    { "name": ..., "baseUrl": ..., "apiToken": ..., "kind": ...,
      "models": [{ "name": ... }], "setAsUserDefault": true }

``populate_by_name=True`` is therefore REQUIRED — without it pydantic v2 would
reject the snake_case constructor kwargs because the fields carry camelCase
aliases. The PUT ``/v1/me/settings`` body uses snake_case on the wire too
(``{ "default_model_name": ... }``, PRD §3.1 step 4) so that field needs no
alias.

These models run in the OpenHands container where pydantic is installed (same
as ``settings.schema``), not on a bare host — tests guard the import with
``pytest.importorskip("pydantic")``.
"""

from __future__ import annotations

from typing import Optional

from pydantic import BaseModel, ConfigDict, Field


class ProviderModel(BaseModel):
    """One entry in a provider's ``models`` list (PRD §3.1 step 3).

    ``extra="allow"`` so the PRD's ``[{ name: ..., ... }]`` shape — where
    Sentinel may carry extra per-model metadata — round-trips untouched.
    """

    model_config = ConfigDict(extra="allow")

    name: str


class CreateProviderBody(BaseModel):
    """POST ``/v1/me/providers`` request body (PRD §3.1 step 3, §5.5).

    Constructed with snake_case kwargs in ``service.py``; serialized with
    ``model_dump(by_alias=True)`` in ``client.py`` to emit the camelCase wire
    keys Sentinel expects.
    """

    model_config = ConfigDict(populate_by_name=True)

    name: str
    base_url: str = Field(alias="baseUrl")
    api_token: str = Field(alias="apiToken")
    kind: str = "openai_compatible"
    models: list[ProviderModel]
    set_as_user_default: bool = Field(default=True, alias="setAsUserDefault")


class UpdateUserSettingsBody(BaseModel):
    """PUT ``/v1/me/settings`` request body (PRD §3.1 step 4, §5.5).

    The wire key is snake_case per the PRD, so no alias is needed; serializing
    with ``by_alias=True`` is still safe (it falls back to the field name).
    """

    default_model_name: str


class ProviderResponse(BaseModel):
    """Provider object returned by Sentinel's ``/v1/me/providers`` POST.

    ``service.py`` only reads ``.id`` (to record ``sentinel_provider_id`` on
    the sync status, PRD §5.5). The other fields are modelled for operator
    debugging; ``extra="allow"`` tolerates any additional fields Sentinel adds
    so a server-side response-shape change never breaks the sync path.
    """

    model_config = ConfigDict(populate_by_name=True, extra="allow")

    id: str
    name: Optional[str] = None
    base_url: Optional[str] = Field(default=None, alias="baseUrl")
    kind: Optional[str] = None


__all__ = [
    "ProviderModel",
    "CreateProviderBody",
    "UpdateUserSettingsBody",
    "ProviderResponse",
]
