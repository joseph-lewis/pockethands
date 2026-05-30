// Profile-awareness for the final onboarding step.
//
// The "Almost done — pick a default model" step (default_model_step.dart)
// used to ALWAYS show an "Add an LLM provider" card, even to returning
// users who already have one or more LLM profiles configured server-side.
// That was contrary to PRD §7.8 step-4's intent ("If profiles exist (e.g.
// user signed in on another device before), let the user proceed without
// re-adding") and led to users creating accidental duplicate profiles
// (e.g. a second `claude-opus-4-…-2` variant of a model they already had).
//
// This provider fetches `GET /api/v1/settings/profiles` once for the
// signed-in user so the step can branch on "do you already have models?".
// It reuses the existing [profilesServiceProvider] + [ProfilesService.list]
// — same endpoint the LLM Profiles screen uses — so the result is scoped
// to the active account by the auth interceptor.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/server/server_config.dart';
import '../conversations/profiles_service.dart';

/// Lightweight snapshot of the user's existing LLM profiles, used only
/// by the onboarding final step to decide whether to prompt for setup.
@immutable
class OnboardingProfilesSnapshot {
  const OnboardingProfilesSnapshot({
    required this.profiles,
    this.activeProfile,
  });

  final List<LlmProfile> profiles;
  final String? activeProfile;

  bool get hasProfiles => profiles.isNotEmpty;
  int get count => profiles.length;
}

/// Fetches the signed-in user's LLM profiles for the onboarding final
/// step. autoDispose so it re-fetches each time the wizard is entered
/// (a returning user re-logging in should see their current server-side
/// profiles, not a stale cache).
///
/// On 401/403 (session not yet warm) or any error we treat the user as
/// having no known profiles — the step then falls back to the
/// "Add an LLM provider" prompt, which is the safe default (worst case a
/// returning user is offered setup they can ignore via "Finish setup").
final onboardingProfilesProvider =
    FutureProvider.autoDispose<OnboardingProfilesSnapshot>((ref) async {
  final service = ref.watch(profilesServiceProvider);
  final baseUrl = ref.watch(serverConfigProvider).baseUrl;
  final result = await service.list(baseUrl: baseUrl);
  return switch (result) {
    ListProfilesOk(:final profiles, :final activeProfile) =>
      OnboardingProfilesSnapshot(
        profiles: profiles,
        activeProfile: activeProfile,
      ),
    // Unauthorized / error → behave as "no profiles known" so the step
    // still renders (and offers setup) rather than blocking the wizard.
    _ => const OnboardingProfilesSnapshot(profiles: <LlmProfile>[]),
  };
});
