// Home-screen GoCode Notify discoverability affordances
// (GOCODE_NOTIFY_ENHANCEMENT PRD §5.1 / T-A6).
//
// Notify is a core brand feature now, so it gets a glanceable entry point on
// the home screen — but the right affordance depends on whether the user has
// already paired a coding agent:
//
//   • 0 connected agents → a "Set up phone notifications" CARD in the body
//     (CTA → Connect screen), styled like `push_permission_banner.dart`. This
//     is the marketing funnel: a user who hasn't paired yet gets a prominent
//     nudge to do so.
//   • ≥1 connected agent → a compact "Notify" CHIP in the home app bar (next
//     to the gear) that deep-links to the Notify settings screen. Subtle, not
//     nagging — the card would be redundant once they're set up.
//
// Both widgets watch the SAME [connectedAgentCountProvider] and collapse to a
// zero-size box while the count is loading or errored (offline / signed out /
// server down), so neither nags before the data is known and they can be
// included unconditionally in their respective slots — same self-hiding
// contract as `PushPermissionBanner` / `FirstSignInBanner`.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/server/server_config.dart';
import '../settings/connect_agent/connect_agent_screen.dart';
import '../settings/connect_agent/connect_agent_service.dart';
import '../settings/notify/notify_settings_screen.dart';

/// Number of coding agents currently paired with this account, via
/// `GET /api/v1/notify/keys` ([ConnectAgentService.listKeys]).
///
/// Throws on an unauthorized / error / unconfigured response so the watching
/// widgets land in [AsyncError] and self-hide rather than guessing a count —
/// the home affordances must never nag while the real state is unknown.
final connectedAgentCountProvider = FutureProvider<int>((ref) async {
  final baseUrl = ref.watch(serverConfigProvider).baseUrl;
  final result =
      await ref.watch(connectAgentServiceProvider).listKeys(baseUrl: baseUrl);
  return switch (result) {
    ListKeysOk(:final agents) => agents.length,
    ListKeysUnauthorized() => throw StateError('unauthorized'),
    ListKeysError(:final message) => throw StateError(message),
  };
});

// ─── Dismiss persistence (UX fix batch #1, refinement 2026-06-04) ────
//
// The user can dismiss the setup card with ×. We want it to stop nagging
// people who genuinely don't want the feature WITHOUT permanently hiding
// it after a single accidental tap. So:
//   - Each × tap hides the card for the rest of THIS session AND bumps a
//     persisted dismiss counter.
//   - Once the counter reaches [kNotifyHomeSetupMaxDismissals] (3), the
//     card never shows again on this install. Because a dismiss hides the
//     card for the whole session, reaching 3 naturally spans ≥3 sessions
//     ("3 dismissals across 3 sessions").
//   - Connecting an agent hides it permanently anyway (count > 0 path).

/// Persisted-dismissal cap. After this many ×-taps the card is gone for good.
const int kNotifyHomeSetupMaxDismissals = 3;

/// `shared_preferences` key holding the lifetime ×-dismiss count (int).
const String kNotifyHomeSetupDismissCountPrefsKey =
    'notify_home_setup_dismiss_count';

/// Minimal persistence surface so tests can swap the
/// `shared_preferences`-backed impl for an in-memory fake.
abstract class NotifyHomeSetupDismissStore {
  Future<int> loadCount();
  Future<void> incrementCount();
}

/// Production store backed by `shared_preferences`.
class PrefsNotifyHomeSetupDismissStore implements NotifyHomeSetupDismissStore {
  const PrefsNotifyHomeSetupDismissStore();

  @override
  Future<int> loadCount() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(kNotifyHomeSetupDismissCountPrefsKey) ?? 0;
  }

  @override
  Future<void> incrementCount() async {
    final prefs = await SharedPreferences.getInstance();
    final next = (prefs.getInt(kNotifyHomeSetupDismissCountPrefsKey) ?? 0) + 1;
    await prefs.setInt(kNotifyHomeSetupDismissCountPrefsKey, next);
  }
}

/// In-memory store for tests.
class InMemoryNotifyHomeSetupDismissStore
    implements NotifyHomeSetupDismissStore {
  InMemoryNotifyHomeSetupDismissStore({int count = 0}) : _count = count;
  int _count;

  @override
  Future<int> loadCount() async => _count;

  @override
  Future<void> incrementCount() async => _count++;
}

/// Swappable store provider (overridden in tests).
final notifyHomeSetupDismissStoreProvider =
    Provider<NotifyHomeSetupDismissStore>(
  (ref) => const PrefsNotifyHomeSetupDismissStore(),
);

/// Visibility state for the setup card's dismiss gate.
@immutable
class NotifyHomeSetupDismissState {
  const NotifyHomeSetupDismissState({
    required this.dismissedThisSession,
    required this.lifetimeCount,
  });

  /// True once the user tapped × in this session (hide until next launch).
  final bool dismissedThisSession;

  /// Persisted lifetime ×-dismiss count.
  final int lifetimeCount;

  /// The card is permanently retired once the lifetime count hits the cap.
  bool get permanentlyHidden => lifetimeCount >= kNotifyHomeSetupMaxDismissals;

  /// Hide the card when dismissed this session OR permanently retired.
  bool get hidden => dismissedThisSession || permanentlyHidden;

