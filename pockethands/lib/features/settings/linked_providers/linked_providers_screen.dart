// Settings → Linked Providers screen (PRD §1.2, AC-F4, T-LE-F4).
//
// Renders the two well-known providers (GitHub + GitLab) SYMMETRICALLY:
// either one can be the user's canonical primary (the provider they
// first signed up with — "login with either", PRD §0). The primary is
// read from `/api/v1/auth/whoami`'s `primary_provider` field (T-LE-F7 /
// AC-F7) so the screen no longer parses the JWT client-side; while
// whoami is loading or after a transient failure it falls back to the
// active account's `userId` prefix (the JWT `sub`, e.g.
// `github:42229769` / `gitlab:7891011`), which resolves to the same
// canonical value. The remaining well-known provider is the
// "secondary": linked iff the server's linked-providers listing carries
// a token block for it.
//
// Layout (PRD §5.4 / AC-F4):
//
//   ┌────────────────────────────────────────────────────────────┐
//   │  ⚠ GitLab linking is not enabled on this server.           │  ← banner
//   ├────────────────────────────────────────────────────────────┤
//   │  [GH]  octocat                       [Unlink (disabled)]    │  ← PRIMARY
//   │        Primary account                                      │
//   ├────────────────────────────────────────────────────────────┤
//   │  [GL]  glab-user                     [Unlink]               │  ← linked secondary
//   │        Linked 3 days ago                                    │
//   └────────────────────────────────────────────────────────────┘
//
// Unlink rules (PRD §0 Scenario E / §1.2 / AC-9; mirrored from the
// server's `DELETE /linked-providers/github`): the PRIMARY provider is
// the identity the user is signed in as — its Unlink is DISABLED with
// an explanatory tooltip while no OTHER provider is linked (unlinking
// it would orphan the account). Once a second provider is linked the
// primary becomes removable (canonical id stays forever; the user can
// sign in with the other provider next time). The non-primary secondary
// is always removable when linked, or offers a "Link" affordance when
// not.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app.dart' show kSignInRoute;
import '../../../core/auth/auth_controller.dart';
import '../../../services/auth/whoami_service.dart';
import 'gitlab_link_service.dart';
import 'linked_provider.dart';
import 'linked_providers_controller.dart';
import 'linked_providers_service.dart';
import 'widgets/merge_dialog.dart';

class LinkedProvidersScreen extends ConsumerWidget {
  const LinkedProvidersScreen({super.key});

  /// go_router path. The matching route is wired up in T-GL-F6.
  static const String routePath = '/settings/linked-providers';

