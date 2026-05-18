// Step 3 of the onboarding wizard — "Sign in with GitHub".
// Per PRD §7.8 step 3 + §3.6 / §5.3:
// Tap the button → opens `<baseUrl>/auth/github/login?redirect=oh://auth/callback`
// in a `flutter_web_auth_2` session (ASWebAuthenticationSession on iOS /
// Custom Tab on Android). On success the server callback redirects to
// `oh://auth/callback?token=<jwt>` and the controller captures the JWT.
// Account persistence (`flutter_secure_storage` keyed by `account.<sub>`)
// and the step-4 default-model picker are deliberately NOT part of this
// task — they're separate tracker items handled by later iterations.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../onboarding_controller.dart';

class GitHubSignInStep extends ConsumerWidget {
  const GitHubSignInStep({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(onboardingControllerProvider);
    final controller = ref.read(onboardingControllerProvider.notifier);
    final text = Theme.of(context).textTheme;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 16),
          Text('Sign in with GitHub', style: text.headlineSmall),
          const SizedBox(height: 8),
          Text(
            "We'll redirect you to GitHub to authorize PocketHands against "
            'your OpenHands server. Your data on the server stays isolated '
            "per GitHub account — you only ever see your own chats, repos, "
            'profiles, and rules.',
            style: text.bodyMedium,
          ),
          const SizedBox(height: 32),
          _SignInButton(
            status: state.signInStatus,
            onPressed: state.signInStatus == SignInStatus.signingIn
                ? null
                : controller.signInWithGitHub,
          ),
          const SizedBox(height: 16),
          _SignInStatusRow(state: state),
          const Spacer(),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: controller.back,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(52),
                  ),
                  child: const Text('Back'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  // Step 4 (default-model picker) and post-onboarding
                  // navigation are intentionally deferred — see file
                  // header. For now this CTA is a no-op until persistence
                  // lands; visual disabled-state communicates that the
                  // wizard's last step is the sign-in itself.
                  onPressed: state.isSignedIn ? () {} : null,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(52),
                  ),
                  child: const Text('Done'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
        ],
      ),
    );
  }
}

class _SignInButton extends StatelessWidget {
  const _SignInButton({required this.status, required this.onPressed});

  final SignInStatus status;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final label = switch (status) {
      SignInStatus.idle => 'Sign in with GitHub',
      SignInStatus.signingIn => 'Opening GitHub…',
      SignInStatus.success => 'Signed in ✓',
      SignInStatus.cancelled => 'Try again',
      SignInStatus.notAllowed => 'Try a different account',
      SignInStatus.error => 'Retry sign-in',
    };
    final icon = status == SignInStatus.signingIn
        ? const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Icon(Icons.code);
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
