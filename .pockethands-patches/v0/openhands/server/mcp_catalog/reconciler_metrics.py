"""Reconciler metrics (T-MP-39, PRD §7.4).

Three metrics describe what the background per-user reconciler is doing:

  * ``per_user_resources_provisioned_total{category}`` — cumulative count of
    per-user MCP resources the reconciler successfully provisioned, keyed by
    isolation category. After the 2026-05-27 A→C promotion every wired action
    is category ``C``, so creates land under ``category="C"``; the label is kept
    (not hard-coded into the name) so the dimension stays honest if a legacy
    A/B action layer is ever re-wired.
  * ``reconciler_tick_errors_total`` — cumulative count of ticks that ended with
    a top-level error (``report.error is not None``). Per-action failures are
    NOT counted here — they are ``success=False`` records inside the tick report
    (visible via the status ring buffer + the per-tick summary log), and a
    single bad MCP never marks the whole tick as errored (the RC3c no-raise
    contract). This counter tracks tick-level failures only, matching its name.
  * ``reconciler_tick_duration_seconds`` — histogram of per-tick wall-clock
    duration.

**Backend selection (PRD §7.4: "Prometheus if present, else structured JSON").**
``app.py`` has no Prometheus exporter today, so the structured-JSON-log backend
is the live path. This module auto-detects ``prometheus_client`` at import: if
it is ever added to the deploy image, the SAME :meth:`ReconcilerMetrics.record_tick`
call feeds real ``Counter``/``Histogram`` objects with zero call-site changes.

Note on Prometheus naming: ``prometheus_client`` auto-appends ``_total`` to a
``Counter``'s exposed sample, so the Counters are created with the base names
``per_user_resources_provisioned`` / ``reconciler_tick_errors`` — they then
expose exactly ``..._total`` on ``/metrics``. The JSON-log + snapshot keys use
the full ``_total`` names verbatim so scrape configs match either backend.

A lightweight in-process mirror of the cumulative values is kept regardless of
backend so :meth:`ReconcilerMetrics.snapshot` works everywhere (handy for tests
and a possible future debug endpoint); under the Prometheus backend the registry
remains the authoritative scrape source.
"""
from __future__ import annotations

import json
import logging
from typing import TYPE_CHECKING, Any

from .per_user_category_c_actions import ActionKind

if TYPE_CHECKING:  # pragma: no cover - typing only, avoids an import cycle
    from .background_reconciler import ReconcilerTickReport

logger = logging.getLogger(__name__)

# Full metric names per PRD §7.4 / T-MP-39 — used verbatim as JSON-log + snapshot
# keys so a scrape config matches whether the backend is Prometheus or JSON.
METRIC_PROVISIONED_TOTAL = 'per_user_resources_provisioned_total'
METRIC_TICK_ERRORS_TOTAL = 'reconciler_tick_errors_total'
METRIC_TICK_DURATION_SECONDS = 'reconciler_tick_duration_seconds'

# Prometheus Counter BASE names: the client suffixes `_total` for us, so passing
# the base avoids a `..._total_total` sample. The Histogram name has no suffix
# issue (it exposes `_bucket`/`_sum`/`_count` off the base).
_PROM_PROVISIONED_BASE = 'per_user_resources_provisioned'
_PROM_TICK_ERRORS_BASE = 'reconciler_tick_errors'

try:  # pragma: no cover - presence is environment-dependent
    from prometheus_client import Counter, Histogram

    _PROMETHEUS_AVAILABLE = True
except ImportError:  # pragma: no cover - the live deploy image today
    _PROMETHEUS_AVAILABLE = False

__all__ = [
    'METRIC_PROVISIONED_TOTAL',
    'METRIC_TICK_DURATION_SECONDS',
    'METRIC_TICK_ERRORS_TOTAL',
    'ReconcilerMetrics',
    'prometheus_available',
    'reconciler_metrics',
]


def prometheus_available() -> bool:
    """True iff ``prometheus_client`` imported — i.e. the Prometheus backend is live."""
    return _PROMETHEUS_AVAILABLE


def _provisioned_by_category(report: 'ReconcilerTickReport') -> dict[str, int]:
    """Successful container-create actions in one tick, keyed by isolation category.

    Every wired create is a category-C action (``CREATE_C_CONTAINER``) after the
    A→C promotion, so successes count under ``"C"``. Returns ``{}`` (not
    ``{"C": 0}``) when nothing was provisioned, so an idle tick increments no
    label series.
    """
    n = sum(
        1
        for a in report.actions
        if a.kind is ActionKind.CREATE_C_CONTAINER and a.success
    )
    return {'C': n} if n else {}


