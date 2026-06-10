// Local-first new-project entry (GOCODE_CHAT_HOME_UX §2.6 / deliverable 6).
//
// Reached by tapping the always-visible "New Project" row on the new-chat
// picker (NewChatPickerScreen, §2.5). This screen is the LANDING PAGE of the
// local-first flow: picking "New Project" means "start a fresh project that
// has NO git repo yet" — the user is dropped into a local git repo they can
// work in freely, and only later (on Push) is a remote auto-created.
//
// Scope (this iteration — tracker line "Tapping 'New Project' opens a working
// chat with a local repo and no remote; the agent can create files in it"):
// the landing page's "Start working" CTA now OPENS a working chat with NO
// cloned repo. It pre-mints a conversation id, kicks the background sandbox
// warmup with no repository (the sandbox boots empty), and `pushReplacement`s
// to the real [ChatScreen] carrying a LOCAL-FIRST [NewChatHandoff]
// (`repository == null`). Once the sandbox is READY the chat screen does a
// `POST /api/v1/git/local-init` so the agent works in a real `git init` repo.
//
// The FOLLOWING §2.6 tracker tasks build on this: Push-hidden-until-files /
// Pull-hidden-until-remote (GitBar), the on-Push name dialog + provider drawer,
// and the on-demand remote creation. Those reuse the local repo this step sets
// up; keeping each step independently verifiable.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../chat_screen.dart';
import 'new_chat_screen.dart' show NewChatHandoff;
import 'sandbox_warmup_controller.dart';

/// The landing page of the local-first new-project flow (§2.6), opened from the
/// "New Project" row of [NewChatPickerScreen]. A pushed go_router route
/// (registered in `app.dart`) so the device/app back button returns to the
/// picker.
class NewLocalProjectScreen extends ConsumerWidget {
  const NewLocalProjectScreen({super.key});

  /// go_router route name (used by `context.pushNamed`).
  static const String routeName = 'new-local-project';

  /// go_router route path. Sits under the top-level routes in `app.dart`.
  static const String routePath = '/new-local-project';

  /// Stable key for widget tests / navigation assertions.
  static const screenKey = ValueKey('new-local-project-screen');

  /// Stable key for the "Start working" CTA.
  static const startButtonKey = ValueKey('new-local-project-start');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Scaffold(
      key: screenKey,
      appBar: AppBar(title: const Text('New project')),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(Icons.create_new_folder_outlined,
                    size: 56, color: scheme.primary),
                const SizedBox(height: 16),
                Text(
                  'Start a local project',
                  style: text.titleLarge,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                Text(
                  "We'll set up a local git repo you can start working in right "
                  'away — no remote needed. The agent can create and edit files '
                  'immediately.',
                  style:
                      text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),
                const _LocalFirstPoint(
                  icon: Icons.cloud_off_outlined,
                  text: 'No remote until you push — work entirely locally first.',
                ),
                const SizedBox(height: 10),
                const _LocalFirstPoint(
                  icon: Icons.cloud_upload_outlined,
                  text:
                      'Push whenever you’re ready — we’ll create the '
                      'GitHub/GitLab repo for you.',
                ),
                const SizedBox(height: 28),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: startButtonKey,
                    onPressed: () => _startLocalProject(context, ref),
                    icon: const Icon(Icons.rocket_launch_outlined),
                    label: const Text('Start working'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Open a working chat backed by a LOCAL-FIRST (no-repo) sandbox (§2.6).
  ///
  /// Mirrors [NewChatScreen]'s optimistic launch: pre-mint the conversation id,
  /// kick the background warmup (with NO `selectedRepository`, so the sandbox
  /// boots empty), then `pushReplacement` to the real [ChatScreen] with a
  /// local-first [NewChatHandoff]. The chat screen `git init`s the sandbox once
  /// it reports READY. `pushReplacement` so the device back button from the chat
  /// returns to the picker, not this transient launcher.
  static void _startLocalProject(BuildContext context, WidgetRef ref) {
    final conversationId = generateConversationUuidV4();
    // Start warming the empty sandbox now so it's hot by the time the chat opens
    // (idempotent per id — the chat reads the same family-keyed warmup state).
    ref
        .read(sandboxWarmupControllerProvider(conversationId).notifier)
        .warmUp(
          conversationId: conversationId,
          // No repository → local-first; the sandbox boots empty.
          selectedRepository: null,
          gitProvider: 'github',
        );
    GoRouter.of(context).pushReplacementNamed(
      ChatScreen.routeName,
      pathParameters: {'id': conversationId},
      extra: const NewChatHandoff(
        // Null repository is the local-first signal (see NewChatHandoff).
        repository: null,
        gitProvider: 'github',
      ),
    );
  }
}

/// A single explanatory bullet on the local-first landing page: a leading icon
/// plus a line of copy, left-aligned within a constrained width so the points
/// read as a tidy list under the centered intro.
class _LocalFirstPoint extends StatelessWidget {
  const _LocalFirstPoint({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: scheme.primary),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              text,
              style: textTheme.bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}
