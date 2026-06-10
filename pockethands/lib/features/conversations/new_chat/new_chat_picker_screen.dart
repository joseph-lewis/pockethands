// New-chat picker page (GOCODE_CHAT_HOME_UX §2.5 / deliverable 5).
//
// Reached by tapping the Home "New chat" button (HomeNewChatButton, §2.4).
// Starting a chat today forces the user to drill into a project first; this
// page is the dedicated surface for "what do I start a chat under?".
//
// Scope of THIS iteration (tracker line):
//   "Tapping it navigates to the new-chat picker page (2.5)."
// That is purely the NAVIGATION wiring: the Home button now pushes this
// route, and this page exists as a real destination with an AppBar titled
// "New chat". The page BODY — search bar, the always-visible "New Project"
// row, and the recency-sorted project list — is built by the deliverable-5
// tracker tasks that follow (2.5 acceptance criteria). Until then the body
// is a clearly-labelled placeholder so the navigation is verifiable on its
// own without pulling deliverable-5 content forward.

import 'package:flutter/material.dart';

/// The page opened from the Home "New chat" button. A pushed go_router
/// route (registered in `app.dart`) so the device/app back button returns
/// to Home.
///
/// This is currently a navigation shell: the search bar + "New Project" row
/// + recency-sorted project list (§2.5) land in the next tracker tasks. The
/// scaffold, route, and stable keys are in place so the picker can be filled
/// in incrementally without re-touching the routing or the Home wiring.
class NewChatPickerScreen extends StatelessWidget {
  const NewChatPickerScreen({super.key});

  /// go_router route name (used by `context.pushNamed`).
  static const String routeName = 'new-chat-picker';

  /// go_router route path. Sits under the top-level routes in `app.dart`.
  static const String routePath = '/new-chat-picker';

  /// Stable key for widget tests / navigation assertions.
  static const screenKey = ValueKey('new-chat-picker-screen');

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: screenKey,
      appBar: AppBar(title: const Text('New chat')),
      // Placeholder body — replaced by the §2.5 picker content (search bar,
      // always-visible "New Project" row, recency-sorted projects) in the
      // following tracker tasks.
      body: const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Choose a project to start a chat under, or start a new project.',
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  }
}
