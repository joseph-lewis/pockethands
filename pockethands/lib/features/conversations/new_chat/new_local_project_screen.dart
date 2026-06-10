// Local-first new-project entry (GOCODE_CHAT_HOME_UX §2.6 / deliverable 6).
//
// Reached by tapping the always-visible "New Project" row on the new-chat
// picker (NewChatPickerScreen, §2.5). This screen is the LANDING PAGE of the
// local-first flow: picking "New Project" means "start a fresh project that
// has NO git repo yet" — the user is dropped into a local git repo they can
// work in freely, and only later (on Push) is a remote auto-created.
//
// Scope note (this iteration — the §2.5 tracker line "Tapping 'New Project'
// enters the local-first flow (2.6)"): this iteration delivers the NAVIGATION
// entry only — the picker row now routes here, and this page introduces the
// local-first concept. The heavy lifting of §2.6 (server-side `git init` in
// the sandbox, opening the working chat, Push-hidden-until-files /
// Pull-hidden-until-remote, on-demand remote creation) lands in the FOLLOWING
// §2.6 tracker tasks. Those tasks flesh out the "Start" action on this page;
// keeping the entry separate keeps each step independently verifiable.

import 'package:flutter/material.dart';

/// The landing page of the local-first new-project flow (§2.6), opened from the
/// "New Project" row of [NewChatPickerScreen]. A pushed go_router route
/// (registered in `app.dart`) so the device/app back button returns to the
/// picker.
class NewLocalProjectScreen extends StatelessWidget {
  const NewLocalProjectScreen({super.key});

  /// go_router route name (used by `context.pushNamed`).
  static const String routeName = 'new-local-project';

  /// go_router route path. Sits under the top-level routes in `app.dart`.
  static const String routePath = '/new-local-project';

  /// Stable key for widget tests / navigation assertions.
  static const screenKey = ValueKey('new-local-project-screen');

  @override
  Widget build(BuildContext context) {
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
              ],
            ),
          ),
        ),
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
