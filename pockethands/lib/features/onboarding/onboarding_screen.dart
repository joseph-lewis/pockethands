// 3-step onboarding wizard — PocketHands' first-run experience
// (PRD §7.8 + tracker line "4-step first-run onboarding wizard
// replacing bare ServerConfigScreen (see §7.8)").
//
// Step layout:
//   0 — Welcome / pitch / "Get Started"
//   1 — "Sign in with GitHub" OAuth flow
//   2 — "Almost done — pick a default model" (post-sign-in confirmation)
//
// 2026-05-27 — the "Server URL + Test connection" page (formerly
// step 1) was removed from the visible flow per product call: while
// PocketHands is a single-tenant hosted product, every user just
// needs to log in with their GitHub/GitLab account and gets a
// per-user docker sandbox on our server (kDefaultServerBaseUrl). The
// underlying [ServerUrlStep] widget and `serverConfigProvider`
// plumbing are intentionally kept in tree, dormant, so we can put
// the page back if we ever ship self-hosting again — see
// `steps/server_url_step.dart` for the dormant widget and
// `OnboardingState.baseUrl` (always seeded with kDefaultServerBaseUrl).
//
// The screen itself is a thin shell — page-level logic lives in the
// individual step widgets, all reading/writing through
// [onboardingControllerProvider]. The router redirect (see `app.dart`)
// reads [onboardingCompletedProvider] to know when to stop sending
// signed-in users back here.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'onboarding_controller.dart';
import 'steps/default_model_step.dart';
import 'steps/github_signin_step.dart';
// NOTE: `steps/server_url_step.dart` is intentionally NOT imported
// here — it's dormant (see screen-file header). The file remains in
// tree so we can re-import + drop ServerUrlStep() back into the
// PageView below if self-hosting comes back.
import 'steps/welcome_step.dart';

class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  final PageController _pageController = PageController();

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _syncPage(int target) {
    if (!_pageController.hasClients) return;
    final current = _pageController.page?.round() ?? 0;
    if (current == target) return;
    _pageController.animateToPage(
      target,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeInOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(onboardingControllerProvider);
    // Keep the PageView in lock-step with the controller state.
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncPage(state.currentStep));

    // NAV_OVERHAUL AC-12 — back-button EXEMPTION (intentional).
    // This Scaffold has NO AppBar and therefore NO back arrow by design:
    // onboarding is the first-run AUTH LANDING (the router redirect in
    // `app.dart` sends unauthenticated users here as the stack root via
    // `goNamed`, NOT a `push`). There is no "previous screen" to pop to —
    // the per-step "Next" gates + disabled swipe physics are the only
    // forward path, and step 1 is GitHub OAuth. So the universal
    // "every pushed screen needs a back arrow" rule (AC-1) does not apply
    // here; this is the documented exception per PRD §3 AC-12. Do NOT add
    // an AppBar/BackButton to "fix" the missing back arrow.
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _StepIndicator(
              currentStep: state.currentStep,
              totalSteps: OnboardingController.totalSteps,
            ),
            Expanded(
              child: PageView(
                controller: _pageController,
                // The user advances via the per-step "Next" buttons —
                // disable horizontal swipes so they can't bypass the
                // server-reachable / signed-in gates.
                physics: const NeverScrollableScrollPhysics(),
                children: const [
                  WelcomeStep(),
                  // ServerUrlStep() — dormant; see screen-file header
                  // and `steps/server_url_step.dart` for the why.
                  GitHubSignInStep(),
                  DefaultModelStep(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StepIndicator extends StatelessWidget {
  const _StepIndicator({required this.currentStep, required this.totalSteps});

  final int currentStep;
  final int totalSteps;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
      child: Row(
        children: List.generate(totalSteps, (i) {
          final active = i <= currentStep;
          return Expanded(
            child: Container(
              height: 4,
              margin: EdgeInsets.only(right: i == totalSteps - 1 ? 0 : 6),
              decoration: BoxDecoration(
                color: active
                    ? scheme.primary
                    : scheme.primary.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          );
        }),
      ),
    );
  }
}