  NotifyHomeSetupDismissState copyWith({
    bool? dismissedThisSession,
    int? lifetimeCount,
  }) =>
      NotifyHomeSetupDismissState(
        dismissedThisSession: dismissedThisSession ?? this.dismissedThisSession,
        lifetimeCount: lifetimeCount ?? this.lifetimeCount,
      );
}

/// Controller that loads the persisted dismiss count on construction and
/// handles a ×-tap (bump persisted count + hide for the session).
class NotifyHomeSetupDismissController
    extends StateNotifier<NotifyHomeSetupDismissState> {
  NotifyHomeSetupDismissController(this._store)
      : super(const NotifyHomeSetupDismissState(
          dismissedThisSession: false,
          lifetimeCount: 0,
        )) {
    // ignore: discarded_futures
    _load();
  }

  final NotifyHomeSetupDismissStore _store;

  Future<void> _load() async {
    final count = await _store.loadCount();
    if (!mounted) return;
    state = state.copyWith(lifetimeCount: count);
  }

  /// Handle a ×-tap: persist a higher count and hide for this session.
  Future<void> dismiss() async {
    // Optimistically hide + bump locally so the card vanishes instantly.
    state = state.copyWith(
      dismissedThisSession: true,
      lifetimeCount: state.lifetimeCount + 1,
    );
    await _store.incrementCount();
  }
}

final notifyHomeSetupDismissProvider = StateNotifierProvider<
    NotifyHomeSetupDismissController, NotifyHomeSetupDismissState>(
  (ref) =>
      NotifyHomeSetupDismissController(ref.watch(notifyHomeSetupDismissStoreProvider)),
);

/// Body card shown ONLY when the user has 0 connected agents — the
/// "set up phone notifications" funnel CTA (PRD §5.1). Collapses to a
/// zero-size box while loading / errored, once ≥1 agent is paired, or once
/// dismissed for the session — so it can be included unconditionally in the
/// home body.
///
/// Restyled 2026-06-04 (UX fix batch #1): the old raw [MaterialBanner] looked
/// out of place (full-bleed, hard divider, cramped 0-bottom padding). This is
/// now a soft rounded inline card that matches the app surface, with an
/// icon-in-a-tinted-circle, tidy copy, a dismiss (×), and a filled CTA.
class NotifyHomeSetupCard extends ConsumerWidget {
  const NotifyHomeSetupCard({super.key});

  /// Widget key on the card itself — lets tests assert presence.
  static const ValueKey<String> cardKey =
      ValueKey<String>('notify-home-setup-card');

  /// Widget key on the dismiss (×) action.
  static const ValueKey<String> dismissKey =
      ValueKey<String>('notify-home-setup-card-dismiss');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(connectedAgentCountProvider).valueOrNull;
    final dismiss = ref.watch(notifyHomeSetupDismissProvider);
    // Only the "definitely zero agents, not dismissed, not permanently
    // retired" state shows the card. null = loading or errored → render
    // nothing (no nag before the count is known). `dismiss.hidden` covers
    // both "dismissed this session" and "dismissed ≥3× across sessions".
    if (count == null || count > 0 || dismiss.hidden) {
      return const SizedBox.shrink();
    }

    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    return Padding(
      key: cardKey,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Material(
        color: scheme.primaryContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => context.pushNamed(ConnectAgentScreen.routeName),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.16),
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.phonelink_ring_outlined,
                    size: 20,
                    color: scheme.primary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Get phone alerts from your IDE',
                        style: text.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        "Link your computer's coding tool (Cursor, Claude "
                        "Code, OpenCode…) and know the moment a run on your "
                        "desk finishes, errors, or needs you — free.",
                        style: text.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                          height: 1.25,
                        ),
                      ),
                      const SizedBox(height: 10),
                      FilledButton.tonal(
                        key: const ValueKey<String>(
                          'notify-home-setup-card-cta',
                        ),
                        onPressed: () => context
                            .pushNamed(ConnectAgentScreen.routeName),
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 6,
                          ),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text('Connect my IDE'),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  key: dismissKey,
                  visualDensity: VisualDensity.compact,
                  iconSize: 18,
                  tooltip: 'Dismiss',
                  icon: Icon(
                    Icons.close,
                    color: scheme.onSurfaceVariant,
                  ),
                  onPressed: () => ref
                      .read(notifyHomeSetupDismissProvider.notifier)
                      .dismiss(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// App-bar chip shown ONLY when the user has ≥1 connected agent — a subtle
/// "Notify" deep-link into the Notify settings screen (PRD §5.1). Collapses to
/// a zero-size box while loading / errored or when 0 agents are paired (the
/// setup card covers that case instead), so it can sit unconditionally in the
/// home AppBar's actions.
class NotifyHomeChip extends ConsumerWidget {
  const NotifyHomeChip({super.key});

  /// Widget key on the chip itself — lets tests assert presence.
  static const ValueKey<String> chipKey =
      ValueKey<String>('notify-home-chip');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(connectedAgentCountProvider).valueOrNull;
    if (count == null || count < 1) {
      return const SizedBox.shrink();
    }

    return ActionChip(
      key: chipKey,
      avatar: const Icon(Icons.notifications_active_outlined, size: 18),
      label: const Text('Notify'),
      tooltip: 'GoCode Notify settings',
      onPressed: () => context.pushNamed(NotifySettingsScreen.routeName),
    );
  }
}
