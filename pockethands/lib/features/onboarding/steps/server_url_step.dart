// "Where's your OpenHands server?" — formerly step 1 of the 4-step
// onboarding wizard (PRD §7.8). DORMANT as of 2026-05-27.
//
// PocketHands is now a single-tenant hosted product: every user logs
// in with GitHub/GitLab against `kDefaultServerBaseUrl` and gets
// their own per-user docker sandbox on our server. Asking them
// "where's your OpenHands server?" was confusing and unnecessary.
//
// The widget is kept in tree (not deleted) because if we ever ship a
// "host-your-own" tier, this is exactly the page we want — base URL
// input pre-filled with the default deployment, a reachability probe
// that fires on focus loss (or via an explicit "Test connection"
// button) with inline green-check / red-error feedback, plus a "How
// do I get one?" inline accordion pointing at §3 of the build plan.
//
// To re-enable: add `import 'steps/server_url_step.dart';` back to
// `onboarding_screen.dart`, drop `ServerUrlStep()` between
// `WelcomeStep()` and `GitHubSignInStep()` in the PageView's
// `children`, and bump `OnboardingController.totalSteps` back to 4
// (plus update the post-sign-in `currentStep: 2` → `currentStep: 3`
// in `signInWithGitHub()`).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../onboarding_controller.dart';

class ServerUrlStep extends ConsumerStatefulWidget {
  const ServerUrlStep({super.key});

  @override
  ConsumerState<ServerUrlStep> createState() => _ServerUrlStepState();
}

class _ServerUrlStepState extends ConsumerState<ServerUrlStep> {
  late final TextEditingController _textController;
  late final FocusNode _focusNode;

  @override
  void initState() {
    super.initState();
    final initial =
        ref.read(onboardingControllerProvider).baseUrl;
    _textController = TextEditingController(text: initial);
    _focusNode = FocusNode()..addListener(_onFocusChange);
  }

  void _onFocusChange() {
    if (!_focusNode.hasFocus) {
      // Lost focus — fire the probe (PRD §7.8 step 2).
      final state = ref.read(onboardingControllerProvider);
      if (state.baseUrl.trim().isNotEmpty &&
          state.pingStatus == PingStatus.idle) {
        ref.read(onboardingControllerProvider.notifier).probeServer();
      }
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChange);
    _focusNode.dispose();
    _textController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(onboardingControllerProvider);
    final controller = ref.read(onboardingControllerProvider.notifier);
    final text = Theme.of(context).textTheme;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 16),
          Text(
            "Where's your OpenHands server?",
            style: text.headlineSmall,
          ),
          const SizedBox(height: 8),
          Text(
            'Enter the base URL of your OpenHands deployment. '
            "We'll ping it to make sure it's reachable.",
            style: text.bodyMedium,
          ),
          const SizedBox(height: 24),
          TextField(
            controller: _textController,
            focusNode: _focusNode,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: 'Server URL',
              hintText: kDefaultServerBaseUrl,
              border: OutlineInputBorder(),
            ),
            onChanged: controller.setBaseUrl,
            onSubmitted: (_) => controller.probeServer(),
          ),
          const SizedBox(height: 12),
          _ProbeStatusRow(state: state),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: state.pingStatus == PingStatus.probing
                ? null
                : controller.probeServer,
            icon: const Icon(Icons.network_check),
            label: const Text('Test connection'),
          ),
          const SizedBox(height: 16),
          const _HowDoIGetOneAccordion(),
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
                  onPressed:
                      state.canAdvanceFromBaseUrl ? controller.next : null,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(52),
                  ),
                  child: const Text('Next'),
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

class _ProbeStatusRow extends StatelessWidget {
  const _ProbeStatusRow({required this.state});

  final OnboardingState state;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    switch (state.pingStatus) {
      case PingStatus.idle:
        return Text(
          'Tap "Test connection" or move focus to probe.',
          style: text.bodySmall,
        );
      case PingStatus.probing:
        return Row(
          children: [
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Text('Probing server…', style: text.bodySmall),
          ],
        );
      case PingStatus.reachable:
        return Row(
          children: [
            Icon(Icons.check_circle, color: scheme.primary, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                state.pingMessage ?? 'Server is reachable.',
                style: text.bodySmall?.copyWith(color: scheme.primary),
              ),
            ),
          ],
        );
      case PingStatus.unreachable:
        return Row(
          children: [
            Icon(Icons.error_outline, color: scheme.error, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                state.pingMessage ?? 'Could not reach the server.',
                style: text.bodySmall?.copyWith(color: scheme.error),
              ),
            ),
          ],
        );
    }
  }
}

class _HowDoIGetOneAccordion extends StatelessWidget {
  const _HowDoIGetOneAccordion();

  @override
  Widget build(BuildContext context) {
    return Theme(
      // Strip the default ExpansionTile divider so it looks like a link.
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.symmetric(vertical: 8),
        title: const Text('How do I get one?'),
        children: const [
          Text(
            'OpenHands is open source. The PocketHands build plan walks '
            'through provisioning a server on a Linux/WSL host (Docker, '
            'systemd, nginx, TLS) and pointing it at your preferred LLM '
            'provider. See §3 of AI2_OPENHANDS_FLUTTER_APP_BUILD_PLAN.md '
            'in the project repo for the full recipe.',
          ),
        ],
      ),
    );
  }
}
