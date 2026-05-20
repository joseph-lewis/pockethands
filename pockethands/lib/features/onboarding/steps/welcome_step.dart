// Step 1 of the onboarding wizard — welcome / pitch / "Get Started" button.
// Per PRD §7.8.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../onboarding_controller.dart';

class WelcomeStep extends ConsumerWidget {
  const WelcomeStep({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(onboardingControllerProvider.notifier);
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 32),
          Icon(
            Icons.waving_hand_outlined,
            size: 64,
            color: Theme.of(context).colorScheme.primary,
          ),
          const SizedBox(height: 24),
          Text(
            'Welcome to PocketHands',
            style: text.headlineMedium,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 16),
          Text(
            'A native mobile client for your self-hosted OpenHands server. '
            'Pick a project, pick a model, talk to an agent that is actually '
            'editing real cloned repos in Docker sandboxes — and walk away '
            'with your screen locked while it works.',
            style: text.bodyMedium,
            textAlign: TextAlign.center,
          ),
          const Spacer(),
          FilledButton(
            onPressed: controller.next,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
            ),
            child: const Text('Get Started'),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