class ReconcilerMetrics:
    """Records reconciler-tick metrics to Prometheus when available, else JSON logs.

    The default singleton (:func:`reconciler_metrics`) is what the background
    loop feeds. Tests construct their own instance — ``force_json=True`` pins the
    JSON backend even where ``prometheus_client`` is installed, and ``registry``
    isolates the Prometheus series from the global default registry.
    """

    def __init__(self, *, force_json: bool = False, registry: Any = None) -> None:
        self._use_prometheus = _PROMETHEUS_AVAILABLE and not force_json

        # Lightweight in-process mirror — maintained under BOTH backends so
        # snapshot() is always meaningful.
        self._provisioned_total: dict[str, int] = {}
        self._tick_errors_total = 0
        self._tick_count = 0
        self._duration_sum = 0.0

        if self._use_prometheus:  # pragma: no cover - no prometheus in test env
            kw: dict[str, Any] = {} if registry is None else {'registry': registry}
            self._c_provisioned = Counter(
                _PROM_PROVISIONED_BASE,
                'Per-user MCP resources successfully provisioned by the reconciler.',
                ['category'],
                **kw,
            )
            self._c_errors = Counter(
                _PROM_TICK_ERRORS_BASE,
                'Reconciler ticks that ended with a top-level error.',
                **kw,
            )
            self._h_duration = Histogram(
                METRIC_TICK_DURATION_SECONDS,
                'Wall-clock duration of one reconciler tick, in seconds.',
                **kw,
            )

    def record_tick(self, report: 'ReconcilerTickReport', duration_seconds: float) -> None:
        """Record one tick's metrics. NEVER raises.

        Called from ``reconciler_tick`` after the report is built. A metrics
        backend hiccup must never break the 60s loop, so the whole body is
        guarded — any failure is logged and swallowed.
        """
        try:
            provisioned = _provisioned_by_category(report)
            errored = report.error is not None
            dur = max(float(duration_seconds), 0.0)

            # In-process mirror (both backends).
            for category, count in provisioned.items():
                self._provisioned_total[category] = (
                    self._provisioned_total.get(category, 0) + count
                )
            if errored:
                self._tick_errors_total += 1
            self._tick_count += 1
            self._duration_sum += dur

            if self._use_prometheus:  # pragma: no cover - no prometheus in test env
                for category, count in provisioned.items():
                    if count:
                        self._c_provisioned.labels(category=category).inc(count)
                if errored:
                    self._c_errors.inc()
                self._h_duration.observe(dur)
            else:
                logger.info(
                    'reconciler_metrics %s',
                    json.dumps(
                        {
                            'metric': 'reconciler_tick',
                            METRIC_TICK_DURATION_SECONDS: round(dur, 6),
                            'ok': not errored,
                            'provisioned_this_tick': provisioned,
                            METRIC_PROVISIONED_TOTAL: dict(self._provisioned_total),
                            METRIC_TICK_ERRORS_TOTAL: self._tick_errors_total,
                        },
                        sort_keys=True,
                    ),
                )
        except Exception:  # noqa: BLE001 - metrics must never break a tick
            logger.exception('reconciler metrics record_tick failed')

    def snapshot(self) -> dict[str, Any]:
        """Current cumulative metric values from the in-process mirror.

        Ordered for human reading; ``backend`` says which exporter is live.
        """
        return {
            'backend': 'prometheus' if self._use_prometheus else 'json',
            METRIC_PROVISIONED_TOTAL: dict(self._provisioned_total),
            METRIC_TICK_ERRORS_TOTAL: self._tick_errors_total,
            'reconciler_tick_count': self._tick_count,
            'reconciler_tick_duration_seconds_sum': round(self._duration_sum, 6),
        }

    def reset(self) -> None:
        """Clear the in-process mirror (test isolation). Prometheus series persist."""
        self._provisioned_total.clear()
        self._tick_errors_total = 0
        self._tick_count = 0
        self._duration_sum = 0.0


# Process-wide singleton the background loop records into.
_METRICS = ReconcilerMetrics()


def reconciler_metrics() -> ReconcilerMetrics:
    """Return the process-wide reconciler metrics recorder (T-MP-39)."""
    return _METRICS
