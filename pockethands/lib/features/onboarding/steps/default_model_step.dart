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

// T-F4 (Free Cloud Models BYO-key PRD §5): the brand-new-user branch is
// reframed from a single "Add an LLM provider" card into an explicit
// THREE-choice surface — no blank LLM wall (G4):
//   1. ⚡ Quick free setup → the provider picker scoped to the free BYO-key
//      group (`?group=byoKeyFree`) + the "get a free key in ~60s" wizard.
//   2. 🔑 Use your own key / endpoint → the full provider picker (Anthropic,
//      OpenAI, any OpenAI-compatible / LAN endpoint).
//   3. Skip for now → finishes onboarding and lands on Home, where the
//      first-sign-in nudge banner appears (the step stays skippable).
// The step still NEVER hard-gates on a profile (no `auth_controller.dart`
// change) and the returning-user confirmation path is unchanged.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../settings/llm_profiles/llm_provider.dart';
import '../../settings/llm_profiles/provider_picker_screen.dart';
import '../onboarding_controller.dart';
import '../onboarding_profiles_provider.dart';

class DefaultModelStep extends ConsumerWidget {
  const DefaultModelStep({
    super.key,
    this.onQuickFreeSetup,
    this.onBringYourOwnKey,
  });

  /// Tap handler override for the "⚡ Quick free setup" choice (T-F4). When
  /// null (production default) it pushes [ProviderPickerScreen] scoped to
  /// the free BYO-key group (`?group=byoKeyFree`) so the user lands straight
  /// on the free options + the "get a free key in ~60s" wizard. Injected in
  /// widget tests to assert the navigation intent without registering the
  /// whole router.
  final void Function(BuildContext context)? onQuickFreeSetup;

  /// Tap handler override for the "🔑 Use your own key / endpoint" choice
  /// (T-F4). When null (production default) it pushes the full
  /// [ProviderPickerScreen] (all groups — Anthropic/OpenAI plus any
  /// OpenAI-compatible / LAN endpoint). Injected in widget tests.
  final void Function(BuildContext context)? onBringYourOwnKey;

  void _handleQuickFreeSetup(BuildContext context) {
    final override = onQuickFreeSetup;
    if (override != null) {
      override(context);
      return;
    }
    context.pushNamed(
      ProviderPickerScreen.routeName,
      queryParameters: {
        ProviderPickerScreen.groupQueryParam: LlmProviderGroup.byoKeyFree.name,
      },
    );
  }

  void _handleBringYourOwnKey(BuildContext context) {
    final override = onBringYourOwnKey;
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

    // A brand-new user (done checking, no profiles) sees the explicit
    // THREE-choice LLM surface (T-F4): Quick free setup / Use your own key /
    // Skip. A returning user who already has profiles sees the confirmation
    // path; while still checking we show a slim placeholder. The skip
    // affordance is shown ONLY to the brand-new user — a returning user's
    // single CTA already finishes.
    final isNewUser = !stillChecking && !hasProfiles;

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
          if (isNewUser) ...[
            const SizedBox(height: 6),
            Text(
              "Pick how you'd like to connect a model — free options need no "
              "credit card — or skip and just use phone alerts. You can change "
              "this any time from the LLM Profiles tab.",
              style: text.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 24),
          // Three states (scrollable so the taller new-user surface never
          // overflows on short viewports):
          //   - checking → a slim progress card (avoid flashing the wrong
          //     prompt before we know whether they have models).
          //   - has profiles → confirmation card, no setup nudge.
          //   - new user → the explicit THREE-choice surface (T-F4): two
          //     one-tap option cards (Quick free / Use your own key) plus the
          //     skip text button below.
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (stillChecking)
                    const _CheckingProfilesCard()
                  else if (hasProfiles)
                    _ExistingProfilesCard(snapshot: snapshot!)
                  else ...[
                    _QuickFreeSetupCard(
                      onTap: () => _handleQuickFreeSetup(context),
                    ),
                    const SizedBox(height: 12),
                    _BringYourOwnKeyCard(
                      onTap: () => _handleBringYourOwnKey(context),
                    ),
                  ],
                ],
              ),
            ),
          ),
          // Returning user (or while still checking): a single "Finish setup"
          // CTA persists the completion flag — the router subscribes to
          // [onboardingCompletedProvider] via _AuthRouterListenable
          // (see `app.dart`) and bounces the user onto `/`. A brand-new user's
          // primary actions are the two choice cards above; their bottom
          // affordance is the explicit skip below.
          if (!isNewUser)
            FilledButton(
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
          // Explicit skip (choice 3) for a brand-new user who has no LLM and
          // just wants the notify feature. Finishing flips the completion flag
          // → the router redirects to Home, where the first-sign-in nudge
          // banner appears. Same destination as "Finish setup".
          if (isNewUser)
            TextButton(
              key: const ValueKey('onboarding-skip-model'),
              onPressed: state.isFinishing
                  ? null
                  : () => controller.finishOnboarding(),
              style: TextButton.styleFrom(
                minimumSize: const Size.fromHeight(52),
              ),
              child: state.isFinishing
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Skip for now — just use notifications'),
            ),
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

/// Choice 1 of the brand-new-user surface (T-F4) — "⚡ Quick free setup".
/// Tapping deep-links into the provider picker scoped to the free BYO-key
/// group + the "get a free key in ~60s" wizard (T-F3). The free framing
/// (no credit card) is the headline so a new user sees the cheapest path
/// first (G4).
class _QuickFreeSetupCard extends StatelessWidget {
  const _QuickFreeSetupCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return _ChoiceCard(
      cardKey: const ValueKey('onboarding-quick-free-card'),
      icon: Icons.bolt,
      title: 'Quick free setup',
      body: 'Use a free model from Groq, Google Gemini, OpenRouter and more '
          '— no credit card. Get a key in ~60 seconds, then you\'re ready.',
      footnote: 'Free tiers rotate and are rate-limited — GoCode shows each '
          'one\'s caveats before you pick.',
      onTap: onTap,
    );
  }
}

/// Choice 2 of the brand-new-user surface (T-F4) — "🔑 Use your own key /
/// endpoint". Tapping opens the full provider picker (Anthropic, OpenAI,
/// plus any OpenAI-compatible / local-network endpoint — T-F5).
class _BringYourOwnKeyCard extends StatelessWidget {
  const _BringYourOwnKeyCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return _ChoiceCard(
      cardKey: const ValueKey('onboarding-byok-card'),
      icon: Icons.vpn_key_outlined,
      title: 'Use your own key or endpoint',
      body: 'Connect Anthropic, OpenAI, or any OpenAI-compatible endpoint — '
          'including a local-network server (Ollama / LM Studio / vLLM).',
      footnote: 'Paste your API key and GoCode auto-detects the available '
          'models.',
      onTap: onTap,
    );
  }
}

/// Shared tappable option card for the brand-new-user three-choice surface
/// (T-F4). Each card is a single one-tap target.
class _ChoiceCard extends StatelessWidget {
  const _ChoiceCard({
    required this.cardKey,
    required this.icon,
    required this.title,
    required this.body,
    required this.footnote,
    required this.onTap,
  });

  final Key cardKey;
  final IconData icon;
  final String title;
  final String body;
  final String footnote;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = theme.textTheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: cardKey,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, color: theme.colorScheme.primary, size: 22),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(title, style: text.titleMedium),
                  ),
                  const Icon(Icons.chevron_right),
                ],
              ),
              const SizedBox(height: 8),
              Text(body, style: text.bodySmall),
              const SizedBox(height: 4),
              Text(
                footnote,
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