  /// go_router name for navigation by-name. Stable so deep links into
  /// Settings keep working when sibling tabs land later.
  static const String routeName = 'linked-providers';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final asyncProviders = ref.watch(linkedProvidersControllerProvider);
    final unsupported = ref.watch(gitlabLinkingUnsupportedProvider);
    // Primary provider comes from `/api/v1/auth/whoami` (AC-F7) so the
    // screen no longer parses the JWT client-side. While whoami is still
    // loading or after a transient failure, fall back to the active
    // account's canonical user id prefix (the JWT `sub`) — the canonical
    // id never changes, so the fallback resolves to the same value and
    // the screen never renders without a primary.
    final whoami = ref.watch(whoamiProvider).valueOrNull;
    final account = ref.watch(authControllerProvider).valueOrNull;
    final primaryKind =
        whoami?.primaryProvider ?? _primaryKindFromUserId(account?.userId);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Linked Providers'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
            onPressed: () =>
                ref.read(linkedProvidersControllerProvider.notifier).refresh(),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () =>
            ref.read(linkedProvidersControllerProvider.notifier).refresh(),
        child: asyncProviders.when(
          loading: () => const _CenteredScroller(child: _Spinner()),
          error: (err, _) => _CenteredScroller(
            child: _isUnauthorized(err)
                // T-FR-4 (PRD §2; AC-3): a stale JWT (PRD §0) bounces this
                // request off the reverse-proxy auth wall. The generic
                // "Retry" just re-throws the same 401 — offer an explicit
                // path back to onboarding so the user can mint a fresh JWT.
                ? _UnauthorizedErrorBlock(
                    message: (err as LinkedProvidersException).message ??
                        'Sign in again to load your linked providers.',
                    onSignIn: () {
                      ref.read(authControllerProvider.notifier).markSignedOut();
                      context.go(kSignInRoute);
                    },
                    onRetry: () => ref
                        .read(linkedProvidersControllerProvider.notifier)
                        .refresh(),
                  )
                : _ErrorBlock(
                    message: _humanizeError(err),
                    onRetry: () => ref
                        .read(linkedProvidersControllerProvider.notifier)
                        .refresh(),
                  ),
          ),
          data: (providers) => ListView(
            // Always scrollable so RefreshIndicator works even when
            // the list is short (one row).
            physics: const AlwaysScrollableScrollPhysics(),
            children: <Widget>[
              if (unsupported) const _UnsupportedBanner(),
              ..._buildProviderRows(context, ref, providers, primaryKind),
            ],
          ),
        ),
      ),
    );
  }

  /// Materialises the two well-known rows (primary first, then the
  /// secondary) in a stable order regardless of the order the server
  /// returned them in. Any unknown `kind` from a future server build is
  /// rendered at the bottom with a generic icon so the UI never
  /// silently drops a provider the user might care about.
  List<Widget> _buildProviderRows(
    BuildContext context,
    WidgetRef ref,
    List<LinkedProvider> providers,
    String primaryKind,
  ) {
    // Only github/gitlab are real primaries; an unknown prefix degrades
    // to github-primary so the screen still renders sensibly.
    final knownPrimary =
        (primaryKind == 'github' || primaryKind == 'gitlab')
            ? primaryKind
            : 'github';
    final secondaryKind = knownPrimary == 'github' ? 'gitlab' : 'github';

    final primaryProvider = _findByKind(providers, knownPrimary);
    final secondaryProvider = _findByKind(providers, secondaryKind);
    // "Other linked" (from the primary's perspective) governs whether
    // the primary's Unlink is enabled (PRD §1.2 / AC-9): the primary is
    // only removable once a second provider is linked.
    final hasOtherLinked = secondaryProvider != null;

    final extras = providers
        .where((p) => p.kind != 'github' && p.kind != 'gitlab')
        .toList(growable: false);

    return <Widget>[
      _ProviderRow(
        kind: knownPrimary,
        provider: primaryProvider,
        isPrimary: true,
        hasOtherLinked: hasOtherLinked,
      ),
      const Divider(height: 1),
      _ProviderRow(
        kind: secondaryKind,
        provider: secondaryProvider,
        isPrimary: false,
        hasOtherLinked: hasOtherLinked,
      ),
      for (final extra in extras) ...[
        const Divider(height: 1),
        _UnknownRow(provider: extra),
      ],
    ];
  }

  /// Parses the canonical-id prefix (`github` / `gitlab`) out of the JWT
  /// `sub` (e.g. `github:42229769`). Returns `github` for a null /
  /// prefix-less id so the screen always has a primary to render.
  static String _primaryKindFromUserId(String? userId) {
    if (userId == null) return 'github';
    final idx = userId.indexOf(':');
    if (idx <= 0) return 'github';
    return userId.substring(0, idx);
  }

  static LinkedProvider? _findByKind(
    List<LinkedProvider> providers,
    String kind,
  ) {
    for (final p in providers) {
      if (p.kind == kind) return p;
    }
    return null;
  }

  /// True only for the `reasonUnauthorized` (401) failure — the one case
  /// where retrying is futile because the JWT itself is dead. Every other
  /// reason keeps the generic error UI (PRD §2 T-FR-4).
  static bool _isUnauthorized(Object err) =>
      err is LinkedProvidersException &&
      err.reason == LinkedProvidersException.reasonUnauthorized;

  static String _humanizeError(Object err) {
    if (err is LinkedProvidersException) {
      if (err.message != null && err.message!.isNotEmpty) return err.message!;
      return 'Could not load linked providers (${err.reason}).';
    }
    return 'Could not load linked providers.';
  }
}

