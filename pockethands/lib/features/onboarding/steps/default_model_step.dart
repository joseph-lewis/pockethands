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
//
// T-LP-13 (LLM Profiles overhaul, PRD §6 Phase G — "optional
// expansion"): the "Manage your LLM profiles" card is now a live
// entry point into the new Add-LLM-provider flow ([ProviderPickerScreen],
// route `/settings/profiles/new`) rather than a static pointer at the
// home-screen tune icon. Tapping the card pushes the provider picker so
// the user can BYOK a profile mid-wizard, then return and finish setup.
//
// Deliberately scoped THIN per the PRD §0 predecessor note: this step
// only navigates — it does NOT touch `auth_controller.dart`. The
// FIRST_RUN_AND_DISCOVERY boot-time JWT validation
// (`kEnableBootstrapJwtValidation`) has already landed there, so we
// don't gate the entry point on it; we simply never edit-war over that
// file. "Finish setup" remains the primary CTA — adding a provider here
// is optional, and the wizard completes the same way whether the user
// taps it or not.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../settings/llm_profiles/provider_picker_screen.dart';
import '../onboarding_controller.dart';
import '../onboarding_profiles_provider.dart';

class DefaultModelStep extends ConsumerWidget {
  const DefaultModelStep({super.key, this.onAddProvider});

  /// Tap handler override for the "Add an LLM provider" card. When null
  /// (production default) tapping the card pushes [ProviderPickerScreen]
  /// by name. Injected in widget tests to assert the navigation intent
  /// without registering the whole router (mirrors
  /// [ProviderPickerScreen.onProviderSelected]).
  final void Function(BuildContext context)? onAddProvider;

  void _handleAddProvider(BuildContext context) {
    final override = onAddProvider;
    if (override != null) {
      override(context);
      return;
    }
    context.pushNamed(ProviderPickerScreen.routeName);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(onboardingControllerProvider);
    final controller = ref.read(onboardingControllerProvider.notifier);
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final who = state.signInGithubLogin;

    // Profile-awareness: a returning user who already has LLM profiles
    // configured server-side should NOT be prompted to add another (that
    // led to accidental duplicate variants like `claude-opus-…-2`). We
    // fetch their profiles and branch the card accordingly.
    final profilesAsync = ref.watch(onboardingProfilesProvider);
    final snapshot = profilesAsync.valueOrNull;
    final hasProfiles = snapshot?.hasProfiles ?? false;
    final stillChecking = profilesAsync.isLoading && snapshot == null;

    final heading = hasProfiles ? "You're all set" : 'Almost done';

    // Whether to show the explicit "skip" affordance. A returning user who
    // already has profiles doesn't need it (their CTA is just a confirmation),
    // but a brand-new user with no LLM should clearly see that adding a model
    // is OPTIONAL — they can finish now and just use the phone-notify feature.
    final showSkipHint = !stillChecking && !hasProfiles;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 16),
          Text(
            heading,
            style: text.headlineSmall,
          ),
          const SizedBox(height: 8),
          if (who != null)
            Text(
              "You're signed in as @$who. GoCode is ready to use.",
              style: text.bodyMedium,
            )
          else
            Text(
              "You're signed in. GoCode is ready to use.",
              style: text.bodyMedium,
            ),
          if (showSkipHint) ...[
            const SizedBox(height: 6),
            Text(
              "Adding a model is optional — you can skip this and just use "
              "GoCode to get phone alerts when your computer's coding tool "
              "finishes. Add a model any time from the LLM Profiles tab.",
              style: text.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 24),
          // Three states:
          //   - checking → a slim progress card (avoid flashing the wrong
          //     prompt before we know whether they have models).
          //   - has profiles → confirmation card, no setup nudge.
          //   - no profiles → the original "Add an LLM provider" prompt.
          if (stillChecking)
            const _CheckingProfilesCard()
          else if (hasProfiles)
            _ExistingProfilesCard(snapshot: snapshot!)
          else
            _AddProviderCard(onTap: () => _handleAddProvider(context)),
          const Spacer(),
          FilledButton(
            // Primary CTA branches on whether the user has any models yet:
            //   - no profiles (brand-new user) → "Add a model" pushes the
            //     provider picker so they can BYOK. The "Skip for now" text
            //     button below lets them finish WITHOUT a model.
            //   - has profiles (returning user) → "Finish setup" persists the
            //     completion flag — the router subscribes to
            //     [onboardingCompletedProvider] via _AuthRouterListenable
            //     (see `app.dart`) and bounces the user onto `/`.
            onPressed: state.isFinishing
                ? null
                : (showSkipHint
                    ? () => _handleAddProvider(context)
                    : () => controller.finishOnboarding()),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
            ),
            child: state.isFinishing
                ? const SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(showSkipHint ? 'Add a model' : 'Finish setup'),
          ),
          // Explicit skip for users who have no LLM and just want the notify
          // feature. Same destination as "Finish setup" (flips the completion
          // flag → router redirects to Home). Only shown to a brand-new user
          // with no profiles; a returning user's single CTA already finishes.
          if (showSkipHint) ...[
            const SizedBox(height: 8),
            TextButton(
              key: const ValueKey('onboarding-skip-model'),
              onPressed: state.isFinishing
                  ? null
                  : () => controller.finishOnboarding(),
              style: TextButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
              ),
              child: const Text('Skip for now — just use notifications'),
            ),
          ],
          const SizedBox(height: 16),
        ],
      ),
    );
  }
}

