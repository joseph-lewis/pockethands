// "Refresh models" action core (PRD T11 — BYOK & model-refresh
// audit/fix; tracker T11).
//
// T11 requires an explicit "Refresh models" affordance that re-fetches
// the endpoint's LIVE model list and reconciles it against the model(s)
// the user has already selected/saved:
//
//   - Still-valid selections are PRESERVED (kept selected).
//   - Selections whose model id is no longer returned are FLAGGED as
//     removed (surfaced to the user, not silently dropped).
//   - Newly-available models are reported so the picker can offer them.
//
// This file holds the PURE reconciliation core plus a thin service that
// runs [ModelDiscoveryService] and maps its typed result into a
// [RefreshModelsOutcome]. Keeping the diff pure (no I/O, no Flutter)
// makes it unit-testable WITHOUT any private key (T11 acceptance: "without
// requiring private keys"). The key NEVER appears in any field here — we
// only ever pass through the canned messages [ModelDiscoveryService]
// already guarantees are key-free (see its SECURITY note).

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'llm_provider.dart';
import 'model_discovery_service.dart';

/// Pure reconciliation of a set of previously-selected model ids against
/// the freshly-discovered live list. No I/O — unit-testable.
class RefreshModelsDiff {
  const RefreshModelsDiff({
    required this.preserved,
    required this.removed,
    required this.added,
    required this.live,
  });

  /// Previously-selected ids that ARE still present in the live list.
  /// These stay selected — the whole point of "preserve still-valid
  /// selections" (T11).
  final List<String> preserved;

  /// Previously-selected ids that are NO LONGER in the live list. These
  /// are surfaced to the user as removed/stale (T11: "flags removed
  /// models"), never silently dropped.
  final List<String> removed;

  /// Live ids that were NOT previously selected (newly available).
  final List<String> added;

  /// The full live list as returned by discovery (ordering preserved).
  final List<String> live;

  bool get hasRemovals => removed.isNotEmpty;

  /// Compute the diff. [previouslySelected] is the set of model ids the
  /// user had selected/saved before the refresh; [liveModels] is the
  /// freshly-discovered list. Ordering of [live] follows [liveModels];
  /// [preserved] follows [previouslySelected] order so the UI is stable.
  static RefreshModelsDiff compute({
    required List<String> previouslySelected,
    required List<DiscoveredModel> liveModels,
  }) {
    final liveIds = liveModels.map((m) => m.id).toList(growable: false);
    final liveSet = liveIds.toSet();
    final selectedSet = previouslySelected.toSet();

    final preserved = <String>[];
    final removed = <String>[];
    for (final sel in previouslySelected) {
      if (liveSet.contains(sel)) {
        preserved.add(sel);
      } else {
        removed.add(sel);
      }
    }
    final added = <String>[
      for (final id in liveIds)
        if (!selectedSet.contains(id)) id,
    ];

    return RefreshModelsDiff(
      preserved: preserved,
      removed: removed,
      added: added,
      live: liveIds,
    );
  }
}

/// Outcome of a "Refresh models" run: either a successful diff, or a
/// human-readable failure (mirrors [ModelDiscoveryResult]'s degradation
/// so the UI never gets stuck). The key is NEVER carried in [message].
sealed class RefreshModelsOutcome {
  const RefreshModelsOutcome();
}

/// Refresh succeeded — live list fetched and reconciled. [liveModels]
/// carries the full discovered objects (with display names) alongside
/// [diff], which only tracks ids for the pure reconciliation logic.
class RefreshModelsSuccess extends RefreshModelsOutcome {
  const RefreshModelsSuccess(this.diff, this.liveModels);
  final RefreshModelsDiff diff;
  final List<DiscoveredModel> liveModels;
}

/// Refresh failed (network, auth, empty, unsupported). [message] is the
/// canned, key-free string from discovery. The caller keeps the existing
/// selections untouched on failure (we never drop a selection just
/// because a refresh could not reach the endpoint).
class RefreshModelsFailure extends RefreshModelsOutcome {
  const RefreshModelsFailure(this.message);
  final String message;
}

/// Thin orchestrator: run discovery, then reconcile. No Flutter deps so
/// it can be constructed in a test with a fake [ModelDiscoveryService].
class RefreshModelsService {
  RefreshModelsService(this._discovery);

  final ModelDiscoveryService _discovery;

  /// Re-fetch the live model list for [provider] and reconcile against
  /// [previouslySelected]. On any discovery failure we return
  /// [RefreshModelsFailure] with the discovery's key-free message and do
  /// NOT mutate the caller's selections.
  Future<RefreshModelsOutcome> refresh({
    required LlmProvider provider,
    required String baseUrl,
    required String apiKey,
    required List<String> previouslySelected,
  }) async {
    final result = await _discovery.discover(
      provider: provider,
      baseUrl: baseUrl,
      apiKey: apiKey,
    );
    switch (result) {
      case ModelDiscoveryOk(:final models):
        return RefreshModelsSuccess(
          RefreshModelsDiff.compute(
            previouslySelected: previouslySelected,
            liveModels: models,
          ),
          models,
        );
      // Every non-success degrades to a key-free failure message and
      // leaves the caller's selections untouched. `message` is `String?`
      // on some variants — fall back to a canned string so we never
      // surface an empty error.
      case ModelDiscoveryUnauthorized(:final message):
        return RefreshModelsFailure(
            message ?? 'The saved key was rejected. Re-enter it to refresh.');
      case ModelDiscoveryUnsupported(:final message):
        return RefreshModelsFailure(message ??
            'This endpoint did not return a usable model list.');
      case ModelDiscoveryRateLimited(:final message):
        return RefreshModelsFailure(
            message ?? 'Rate-limited by the provider. Try again shortly.');
      case ModelDiscoveryError(:final message):
        return RefreshModelsFailure(message);
    }
  }
}

/// Riverpod-injectable singleton wrapping [modelDiscoveryServiceProvider]
/// (which already uses a plain, non-authenticated Dio — see that
/// provider's doc comment). Tests override this with a service built on
/// a stubbed discovery service.
final refreshModelsServiceProvider = Provider<RefreshModelsService>((ref) {
  return RefreshModelsService(ref.watch(modelDiscoveryServiceProvider));
});
