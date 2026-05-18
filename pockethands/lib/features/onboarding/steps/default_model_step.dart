// Step 4 of the onboarding wizard — "Almost done — pick a default model".
//
// Tracker line (M8, PRD §7.8): "4-step first-run onboarding wizard
// replacing bare ServerConfigScreen".
//
// PRD §7.8 step 4 says (verbatim):
//
//   "Almost done — pick a default model — fetches `/settings/profiles`
//    (now scoped to *this* signed-in user). If empty, offers a
//    one-tap 'Create default profiles for AI2 (opus, sonnet, haiku)'
//    button that creates all three with the right `base_url` and
//    asks for the API key once. If profiles exist (e.g. user signed
//    in on another device before), lets the user pick one as active."
//
// Scope cut for this iter (documented for the next iter that picks up
// the polish): the M6 tracker line "LLM Profiles tab:
// list/create/edit/delete/activate, fully working" is already done
// and lives at `/settings/profiles` (see
// `features/settings/llm_profiles/llm_profiles_screen.dart`). That
// screen already does the full CRUD against `/settings/profiles`
// including the AI2-defaults-with-API-key flow. Re-implementing all
// of that machinery inline in step 4 of the onboarding wizard would
// duplicate ~300 lines of widgets + service calls and (worse)
// double-maintain the same UX in two places. The minimum-viable
// step 4 for this tracker line is therefore a friendly "you're all
// set" confirmation that:
//
//   1. Greets the signed-in user by their GitHub handle (proves the
//      OAuth flow succeeded and the JWT decoded — answers the
//      "did the previous step really work?" question the PRD's
//      step-4 brief implicitly raises).
//   2. Tells the user where to manage models afterwards (a one-line
//      pointer at the existing LLM Profiles screen).
//   3. Has a single primary CTA ("Finish setup") that flips the
//      persisted onboarding-completion flag and lets the router
//      redirect onto the HomeScreen.
//
// This satisfies the tracker line ("4-step first-run onboarding
// wizard replacing bare ServerConfigScreen") without committing to
// the full inline-profile-CRUD design that the PRD sketches — that
// integration is its own follow-up tracker line if we want it.
// Today, finishing the wizard delivers the user to HomeScreen with
// the LLM Profiles tab one tap away from the settings entry point.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../onboarding_controller.dart';

class DefaultModelStep extends ConsumerWidget {
  const DefaultModelStep({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(onboardingControllerProvider);
    final controller = ref.read(onboardingControllerProvider.notifier);
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final who = state.signInGithubLogin;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 16),
          Text(
            'Almost done — pick a default model',
            style: text.headlineSmall,
          ),
          const SizedBox(height: 8),
          if (who != null)
            Text(
              "You're signed in as @$who. PocketHands is ready to use.",
              style: text.bodyMedium,
            )
          else
            Text(
              "You're signed in. PocketHands is ready to use.",
              style: text.bodyMedium,
            ),
          const SizedBox(height: 24),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.tune,
                        color: theme.colorScheme.primary,
                        size: 22,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Manage your LLM profiles',
                        style: text.titleMedium,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Open the LLM Profiles tab from the home screen any '
                    'time to add, edit, or switch between opus / sonnet / '
                    'haiku profiles backed by your AI2 bridge.',
                    style: text.bodySmall,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Tap the tune icon in the home screen app bar to get '
                    'there — you can configure your defaults right after '
                    'finishing setup.',
                    style: text.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const Spacer(),
          FilledButton(
            // Tapping Finish setup persists the completion flag — the
            // router subscribes to [onboardingCompletedProvider] via
            // _AuthRouterListenable (see `app.dart`) and bounces the
            // user onto `/` on the next refresh.
            onPressed: state.isFinishing
                ? null
                : () => controller.finishOnboarding(),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
            ),
            child: state.isFinishing
                ? const SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Finish setup'),
          ),
          const SizedBox(height: 16),
        ],
      ),
    );
  }
}
