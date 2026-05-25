"""Capacity enforcement for category-C per-user containers (T-AP2-MAR5,
PRD §4.6 + §10 + §13.3).

Category-C MCPs (Playwright, Marionette) get ONE container PER OPT-IN USER
(provisioned by RC3c, `per_user_category_c_actions.py`). Marionette's container
is bound to a ~2 GB Android emulator on the Windows host — RAM-heavy enough
that the PRD caps it:

  PRD §4.6 / §10:
    Max 3 concurrent Marionette users (emulators are RAM-heavy: ~2 GB each).
    Hard ceiling enforced by reconciler. Beyond that, opt-in shows "server at
    Marionette capacity — please try later" / "Waiting for emulator slot —
    N users ahead."

  PRD §13.3 (the decision matrix):
    Max concurrent emulators default 3. When opt-in is at-ceiling, the queue
    AUTO-GRANTS when a slot opens — the user opts in, sees "queued", and the
    reconciler auto-promotes them when a slot frees. No re-toggle needed.

This module is the planning layer that implements that ceiling. It does NOT
touch docker / disk / the Windows bridge — it is a pure function over the
desired-state list. It slots between RC1's `build_desired_state()` and RC3c's
`apply_category_c_actions()`:

    report   = build_desired_state(settings_dir, catalog_dir)   # RC1
    c_wanted = [e for e in report.entries
                if isinstance(e, PerUserContainerEntry)]        # category C
    decision = enforce_capacity(c_wanted, existing_state,
                                ceilings=load_capacity_ceilings(catalog_dir))
    apply_category_c_actions(decision.admitted, existing_state, runtime)  # RC3c

`decision.admitted` is the capacity-filtered desired list — RC3c provisions
exactly those, so a queued user simply never gets a `docker run`. The queued
users carry a 1-based `queue_position` (1 = next to be promoted) which the
API / Flutter admin view (T-AP2-API6 / FL3) surfaces as "N users ahead".

AUTO-GRANT — why this is one stateless pass, no separate promotion job:
  Admission is recomputed every reconcile pass from (desired ∪ running). An
  INCUMBENT — a user whose container is already running AND who is still
  opted in — is admitted FIRST, ahead of any newcomer, regardless of id
  sort order. So a running user never loses their slot to a later opt-in
  (no churn / no eviction). When an incumbent opts OUT they leave the desired
  set entirely; the next pass sees one fewer incumbent, and the
  highest-priority queued user is admitted in their place — the auto-grant.
  No re-toggle, no promotion timer: the convergence loop IS the promotion.

`apply_capacity_statuses()` writes the outcome back into a user's settings:
queued users get the `provisioning_queued` opt-in status (T-AP2-RC2's status
field); a user who was `provisioning_queued` and is now admitted is flipped to
`active` — that is the visible "promoted" transition the MAR5 exit criterion
asserts.

Hardening: `user_safe_id` is validated against `SAFE_ID_RE` (the RC3c /
windows-bridge / T-AP-E5 allowlist). An unsafe id is REJECTED — it is neither
admitted nor queued and never consumes a slot, so a malformed identity cannot
starve a real user out of the capacity pool.

NEVER raises: `enforce_capacity` and `apply_capacity_statuses` are called from
the reconciler's 60 s timer (PRD §10 T-AP-G3 — the timer must never see an
unhandled exception). Bad input is dropped, not thrown.
"""
from __future__ import annotations

import logging
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import yaml

from openhands.app_server.agent_settings_part2 import (
    normalize_agent_settings,
    opt_ins_as_strings,
    set_opt_in_status,
)

from .per_user_category_c_actions import (
    CATEGORY_C_MCPS,
    SAFE_ID_RE,
    CategoryCExistingState,
)
from .per_user_desired_state import PerUserContainerEntry

logger = logging.getLogger(__name__)


# ─── Constants ───────────────────────────────────────────────────────────────


DEFAULT_CAPACITY_CEILINGS: dict[str, int] = {'marionette': 3}
"""Fallback ceilings — `marionette` 3 concurrent users (PRD §4.6 / §13.3).

Playwright is deliberately ABSENT: PRD §10 notes a soft ~10-browser ceiling but
the catalog does not declare a `resource_limits.max_concurrent_users` for it,
so Playwright is treated as unlimited here. An MCP with no ceiling entry is
never queued — every desired user is admitted. `load_capacity_ceilings()`
overlays whatever the catalog YAMLs actually declare on top of this default.
"""

