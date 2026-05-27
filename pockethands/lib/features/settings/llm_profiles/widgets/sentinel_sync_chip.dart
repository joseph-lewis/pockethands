// Sync-status chip for the "Default Sentinel Review Model" tile
// (SENTINEL_MULTI_TENANT PRD §7.2). Renders the outcome of the
// PocketHands → Sentinel profile sync as a small 🟢 / 🟠 / 🔴 chip
// directly below the tile, with tap-to-retry on failure.
//
// The chip is self-contained: it owns its own [SentinelSyncStatus]
// value type (a thin client mirror of the server's `SentinelSyncStatus`
// from PRD §5.1) so it can be unit/widget-tested in isolation without
// pulling in the settings service. The list screen wires it up later
// (tracker P3.3) by feeding it `settings.sentinelSync` and an
// `onRetry` that hits the admin resync endpoint (PRD §7.2 example).
//
// State table (PRD §7.2) — the four cases this widget renders:
//
//   1. `null` OR (`ok` && last_at older than the freshness window)
//        → no chip (clean / idle).  -> SizedBox.shrink()
//   2. `ok` and recent (within the freshness window)
//        → 🟢 "Synced <rel> ago".
//   3. `null` AND a Sentinel-review profile IS configured
//        → 🟠 "Sync pending".
//   4. `ok == false`
//        → 🔴 "Sync failed: <error>. Tap to retry."

import 'dart:async';

import 'package:flutter/material.dart';

/// Client mirror of the server's `SentinelSyncStatus` (PRD §5.1) —
/// the last result of pushing the user's Sentinel-review `LlmProfile`
/// to Sentinel. Surfaced in the UI as a [SentinelSyncChip].
@immutable
class SentinelSyncStatus {
  const SentinelSyncStatus({
    required this.ok,
    required this.lastAt,
    this.error,
    this.sentinelProviderId,
  });

  /// True when the last sync succeeded.
  final bool ok;

  /// When the last sync attempt completed (UTC on the wire).
  final DateTime lastAt;

  /// Failure detail when [ok] is false (e.g. `profile_not_found:gpt-4o`).
  final String? error;

  /// Sentinel-side provider id, handy for operator debugging. Optional.
  final String? sentinelProviderId;

  /// Parse the `sentinel_sync` block off `GET /api/v1/settings`
  /// (PRD §5.1 wire shape: `{ ok, last_at, error?, sentinel_provider_id? }`).
  /// Returns null for a missing/blank/malformed block so callers treat
  /// "never synced" and "couldn't parse" identically (no chip / pending).
  static SentinelSyncStatus? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final okRaw = raw['ok'];
    final lastAtRaw = raw['last_at'];
    final parsedLastAt =
        lastAtRaw is String ? DateTime.tryParse(lastAtRaw) : null;
    if (okRaw is! bool || parsedLastAt == null) return null;
    final err = raw['error'];
    final pid = raw['sentinel_provider_id'];
    return SentinelSyncStatus(
      ok: okRaw,
      lastAt: parsedLastAt,
      error: err is String && err.trim().isNotEmpty ? err.trim() : null,
      sentinelProviderId:
          pid is String && pid.trim().isNotEmpty ? pid.trim() : null,
    );
  }
}

/// The three visible chip variants (the hidden/clean case renders no chip).
enum _SyncChipKind { synced, pending, failed }

/// What [SentinelSyncChip] resolves the inputs down to before painting.
/// A null resolution means "render nothing".
@immutable
class _ResolvedChip {
  const _ResolvedChip({required this.kind, required this.label});
  final _SyncChipKind kind;
  final String label;
}

/// 🟢/🟠/🔴 sync-status chip for the Sentinel-review tile (PRD §7.2).
class SentinelSyncChip extends StatelessWidget {
  const SentinelSyncChip({
    super.key,
    required this.status,
    this.profileConfigured = false,
    this.onRetry,
    this.now,
    this.freshness = const Duration(minutes: 5),
  });

