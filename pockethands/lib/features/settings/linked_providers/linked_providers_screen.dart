// Settings → Linked Providers screen (PRD §1.2, §7.7, T-GL-F5).
//
// Renders the list returned by [linkedProvidersControllerProvider] as
// two well-known rows — GitHub (always present, derived from the JWT)
// and GitLab (present iff the user has completed the OAuth link
// dance). Driven entirely by the controller; this file holds no
// business logic — just presentation + the unlink confirmation dialog.
//
// Layout (PRD T-GL-F5):
//
//   ┌────────────────────────────────────────────────────────────┐
//   │  ⚠ GitLab linking is not enabled on this server.           │  ← banner
//   │     (only shown when gitlabLinkingUnsupportedProvider==true)│
//   ├────────────────────────────────────────────────────────────┤
//   │  [GH]  octocat                                              │
//   │        Primary account                                      │  ← github row, no action
//   ├────────────────────────────────────────────────────────────┤
//   │  [GL]  glab-user                       [Unlink]             │  ← gitlab linked
//   │        Linked 3 days ago                                    │
//   ├────────────────────────────────────────────────────────────┤
//   │  [GL]  Not linked                      [Link GitLab]        │  ← gitlab not linked
//   └────────────────────────────────────────────────────────────┘
//
// Per PRD §5 rule 13 ("keep the existing GitHub-only flow 100%
// backward compatible") the GitHub row is non-actionable — there is
// deliberately no "Unlink GitHub" affordance, because the GitHub
// account *is* the login. Removing it would orphan the user's
// `~/.openhands/users/github:<id>/` namespace.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app.dart' show kSignInRoute;
import '../../../core/auth/auth_controller.dart';
import 'gitlab_link_service.dart';
import 'linked_provider.dart';
import 'linked_providers_controller.dart';
import 'linked_providers_service.dart';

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
              ..._buildProviderRows(context, ref, providers),
            ],
          ),
        ),
      ),
    );
  }

  /// Materialises the two well-known rows (GitHub, GitLab) in a
  /// stable order regardless of the order the server returned them
  /// in. Any unknown `kind` from a future server build is rendered
  /// at the bottom with a generic icon so the UI never silently
  /// drops a provider the user might care about.
  List<Widget> _buildProviderRows(
    BuildContext context,
    WidgetRef ref,
    List<LinkedProvider> providers,
  ) {
    final github = _findByKind(providers, 'github');
    final gitlab = _findByKind(providers, 'gitlab');
    final extras = providers
        .where((p) => p.kind != 'github' && p.kind != 'gitlab')
        .toList(growable: false);

    return <Widget>[
      // GitHub is the primary login per PRD §5 rule 13 — always
      // render the row even if (somehow) the server omitted it, so
      // the screen never looks like the user is signed out.
      _GithubRow(provider: github),
      const Divider(height: 1),
      _GitlabRow(provider: gitlab),
      for (final extra in extras) ...[
        const Divider(height: 1),
        _UnknownRow(provider: extra),
      ],
    ];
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

// ─── GitHub row ─────────────────────────────────────────────────────

class _GithubRow extends StatelessWidget {
  const _GithubRow({required this.provider});

  final LinkedProvider? provider;

  @override
  Widget build(BuildContext context) {
    final username = provider?.username ?? '';
    return ListTile(
      leading: const _ProviderAvatar(
        kind: 'github',
        icon: Icons.code,
      ),
      title: Text(username.isEmpty ? 'GitHub' : username),
      subtitle: const Text('Primary account'),
      // PRD §5 rule 13: GitHub is the login — no unlink affordance.
    );
  }
}

// ─── GitLab row ─────────────────────────────────────────────────────

class _GitlabRow extends ConsumerWidget {
  const _GitlabRow({required this.provider});

  final LinkedProvider? provider;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (provider == null) {
      return ListTile(
        leading: const _ProviderAvatar(
          kind: 'gitlab',
          icon: Icons.account_tree_outlined,
        ),
        title: const Text('GitLab'),
        subtitle: const Text('Not linked'),
        trailing: FilledButton.tonal(
          onPressed: () => _onLink(context, ref),
          child: const Text('Link GitLab'),
        ),
      );
    }
    final subtitle = _linkedSubtitle(provider!.linkedAt);
    return ListTile(
      leading: const _ProviderAvatar(
        kind: 'gitlab',
        icon: Icons.account_tree_outlined,
      ),
      title: Text(provider!.username.isEmpty ? 'GitLab' : provider!.username),
      subtitle: Text(subtitle),
      trailing: TextButton(
        onPressed: () => _onUnlink(context, ref),
        child: const Text('Unlink'),
      ),
    );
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
      case LinkResultFailed(:final reason):
        messenger?.showSnackBar(
          SnackBar(content: Text(_linkFailureMessage(reason))),
        );
    }
  }

  Future<void> _onUnlink(BuildContext context, WidgetRef ref) async {
    final username = provider?.username ?? '';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Unlink GitLab?'),
        content: Text(
          username.isEmpty
              ? 'Your GitLab access token will be removed from this server. '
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
          FilledButton.tonal(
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
      await ref
          .read(linkedProvidersControllerProvider.notifier)
          .unlinkGitlab();
      if (!context.mounted) return;
      messenger?.showSnackBar(
        const SnackBar(content: Text('GitLab unlinked.')),
      );
    } on LinkedProvidersException catch (e) {
      if (!context.mounted) return;
      messenger?.showSnackBar(
        SnackBar(content: Text(e.message ?? 'Could not unlink GitLab.')),
      );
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