# The opt-in status a queued user is parked in (T-AP2-RC2 `OptInStatus`).
QUEUED_STATUS = 'provisioning_queued'
# The status a just-promoted (queued → admitted) user is flipped to.
PROMOTED_STATUS = 'active'
# The implicit status of a bare-string opt-in entry (pre-RC2 form).
_IMPLICIT_STATUS = 'active'


# ─── Decision types ──────────────────────────────────────────────────────────


@dataclass(frozen=True)
class QueuedUser:
    """One user refused a slot this pass — parked in `provisioning_queued`.

    `queue_position` is 1-based: position 1 is next in line, promoted the
    moment a slot frees. The API / admin view renders it as "N users ahead"
    (PRD §10) — a user at position P has P-1 users ahead of them.
    """

    mcp_name: str
    user_safe_id: str
    queue_position: int


@dataclass
class CapacityDecision:
    """Outcome of one `enforce_capacity` pass.

    `admitted` is the capacity-filtered desired list handed straight to RC3c's
    `apply_category_c_actions` — entries are the original `PerUserContainerEntry`
    objects (resource_type preserved). `queued` carries the refused users with
    their queue position. `ceilings` records only the ceilings actually applied
    (an unlimited MCP is omitted). `skipped_invalid` lists `(mcp, raw_user)`
    pairs rejected for an unsafe `user_safe_id`.

    Membership-query helpers (`is_admitted` / `is_queued` / `queue_position`)
    back onto sets built in `__post_init__` so `apply_capacity_statuses` does
    O(1) lookups per opt-in entry.
    """

    admitted: list[PerUserContainerEntry] = field(default_factory=list)
    queued: list[QueuedUser] = field(default_factory=list)
    ceilings: dict[str, int] = field(default_factory=dict)
    skipped_invalid: list[tuple[str, str]] = field(default_factory=list)

    _admitted_pairs: set[tuple[str, str]] = field(
        default_factory=set, init=False, repr=False
    )
    _queue_index: dict[tuple[str, str], int] = field(
        default_factory=dict, init=False, repr=False
    )

    def __post_init__(self) -> None:
        self._admitted_pairs = {
            (e.mcp_name, e.user_safe_id) for e in self.admitted
        }
        self._queue_index = {
            (q.mcp_name, q.user_safe_id): q.queue_position for q in self.queued
        }

    def is_admitted(self, mcp_name: str, user_safe_id: str) -> bool:
        return (mcp_name, user_safe_id) in self._admitted_pairs

    def is_queued(self, mcp_name: str, user_safe_id: str) -> bool:
        return (mcp_name, user_safe_id) in self._queue_index

    def queue_position(self, mcp_name: str, user_safe_id: str) -> int | None:
        """1-based queue position for a queued user, else None."""
        return self._queue_index.get((mcp_name, user_safe_id))

    def admitted_users(self, mcp_name: str) -> list[str]:
        """Sorted user_safe_ids admitted for `mcp_name`."""
        return sorted(
            u for (m, u) in self._admitted_pairs if m == mcp_name
        )

    def queued_users(self, mcp_name: str) -> list[str]:
        """User_safe_ids queued for `mcp_name`, in queue order (position 1..N)."""
        return [
            q.user_safe_id
            for q in sorted(self.queued, key=lambda q: q.queue_position)
            if q.mcp_name == mcp_name
        ]


# ─── Catalog ceiling loader ──────────────────────────────────────────────────


def load_capacity_ceilings(catalog_dir: Path) -> dict[str, int]:
    """Read `isolation.resource_limits.max_concurrent_users` from each catalog
    YAML, overlaid on `DEFAULT_CAPACITY_CEILINGS`.

    The catalog is the single source of truth for the ceiling (`marionette.yml`
    declares `max_concurrent_users: 3`). Never raises — a YAML that fails to
    parse, lacks the field, or carries a non-int / negative value is skipped
    with a warning and the default stands. A bool is rejected (`True`/`False`
    are `int` subclasses but a nonsensical ceiling).
    """
    ceilings = dict(DEFAULT_CAPACITY_CEILINGS)
    if not catalog_dir.exists():
        logger.warning(
            'capacity load_capacity_ceilings: catalog_dir %s does not exist; '
            'using defaults', catalog_dir,
        )
        return ceilings

    for path in sorted(
        list(catalog_dir.glob('*.yml')) + list(catalog_dir.glob('*.yaml'))
    ):
        try:
            with path.open() as f:
                raw = yaml.safe_load(f)
        except (yaml.YAMLError, OSError) as exc:
            logger.warning(
                'capacity load_capacity_ceilings: skipping %s — %s: %s',
                path.name, type(exc).__name__, exc,
            )
            continue
        if not isinstance(raw, dict):
            continue
        name = raw.get('name')
        isolation = raw.get('isolation')
        if not isinstance(name, str) or not isinstance(isolation, dict):
            continue
        limits = isolation.get('resource_limits')
        if not isinstance(limits, dict):
            continue
        mx = limits.get('max_concurrent_users')
        if isinstance(mx, bool) or not isinstance(mx, int) or mx < 0:
            if mx is not None:
                logger.warning(
                    'capacity load_capacity_ceilings: %s has non-int/negative '
                    'max_concurrent_users %r — keeping default', path.name, mx,
                )
            continue
        ceilings[name] = mx
    return ceilings