// ─── Banner ─────────────────────────────────────────────────────────

class _UnsupportedBanner extends StatelessWidget {
  const _UnsupportedBanner();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      color: scheme.surfaceContainerHighest,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, color: scheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'GitLab linking is not enabled on this server.',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }
}

// ─── Provider row (symmetric: works for either primary) ─────────────

class _ProviderRow extends ConsumerWidget {
  const _ProviderRow({
    required this.kind,
    required this.provider,
    required this.isPrimary,
    required this.hasOtherLinked,
  });

  /// `'github'` or `'gitlab'`.
  final String kind;

  /// The matching entry from the server listing, or `null` when this
  /// provider has no token block (i.e. not linked).
  final LinkedProvider? provider;

  /// Whether this row is the user's canonical primary (the provider the
  /// JWT `sub` names).
  final bool isPrimary;

  /// Whether a provider OTHER than the primary is linked — gates whether
  /// the primary's Unlink is enabled (PRD §1.2 / AC-9).
  final bool hasOtherLinked;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final linked = provider != null;
    final username = provider?.username ?? '';
    // T-3a defensive fallback: if the server hands back an all-digits
    // "username" (the JWT-`sub` numeric id leaking through when the backend
    // login resolution lags), show the provider display name ("GitHub")
    // instead of rendering a bare number. Keeps the UI resilient even before
    // the server-side handle fix is deployed.
    final hasRealName = username.isNotEmpty && !_isAllDigits(username);
    final title = hasRealName ? username : _displayName(kind);
    final subtitle = isPrimary
        ? 'Primary account'
        : (linked ? _linkedSubtitle(provider!.linkedAt) : 'Not linked');

