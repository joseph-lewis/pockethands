// 3-step onboarding wizard — PocketHands' first-run experience.
// Implements steps 1–3 of PRD §7.8 (welcome → server URL → "Sign in with
// GitHub"). Step 4 (default-model picker) and account persistence are
// separate tracker items handled by later iterations.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'onboarding_controller.dart';
import 'steps/github_signin_step.dart';
import 'steps/server_url_step.dart';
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

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _StepIndicator(currentStep: state.currentStep, totalSteps: 3),
            Expanded(
              child: PageView(
                controller: _pageController,
                // The user advances via the per-step "Next" buttons —
                // disable horizontal swipes so they can't bypass the
                // server-reachable / signed-in gates.
                physics: const NeverScrollableScrollPhysics(),
                children: const [
                  WelcomeStep(),
                  ServerUrlStep(),
                  GitHubSignInStep(),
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