# ─── Core enforcement ────────────────────────────────────────────────────────


def _running_pairs(
    existing_state: CategoryCExistingState | None,
) -> set[tuple[str, str]]:
    """`(mcp_name, user_safe_id)` of every currently-running category-C
    container — the incumbents that hold a slot."""
    if existing_state is None:
        return set()
    return {
        (info.mcp_name, info.user_safe_id)
        for info in existing_state.existing_containers.values()
    }


def enforce_capacity(
    desired_entries: list[PerUserContainerEntry],
    existing_state: CategoryCExistingState | None = None,
    *,
    ceilings: dict[str, int] | None = None,
) -> CapacityDecision:
    """Split desired category-C containers into admitted vs queued by ceiling.

    `desired_entries` is the category-C slice of RC1's desired state.
    `existing_state` carries the containers already running (incumbents);
    `None` means a cold boot with no incumbents. `ceilings` maps MCP name →
    max concurrent users; an MCP absent from the map is UNLIMITED. Defaults to
    `DEFAULT_CAPACITY_CEILINGS`.

    Per MCP, admission order is INCUMBENTS first (sorted by user_safe_id), then
    NEWCOMERS (sorted) — so a running user is never evicted by a lower-sorting
    newcomer (no churn), and the queue is deterministic + idempotent (running
    twice yields the same `CapacityDecision`). The first `ceiling` users are
    admitted; the rest are queued with 1-based positions in that same order.

    An MCP with no ceiling admits every desired user. An unsafe `user_safe_id`
    is rejected into `skipped_invalid` and consumes no slot. NEVER raises.
    """
    if ceilings is None:
        ceilings = DEFAULT_CAPACITY_CEILINGS

    running = _running_pairs(existing_state)

    # Resolve + validate + dedupe desired (mcp, user) pairs, keeping the first
    # entry seen for each pair so resource_type survives into `admitted`.
    entry_by_pair: dict[tuple[str, str], PerUserContainerEntry] = {}
    per_mcp_users: dict[str, list[str]] = {}
    skipped_invalid: list[tuple[str, str]] = []

    for entry in desired_entries:
        mcp_name = entry.mcp_name
        user_raw = entry.user_safe_id
        if not isinstance(user_raw, str) or not SAFE_ID_RE.match(user_raw):
            skipped_invalid.append((mcp_name, str(user_raw)))
            logger.warning(
                'capacity enforce_capacity: rejected unsafe user_safe_id=%r '
                'mcp=%s', user_raw, mcp_name,
            )
            continue
        pair = (mcp_name, user_raw)
        if pair in entry_by_pair:
            continue  # literal duplicate desired entry — keep one
        entry_by_pair[pair] = entry
        per_mcp_users.setdefault(mcp_name, []).append(user_raw)

    admitted: list[PerUserContainerEntry] = []
    queued: list[QueuedUser] = []
    applied_ceilings: dict[str, int] = {}

    for mcp_name in sorted(per_mcp_users):
        users = per_mcp_users[mcp_name]
        ceiling = ceilings.get(mcp_name)

        if ceiling is None:
            # Unlimited — admit everyone, deterministic order.
            for user in sorted(users):
                admitted.append(entry_by_pair[(mcp_name, user)])
            continue

        applied_ceilings[mcp_name] = ceiling

        # Incumbents (still-running, still-desired) first, then newcomers —
        # each group sorted for determinism. Incumbency beats sort order so a
        # live container is never evicted by a lower-sorting newcomer.
        incumbents = sorted(
            u for u in users if (mcp_name, u) in running
        )
        newcomers = sorted(
            u for u in users if (mcp_name, u) not in running
        )
        ordered = incumbents + newcomers

        for rank, user in enumerate(ordered):
            if rank < ceiling:
                admitted.append(entry_by_pair[(mcp_name, user)])
            else:
                queued.append(QueuedUser(
                    mcp_name=mcp_name,
                    user_safe_id=user,
                    queue_position=rank - ceiling + 1,  # 1-based
                ))

    decision = CapacityDecision(
        admitted=admitted,
        queued=queued,
        ceilings=applied_ceilings,
        skipped_invalid=skipped_invalid,
    )

    # ── Structured logging — one summary line + per-queued detail ───────────
    for q in sorted(decision.queued, key=lambda q: (q.mcp_name, q.queue_position)):
        logger.info(
            'capacity_queued mcp=%s user=%s queue_position=%d',
            q.mcp_name, q.user_safe_id, q.queue_position,
        )
    logger.info(
        'capacity_summary admitted=%d queued=%d skipped_invalid=%d ceilings=%s',
        len(decision.admitted), len(decision.queued),
        len(decision.skipped_invalid),
        ' '.join(f'{k}={v}' for k, v in sorted(applied_ceilings.items()))
        or 'none',
    )
    return decision