    return ListTile(
      leading: _ProviderAvatar(kind: kind, icon: _iconFor(kind)),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: _buildTrailing(context, ref, linked),
    );
  }

  Widget? _buildTrailing(BuildContext context, WidgetRef ref, bool linked) {
    if (isPrimary) {
      // The primary is the identity the user is signed in as. It can
      // only be unlinked once another provider is linked, otherwise the
      // account would be left with no sign-in surface (PRD §0 Scenario
      // E / §1.2 / AC-9 — mirrors the server's 400 refusal).
      if (hasOtherLinked) {
        return TextButton(
          onPressed: () => _onUnlink(context, ref),
          child: const Text('Unlink'),
        );
      }
      return Tooltip(
        message: _primaryUnlinkBlockedTooltip(kind),
        child: const TextButton(
          onPressed: null,
          child: Text('Unlink'),
        ),
      );
    }
    if (linked) {
      return TextButton(
        onPressed: () => _onUnlink(context, ref),
        child: const Text('Unlink'),
      );
    }
    // Secondary, not linked → offer to link it. Only GitLab has a
    // Flutter link flow today; the GitHub-link affordance for a
    // GitLab-primary user is a documented follow-up (docs/follow_ups.md).
    if (kind == 'gitlab') {
      return FilledButton.tonal(
        onPressed: () => _onLink(context, ref),
        child: const Text('Link GitLab'),
      );
    }
    return null;
  }

  Future<void> _onLink(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final result = await ref
        .read(linkedProvidersControllerProvider.notifier)
        .linkGitlab();
    if (!context.mounted) return;
    switch (result) {
      case LinkResultOk(:final username):
        messenger?.showSnackBar(
          SnackBar(
            content: Text(
              username.isEmpty
                  ? 'GitLab linked.'
                  : 'GitLab linked as $username.',
            ),
          ),
        );
      case LinkResultConflict(:final conflictId, :final orphanChats):
        // The GitLab id already owns its own PocketHands account (PRD §0
        // Scenario C). No alias row was written server-side; the merge
        // dialog (AC-F5) offers Keep current / Migrate / Cancel and drives
        // `/merge`, refreshing the list on success — so nothing extra is
        // needed here beyond surfacing it.
        await MergeDialog.show(
          context,
          orphanProviderId: conflictId,
          orphanChats: orphanChats,
        );
      case LinkResultFailed(:final reason):
        messenger?.showSnackBar(
          SnackBar(content: Text(_linkFailureMessage(reason))),
        );
    }
  }

  Future<void> _onUnlink(BuildContext context, WidgetRef ref) async {
    final name = _displayName(kind);
    final username = provider?.username ?? '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Text('Unlink $name?'),
        content: Text(
          username.isEmpty
              ? 'Your $name access token will be removed from this server. '
                  'You can re-link at any time.'
              : '"$username" will be unlinked from this account. The access '
                  'token will be removed from this server. You can re-link '
                  'at any time.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            // Unlink is destructive (removes the access token). §3.UX
            // item 11 + the codebase convention (mcp_optout_confirm_dialog)
            // style the destructive confirm with the error color.
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogCtx).colorScheme.error,
              foregroundColor: Theme.of(dialogCtx).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: const Text('Unlink'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final notifier =
          ref.read(linkedProvidersControllerProvider.notifier);
      if (kind == 'github') {
        await notifier.unlinkGithub();
      } else {
        await notifier.unlinkGitlab();
      }
      if (!context.mounted) return;
      messenger?.showSnackBar(
        SnackBar(content: Text('$name unlinked.')),
      );
    } on LinkedProvidersException catch (e) {
      if (!context.mounted) return;
      messenger?.showSnackBar(
        SnackBar(content: Text(e.message ?? 'Could not unlink $name.')),
      );
    }
  }

  /// Tooltip shown on the disabled Unlink button of the primary row when
  /// no other provider is linked (PRD §0 Scenario E / AC-9). Explains
  /// the orphan-prevention rule so the affordance doesn't look broken.
  static String _primaryUnlinkBlockedTooltip(String kind) {
    final name = _displayName(kind);
    return 'Link a second provider before unlinking $name — otherwise '
        "you'd have no way to sign back in to this account.";
  }

  /// True iff [value] is non-empty and consists solely of ASCII digits — the
  /// shape of a leaked numeric provider id (T-3a). A GitHub/GitLab login may
  /// contain digits but never be all-digits, so this only ever suppresses the
  /// bare-id case, not a real handle like `octocat2`.
  static bool _isAllDigits(String value) {
    if (value.isEmpty) return false;
    return RegExp(r'^[0-9]+$').hasMatch(value);
  }

  static String _displayName(String kind) {
    switch (kind) {
      case 'github':
        return 'GitHub';
      case 'gitlab':
        return 'GitLab';
      default:
        return kind.isEmpty ? 'Provider' : kind;
    }
  }

  static IconData _iconFor(String kind) {
    switch (kind) {
      case 'github':
        return Icons.code;
      case 'gitlab':
        return Icons.account_tree_outlined;
      default:
        return Icons.help_outline;
    }
  }

  static String _linkFailureMessage(String reason) {
    switch (reason) {
      case LinkResult.reasonCancelled:
        return 'GitLab link cancelled.';
      case LinkResult.reasonTokenExchange:
        return 'GitLab rejected the link request. Check the server '
            'configuration and try again.';
      case LinkResult.reasonUserinfo:
        return 'Could not read your GitLab profile. Try again.';
      case LinkResult.reasonNetwork:
        return 'Network error while linking GitLab. Try again.';
      case LinkResult.reasonStateMismatch:
      case LinkResult.reasonStateExpired:
        return 'The link request expired. Try again.';
      case LinkResult.reasonIoError:
        return 'Could not open the GitLab sign-in page.';
      case LinkResult.reasonMalformedCallback:
      case LinkResult.reasonUnknownLinkState:
        return 'Unexpected response from the server. Try again.';
      case 'not_signed_in':
        return 'Sign in first, then link GitLab.';
      default:
        return 'Could not link GitLab ($reason).';
    }
  }

  /// Renders the `Linked <relative-time>` subtitle. Falls back to a
  /// plain "Linked" when the server omitted `linked_at` or the value
  /// was unparseable — we never want the subtitle to read "Linked
  /// null" or "Linked Invalid Date".
  static String _linkedSubtitle(DateTime? linkedAt) {
    if (linkedAt == null) return 'Linked';
    return 'Linked ${_relativeTime(linkedAt)}';
  }

  /// Tiny inline relative-time formatter — avoids pulling in `intl`
  /// or `timeago` for one subtitle. Outputs strings like `just now`,
  /// `3 minutes ago`, `2 hours ago`, `5 days ago`. For older entries
  /// (≥ 30 days) falls back to a yyyy-mm-dd date string so the user
  /// still gets a concrete reference point.
  static String _relativeTime(DateTime when) {
    final now = DateTime.now().toUtc();
    final past = when.toUtc();
    final delta = now.difference(past);
    if (delta.isNegative) return 'just now';
    if (delta.inSeconds < 60) return 'just now';
    if (delta.inMinutes < 60) {
      final m = delta.inMinutes;
      return m == 1 ? '1 minute ago' : '$m minutes ago';
    }
    if (delta.inHours < 24) {
      final h = delta.inHours;
      return h == 1 ? '1 hour ago' : '$h hours ago';
    }
    if (delta.inDays < 30) {
      final d = delta.inDays;
      return d == 1 ? '1 day ago' : '$d days ago';
    }
    final y = past.year.toString().padLeft(4, '0');
    final mo = past.month.toString().padLeft(2, '0');
    final d = past.day.toString().padLeft(2, '0');
    return 'on $y-$mo-$d';
  }
}