  /// The last sync result; null = never synced (or unparseable).
  final SentinelSyncStatus? status;

  /// Whether the user currently has a Sentinel-review profile selected.
  /// Drives the 🟠 "Sync pending" state when [status] is still null
  /// (selection saved, sync hasn't reported back yet — PRD §7.2 row 3).
  final bool profileConfigured;

  /// Tapping the 🔴 chip invokes this (PRD §7.2 — "Tap to retry."). Wired
  /// by the screen to the admin resync endpoint; null disables the tap.
  final Future<void> Function()? onRetry;

  /// Injectable clock so the "recent vs stale" decision is testable.
  /// Defaults to [DateTime.now] at build time.
  final DateTime? now;

  /// How recent a successful sync must be to still show the 🟢 chip
  /// (PRD §7.2 uses 5 minutes). After this it goes quiet (clean state).
  final Duration freshness;

  @override
  Widget build(BuildContext context) {
    final resolved = _resolve(now ?? DateTime.now());
    if (resolved == null) return const SizedBox.shrink();

    final scheme = Theme.of(context).colorScheme;
    final (Color color, IconData icon) = switch (resolved.kind) {
      _SyncChipKind.synced => (Colors.green.shade600, Icons.check_circle),
      _SyncChipKind.pending => (Colors.orange.shade700, Icons.sync),
      _SyncChipKind.failed => (scheme.error, Icons.error_outline),
    };

    final avatar = Icon(icon, color: color, size: 18);
    final label = Text(
      resolved.label,
      style: TextStyle(color: color),
      overflow: TextOverflow.ellipsis,
    );

    // Only the failure chip is interactive (tap-to-retry). An ActionChip
    // with a null onPressed renders as disabled, so we branch on kind to
    // keep the success/pending chips inert.
    if (resolved.kind == _SyncChipKind.failed) {
      return ActionChip(
        key: const ValueKey('sentinel_sync_chip'),
        avatar: avatar,
        label: label,
        tooltip: status?.error,
        onPressed: onRetry == null ? null : _handleRetry,
      );
    }

    return Chip(
      key: const ValueKey('sentinel_sync_chip'),
      avatar: avatar,
      label: label,
    );
  }

  void _handleRetry() {
    final cb = onRetry;
    if (cb != null) unawaited(cb());
  }

  /// Collapse the inputs into the one chip variant to paint (or null for
  /// "render nothing"), per the PRD §7.2 state table.
  _ResolvedChip? _resolve(DateTime nowTime) {
    final s = status;

    // Row 4 — failure wins regardless of age.
    if (s != null && !s.ok) {
      final err = s.error;
      final detail = (err == null || err.isEmpty) ? '' : ': $err';
      return _ResolvedChip(
        kind: _SyncChipKind.failed,
        label: 'Sync failed$detail. Tap to retry.',
      );
    }

    // Rows 1–2 — a successful sync shows 🟢 while fresh, then goes quiet.
    if (s != null && s.ok) {
      final age = nowTime.toUtc().difference(s.lastAt.toUtc());
      if (age <= freshness) {
        return _ResolvedChip(
          kind: _SyncChipKind.synced,
          label: 'Synced ${_relative(age)}',
        );
      }
      return null; // ok but stale → clean, no chip (row 1).
    }

    // Row 3 — never synced but a profile is selected → pending.
    if (profileConfigured) {
      return const _ResolvedChip(
        kind: _SyncChipKind.pending,
        label: 'Sync pending',
      );
    }

    // Row 1 — null and nothing configured → no chip.
    return null;
  }

  /// Compact relative label for the 🟢 chip. [age] is always within the
  /// freshness window, so this only ever produces seconds/minutes.
  static String _relative(Duration age) {
    final secs = age.inSeconds;
    if (secs < 0) return 'just now'; // clock skew guard
    if (secs < 60) return 'just now';
    final m = age.inMinutes;
    return '$m min${m == 1 ? '' : 's'} ago';
  }
}