# ─── Status write-back ───────────────────────────────────────────────────────


def _current_status(opt_ins: list[Any], name: str) -> str | None:
    """Status of the opt-in entry named `name`, else None.

    A bare-string entry has the implicit `active` status (pre-RC2 form); a dict
    entry reports its `status`, defaulting to `active` when the key is absent.
    """
    for entry in opt_ins:
        if isinstance(entry, str) and entry == name:
            return _IMPLICIT_STATUS
        if isinstance(entry, dict) and entry.get('name') == name:
            status = entry.get('status')
            return status if isinstance(status, str) else _IMPLICIT_STATUS
    return None


def apply_capacity_statuses(
    settings: dict[str, Any],
    user_safe_id: str,
    decision: CapacityDecision,
) -> int:
    """Write a capacity decision back into one user's settings opt-in statuses.

    For every category-C MCP this user is opted into:
      - QUEUED  → status set to `provisioning_queued` (idempotent — a no-op if
                  it is already queued).
      - ADMITTED and currently `provisioning_queued` → flipped to `active`:
                  the visible "promoted, slot granted" transition (PRD §13.3
                  auto-grant). An admitted user in any OTHER status is left
                  untouched — RC3c / the reconciler owns the
                  `provisioning`→`active` create lifecycle; capacity only owns
                  the queued↔promoted edge.
      - rejected for an unsafe id, or not present in the decision at all → no
                  change.

    `settings` is mutated in place (normalised first so the keys exist).
    Returns the count of status mutations — callers re-persist the settings
    file only when this is > 0. NEVER raises.
    """
    normalize_agent_settings(settings)
    agent = settings.get('agent_settings')
    if not isinstance(agent, dict):
        return 0
    opt_ins = agent.get('mcp_opt_ins')
    if not isinstance(opt_ins, list):
        return 0

    opted_in = set(opt_ins_as_strings(opt_ins))
    changes = 0

    for mcp_name in sorted(CATEGORY_C_MCPS):
        if mcp_name not in opted_in:
            continue
        if decision.is_queued(mcp_name, user_safe_id):
            if _current_status(opt_ins, mcp_name) != QUEUED_STATUS:
                if set_opt_in_status(opt_ins, mcp_name, QUEUED_STATUS):
                    changes += 1
                    logger.info(
                        'capacity_status user=%s mcp=%s -> %s',
                        user_safe_id, mcp_name, QUEUED_STATUS,
                    )
        elif decision.is_admitted(mcp_name, user_safe_id):
            if _current_status(opt_ins, mcp_name) == QUEUED_STATUS:
                if set_opt_in_status(opt_ins, mcp_name, PROMOTED_STATUS):
                    changes += 1
                    logger.info(
                        'capacity_status user=%s mcp=%s -> %s (promoted)',
                        user_safe_id, mcp_name, PROMOTED_STATUS,
                    )

    return changes


__all__ = [
    'DEFAULT_CAPACITY_CEILINGS',
    'QUEUED_STATUS',
    'PROMOTED_STATUS',
    'QueuedUser',
    'CapacityDecision',
    'load_capacity_ceilings',
    'enforce_capacity',
    'apply_capacity_statuses',
]