// ─── Unknown-kind row (future-proofing) ─────────────────────────────

class _UnknownRow extends StatelessWidget {
  const _UnknownRow({required this.provider});

  final LinkedProvider provider;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const _ProviderAvatar(
        kind: 'unknown',
        icon: Icons.help_outline,
      ),
      title: Text(provider.username.isEmpty ? provider.kind : provider.username),
      subtitle: Text('Linked (${provider.kind})'),
    );
  }
}

// ─── Shared widgets ─────────────────────────────────────────────────

class _ProviderAvatar extends StatelessWidget {
  const _ProviderAvatar({required this.kind, required this.icon});

  final String kind;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = switch (kind) {
      // GitLab brand orange, dialed back so it sits comfortably next
      // to Material 3 surface colors at both light and dark themes.
      'gitlab' => const Color(0xFFFC6D26),
      'github' => scheme.onSurface,
      _ => scheme.outline,
    };
    return CircleAvatar(
      backgroundColor: bg,
      foregroundColor: scheme.surface,
      child: Icon(icon, size: 20),
    );
  }
}

class _Spinner extends StatelessWidget {
  const _Spinner();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 48),
      child: Center(child: CircularProgressIndicator()),
    );
  }
}

class _ErrorBlock extends StatelessWidget {
  const _ErrorBlock({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.error_outline, size: 48),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          FilledButton.tonal(
            onPressed: onRetry,
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }
}

/// Dedicated error state for `reasonUnauthorized` (PRD §2 T-FR-4; AC-3).
/// Unlike [_ErrorBlock] — whose only affordance is a "Retry" that
/// re-throws the same 401 — this surfaces an explicit "Sign in again"
/// CTA that signs the user out and routes back to onboarding. The
/// "Retry" stays for parity but is de-emphasised (a [TextButton] below
/// the primary [FilledButton]).
class _UnauthorizedErrorBlock extends StatelessWidget {
  const _UnauthorizedErrorBlock({
    required this.message,
    required this.onSignIn,
    required this.onRetry,
  });

  final String message;
  final VoidCallback onSignIn;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.lock_outline, size: 48),
          const SizedBox(height: 12),
          Text(
            'Your session has expired.',
            style: theme.textTheme.titleMedium,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: onSignIn,
            child: const Text('Sign in again'),
          ),
          const SizedBox(height: 4),
          TextButton(
            onPressed: onRetry,
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }
}

/// Wraps an arbitrary child in a scrollable so [RefreshIndicator]
/// works even on the loading / error empty states (a non-scrollable
/// child swallows the pull gesture).
class _CenteredScroller extends StatelessWidget {
  const _CenteredScroller({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: [
        const SizedBox(height: 64),
        Center(child: child),
      ],
    );
  }
}
