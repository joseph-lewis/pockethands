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

/// Body card shown ONLY when the user has 0 connected agents — the
/// "set up phone notifications" funnel CTA (PRD §5.1). Collapses to a
/// zero-size box while loading / errored or once ≥1 agent is paired, so it can
/// be included unconditionally in the home body.
class NotifyHomeSetupCard extends ConsumerWidget {
  const NotifyHomeSetupCard({super.key});

  /// Widget key on the card itself — lets tests assert presence.
  static const ValueKey<String> cardKey =
      ValueKey<String>('notify-home-setup-card');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(connectedAgentCountProvider).valueOrNull;
    // Only the "definitely zero agents" state shows the card. null = loading
    // or errored → render nothing (no nag before the count is known).
    if (count == null || count > 0) {
      return const SizedBox.shrink();
    }

    final scheme = Theme.of(context).colorScheme;
    return MaterialBanner(
      key: cardKey,
      backgroundColor: scheme.surfaceContainerHighest,
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
      leading: Icon(Icons.phonelink_ring_outlined, color: scheme.primary),
      content: const Text(
        'Get a phone notification when your AI agent finishes, errors, or '
        'needs you — free. Connect a coding agent to set it up.',
      ),
      actions: [
        TextButton(
          key: const ValueKey<String>('notify-home-setup-card-cta'),
          onPressed: () => context.pushNamed(ConnectAgentScreen.routeName),
          child: const Text('Set up'),
        ),
      ],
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