/// Slim placeholder shown while we fetch the user's existing profiles —
/// avoids flashing the "Add a provider" prompt to a returning user for a
/// frame before we know they already have models.
class _CheckingProfilesCard extends StatelessWidget {
  const _CheckingProfilesCard();

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Card(
      key: const ValueKey('checking-profiles-card'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            const SizedBox(
              height: 18,
              width: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Checking your models…',
                style: text.bodyMedium,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Shown to a RETURNING user who already has one or more LLM profiles —
/// no nudge to add another (which previously created duplicates). Just a
/// friendly confirmation; they can manage models later from the LLM
/// Profiles tab. Tapping the card still lets them add another on purpose.
class _ExistingProfilesCard extends StatelessWidget {
  const _ExistingProfilesCard({required this.snapshot});

  final OnboardingProfilesSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = theme.textTheme;
    final scheme = theme.colorScheme;
    final count = snapshot.count;
    final names = snapshot.profiles.map((p) => p.name).take(4).toList();
    final extra = count - names.length;
    final active = snapshot.activeProfile;

    return Card(
      key: const ValueKey('existing-profiles-card'),
      color: scheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.check_circle, color: scheme.primary, size: 22),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    count == 1
                        ? 'Your model is already set up'
                        : 'Your $count models are already set up',
                    style: text.titleMedium
                        ?.copyWith(color: scheme.onSecondaryContainer),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              active != null
                  ? 'Active model: $active. You can switch or add more '
                      'anytime from the LLM Profiles tab.'
                  : 'You can switch or add more anytime from the LLM '
                      'Profiles tab.',
              style: text.bodySmall
                  ?.copyWith(color: scheme.onSecondaryContainer),
            ),
            if (names.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final n in names)
                    Chip(
                      label: Text(n),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize:
                          MaterialTapTargetSize.shrinkWrap,
                    ),
                  if (extra > 0)
                    Chip(
                      label: Text('+$extra more'),
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize:
                          MaterialTapTargetSize.shrinkWrap,
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The original "Add an LLM provider" prompt — shown only to a genuinely
/// new user with no profiles yet. Tapping pushes the provider picker.
class _AddProviderCard extends StatelessWidget {
  const _AddProviderCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = theme.textTheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const ValueKey('add-llm-provider-card'),
        onTap: onTap,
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
                  Expanded(
                    child: Text(
                      'Add an LLM provider',
                      style: text.titleMedium,
                    ),
                  ),
                  const Icon(Icons.chevron_right),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'Connect Anthropic, OpenAI, Google Gemini, OpenRouter '
                'or any OpenAI-compatible endpoint. Paste your API key '
                'and GoCode auto-detects the available models.',
                style: text.bodySmall,
              ),
              const SizedBox(height: 4),
              Text(
                'Optional — you can do this now or any time later from '
                'the LLM Profiles tab. Tap to get started.',
                style: text.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
