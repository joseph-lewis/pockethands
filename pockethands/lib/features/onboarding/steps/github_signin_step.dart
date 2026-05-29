// Step 2 of the onboarding wizard — the OAuth sign-in surface.
//
// PRD "Login With Either" §5.4 / AC-F1: this step now renders ONE
// "Sign in with <provider>" button per provider the server advertises in
// `available_providers` (read from `/api/v1/web-client/config` via
// [webClientConfigProvider]). Buttons for unconfigured providers are
// hidden; the safe fallback when the config can't be read is GitHub-only
// (see [WebClientConfig.githubOnly]).
//
// The file keeps its legacy `github_signin_step.dart` / [GitHubSignInStep]
// name (the lower-touch path §5.2 authorises) even though it now hosts both
// providers — `onboarding_screen.dart`'s PageView import stays unchanged.
//
// Tap the GitHub button → opens `<baseUrl>/auth/github/login?redirect=
// oh://auth/callback` in a `flutter_web_auth_2` session; on success the
// controller captures the JWT and auto-advances to the default-model step.
// The GitLab button is rendered here but its tap handler lands in T-LE-F2
// (`OnboardingController.signInWithGitLab`); until then it is disabled.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/widgets/provider_logo.dart';
import '../../../services/web_client_config_service.dart';
import '../onboarding_controller.dart';

class GitHubSignInStep extends ConsumerWidget {
  const GitHubSignInStep({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(onboardingControllerProvider);
    final controller = ref.read(onboardingControllerProvider.notifier);
    final text = Theme.of(context).textTheme;
    // Which providers the server has configured. While the probe is in
    // flight (or if it fails) we fall back to GitHub-only so the screen
    // never renders with zero sign-in options.
    final config = ref.watch(webClientConfigProvider).maybeWhen(
          data: (c) => c,
          orElse: () => WebClientConfig.githubOnly,
        );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 16),
          Text('Sign in', style: text.headlineSmall),
          const SizedBox(height: 8),
          Text(
            'Sign in with the provider you used originally — or link a '
            'second provider later from Settings.',
            style: text.bodyMedium,
          ),
          const SizedBox(height: 32),
          if (config.hasGitHub) ...[
            _SignInButton(
              provider: 'GitHub',
              kind: 'github',
              status: state.signInStatus,
              onPressed: state.signInStatus == SignInStatus.signingIn
                  ? null
                  : controller.signInWithGitHub,
            ),
            const SizedBox(height: 16),
          ],
          if (config.hasGitLab) ...[
            _SignInButton(
              provider: 'GitLab',
              kind: 'gitlab',
              // T-5 wires the GitLab button live to
              // [OnboardingController.signInWithGitLab] (the handler was
              // already implemented mirroring the GitHub flow). Disabled
              // only while a sign-in is in flight, matching GitHub.
              status: state.signInStatus,
              onPressed: state.signInStatus == SignInStatus.signingIn
                  ? null
                  : controller.signInWithGitLab,
            ),
            const SizedBox(height: 16),
          ],
          _SignInStatusRow(state: state),
          const SizedBox(height: 24),
          const _SignInHint(),
          const Spacer(),
          // Single "Back" CTA: a successful sign-in auto-advances the
          // wizard to the default-model step via
          // [OnboardingController.signInWithGitHub], so there's no
          // "Done" affordance on this page. If the user wants to
          // change the server URL after a failure they can go back.
          OutlinedButton(
            onPressed: state.signInStatus == SignInStatus.signingIn
                ? null
                : controller.back,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
            ),
            child: const Text('Back'),
          ),
          const SizedBox(height: 16),
        ],
      ),
    );
  }
}

class _SignInButton extends StatelessWidget {
  const _SignInButton({
    required this.provider,
    required this.kind,
    required this.status,
    required this.onPressed,
  });

  /// Display name of the OAuth provider, e.g. `'GitHub'` or `'GitLab'`.
  final String provider;

  /// Canonical provider key (`'github'`/`'gitlab'`) driving [ProviderLogo].
  final String kind;
  final SignInStatus status;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final label = switch (status) {
      SignInStatus.idle => 'Sign in with $provider',
      SignInStatus.signingIn => 'Opening $provider…',
      SignInStatus.success => 'Signed in ✓',
      SignInStatus.cancelled => 'Try again',
      SignInStatus.notAllowed => 'Try a different account',
      SignInStatus.error => 'Retry sign-in',
    };
    // GitHub's mark is monochrome, so tint it to the button's foreground;
    // GitLab's tanuki carries its own brand colors, so leave it untinted
    // (mirrors the ProviderLogo convention used on Linked Providers, T-3b).
    final icon = status == SignInStatus.signingIn
        ? const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : ProviderLogo(
            kind: kind,
            size: 18,
            color: kind == 'gitlab'
                ? null
                : Theme.of(context).colorScheme.onPrimary,
          );
    return FilledButton.icon(
      onPressed: onPressed,
      icon: icon,
      label: Text(label),
      style: FilledButton.styleFrom(
        minimumSize: const Size.fromHeight(52),
      ),
    );
  }
}

/// The §5.4 "ⓘ" hint shown below the provider buttons. Reminds a returning
/// user to sign in with the provider they first used: the alias table only
/// links a second provider AFTER they sign in and link it from Settings, so
/// picking the wrong provider here spins up a fresh orphan account (§9
/// footgun). "the provider you used the first time" is bold per §5.4; the
/// inline help link is deferred for v1 (§5.4: "link is a no-op").
class _SignInHint extends StatelessWidget {
  const _SignInHint();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final base =
        theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    return Row(
      key: const ValueKey('onboarding-signin-hint'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.info_outline, size: 18, color: scheme.onSurfaceVariant),
        const SizedBox(width: 8),
        Expanded(
          child: Text.rich(
            TextSpan(
              style: base,
              children: [
                const TextSpan(
                  text: 'Already a PocketHands user? Sign in with ',
                ),
                TextSpan(
                  text: 'the provider you used the first time',
                  style: base?.copyWith(fontWeight: FontWeight.bold),
                ),
                const TextSpan(
                  text: '. You can link a second provider later from '
                      'Settings → Linked Providers, so next time you can '
                      'sign in with either one.',
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _SignInStatusRow extends StatelessWidget {
  const _SignInStatusRow({required this.state});

  final OnboardingState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    switch (state.signInStatus) {
      case SignInStatus.idle:
      case SignInStatus.signingIn:
        return const SizedBox.shrink();
      case SignInStatus.success:
        final who = state.signInGithubLogin;
        return Row(
          children: [
            Icon(Icons.check_circle, color: scheme.primary, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                who != null
                    ? 'Signed in as @$who.'
                    : 'Signed in.',
                style: text.bodySmall?.copyWith(color: scheme.primary),
              ),
            ),
          ],
        );
      case SignInStatus.cancelled:
      case SignInStatus.notAllowed:
      case SignInStatus.error:
        return Row(
          children: [
            Icon(Icons.error_outline, color: scheme.error, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                state.signInMessage ?? 'Sign-in failed.',
                style: text.bodySmall?.copyWith(color: scheme.error),
              ),
            ),
          ],
        );
    }
  }
}
