// Push-provider selection for the local-first push flow (PRD §2.6, deliverable
// 6 step 3 — "Provider selection").
//
// After the user names a no-remote local-first project ([showPushRepoNameDialog])
// the GitBar must decide WHICH provider to create the remote under:
//
//   - only GitHub linked  → use GitHub silently (no drawer);
//   - only GitLab linked  → use GitLab silently (no drawer);
//   - BOTH linked         → show a bottom-drawer selector so the user picks.
//
// This file owns ONLY that decision + the drawer. The actual create-remote &
// push using the chosen provider lands in the following tracker task. The pure
// helper [resolvePushProvider] is exported so the "which case am I in" logic is
// unit-testable without pumping a widget; [showPushProviderDrawer] is the sleek
// modal bottom sheet shown only in the both-linked case.
//
// The provider kinds come from [linkedProvidersControllerProvider] via
// `homeLinkedProviderKinds(ref)` (already lower-cased), so resolution reuses the
// app's single source of linked-provider truth (guardrail rule 3) rather than
// re-deriving it.

import 'package:flutter/material.dart';

import '../../core/widgets/provider_logo.dart';

/// Canonical provider keys understood by the push flow. Kept as plain strings
/// (matching [LinkedProvider.kind] / `homeLinkedProviderKinds`) so no schema
/// bump is needed if the server starts advertising more kinds.
const String kPushProviderGithub = 'github';
const String kPushProviderGitlab = 'gitlab';

/// Stable keys for the drawer widgets — asserted by the widget tests and the
/// GitBar wiring.
const Key kPushProviderDrawerKey = ValueKey('push-provider-drawer');
const Key kPushProviderGithubTileKey = ValueKey('push-provider-github');
const Key kPushProviderGitlabTileKey = ValueKey('push-provider-gitlab');

/// Outcome of deciding which provider a local-first push targets.
///
/// Either the provider is [resolved] up-front (exactly one linked → no drawer),
/// or selection is needed ([needsSelection] true) and [options] lists the
/// candidate providers to offer in the bottom-drawer (both linked).
@immutable
class PushProviderResolution {
  /// Resolved silently — no drawer; [provider] is the kind to use.
  const PushProviderResolution.resolved(this.provider)
      : options = const <String>[];

  /// The user must choose between [options] in a bottom-drawer.
  const PushProviderResolution.choose(this.options) : provider = null;

  /// The resolved provider kind, or `null` when [needsSelection] is true.
  final String? provider;

  /// The candidate provider kinds to offer in the drawer — non-empty only when
  /// [needsSelection] is true.
  final List<String> options;

  /// Whether a bottom-drawer must be shown (both providers linked).
  bool get needsSelection => provider == null;
}

/// Decide which provider to push a local-first project to, given the user's
/// linked-provider kinds (lower-cased, e.g. from `homeLinkedProviderKinds`).
///
///   - both github + gitlab linked → [PushProviderResolution.choose] (drawer);
///   - only gitlab linked          → resolved gitlab;
///   - only github linked / none   → resolved github (GitHub is always present
///     once signed in, so it is the safe fallback for an empty/unknown list).
PushProviderResolution resolvePushProvider(Iterable<String> linkedKinds) {
  final normalized = <String>{};
  for (final k in linkedKinds) {
    final n = k.trim().toLowerCase();
    if (n == kPushProviderGithub || n == kPushProviderGitlab) {
      normalized.add(n);
    }
  }
  final hasGithub = normalized.contains(kPushProviderGithub);
  final hasGitlab = normalized.contains(kPushProviderGitlab);
  if (hasGithub && hasGitlab) {
    return const PushProviderResolution.choose(
      <String>[kPushProviderGithub, kPushProviderGitlab],
    );
  }
  if (hasGitlab) {
    return const PushProviderResolution.resolved(kPushProviderGitlab);
  }
  // Only github, or an empty / unknown list → GitHub (always-present primary).
  return const PushProviderResolution.resolved(kPushProviderGithub);
}

/// Show the sleek provider-selection bottom-drawer. Resolves to the chosen
/// provider kind (`'github'` / `'gitlab'`), or `null` if the user dismissed it
/// without choosing. Only shown in the both-linked case ([options] has both).
Future<String?> showPushProviderDrawer(
  BuildContext context, {
  required List<String> options,
}) {
  return showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (_) => _PushProviderDrawer(options: options),
  );
}

class _PushProviderDrawer extends StatelessWidget {
  const _PushProviderDrawer({required this.options});

  final List<String> options;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      key: kPushProviderDrawerKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('Where should it live?',
                    style: theme.textTheme.titleMedium),
                const SizedBox(height: 4),
                Text(
                  'Create the new repository on your linked account.',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
          for (final kind in options) _providerTile(context, kind),
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  Widget _providerTile(BuildContext context, String kind) {
    final scheme = Theme.of(context).colorScheme;
    // Match the Linked Providers avatar treatment: dark fill + tinted Octocat
    // for GitHub, light fill for the multi-color GitLab tanuki.
    final (Color bg, Color? logoColor, Key key, String label) = switch (kind) {
      kPushProviderGithub => (
          scheme.onSurface,
          scheme.surface,
          kPushProviderGithubTileKey,
          'GitHub',
        ),
      kPushProviderGitlab => (
          Colors.white,
          null,
          kPushProviderGitlabTileKey,
          'GitLab',
        ),
      _ => (scheme.outline, scheme.surface, ValueKey('push-provider-$kind'),
          kind),
    };
    return ListTile(
      key: key,
      leading: CircleAvatar(
        backgroundColor: bg,
        child: ProviderLogo(kind: kind, size: 20, color: logoColor),
      ),
      title: Text(label),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => Navigator.of(context).pop(kind),
    );
  }
}
