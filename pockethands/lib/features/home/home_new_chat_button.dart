// Home "New chat" button (GOCODE_CHAT_HOME_UX §2.4 / deliverable 4).
//
// Tracker line (this iteration):
//   "A clearly-labelled 'New' / 'New chat' button is visible on Home,
//    below the search bar and above the recent-chats list."
//
// Starting a chat today is unintuitive — you must drill into a project
// first (Home → project → ProjectDetailScreen FAB → NewChatScreen). This
// adds a prominent, always-visible primary action on the home surface so
// "start a new chat" is one tap away.
//
// Mount point: `home_screen.dart` body Column, BETWEEN `HomeSearchBar` and
// `Expanded(HomeBody)` — that guarantees it renders below the search bar
// and above the recent-chats list regardless of the body's scroll state
// (it lives in the fixed screen chrome, not inside the scrollable body).
//
// Scope of THIS iteration: visibility + label + placement + app-theme
// styling only. Wiring the tap to the new-chat picker page (§2.5,
// deliverable 5) is the NEXT tracker task — until that page exists the tap
// callback is an injectable no-op so the control is inert but present.

import 'package:flutter/material.dart';

/// A full-width filled primary action ("+ New chat") shown at the top of
/// the home body, directly under the search bar. Tasteful and matches the
/// app theme (a Material 3 [FilledButton.icon]).
///
/// [onPressed] is injected by the host so this widget stays presentation-
/// only. While the new-chat picker page (§2.5) doesn't exist yet the host
/// passes `null` / a no-op; the next tracker task wires the real
/// navigation. Passing `null` disables the button (the standard Material
/// affordance) without changing its footprint.
class HomeNewChatButton extends StatelessWidget {
  const HomeNewChatButton({super.key, this.onPressed});

  /// Stable key for widget tests / golden lookups.
  static const buttonKey = ValueKey('home-new-chat-button');

  /// Tapped to open the new-chat picker (§2.5). Null while the picker page
  /// is not yet wired (next task) — the button renders but is disabled.
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: SizedBox(
        width: double.infinity,
        child: FilledButton.icon(
          key: buttonKey,
          onPressed: onPressed,
          icon: const Icon(Icons.add),
          label: const Text('New chat'),
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(28),
            ),
          ),
        ),
      ),
    );
  }
}
