// Settings → Server screen (PRD §7.7 navigation map line:
// `/settings/server → ServerConfigScreen (base URL, JWT, test)`).
//
// Tracker line covered by THIS file:
//   "Theme toggle (System / Light / Dark) in Settings → Server
//    (see §7.8)"
//
// The PRD anchors the theme toggle inside the "Server" tab of
// Settings (§7.8 "Theme toggle (M8) … Settings → Server tab →
// 'Appearance' row: System (follows OS) | Light | Dark"). The full
// ServerConfigScreen (base URL, JWT, accounts list, sandbox cleanup,
// etc.) is still a future task — this iter introduces the screen
// shell with ONLY the Appearance row, and an in-line note pointing
// at the other planned rows. Subsequent tracker items will fill in
// the rest without renaming or renumbering the route.
//
// Deliberate scope cuts for this iter (each is a future tracker
// line — see §7.7 / §7.8 / §10.1):
//   - Base URL editor + reachability ping  → first-run wizard task.
//   - Accounts list with "+ Sign in with another GitHub account"
//     and yellow ⚠ on expired JWTs                      (PRD §7.8).
//   - Sandbox cleanup action                            (PRD §10.1).
//   - Highlight theme swap (`github`/`vs2015`) — depends on a
//     `flutter_highlight` dep that is not yet in the app
//     (out of scope for the toggle itself, per PRD §7.8 which
//      separates the toggle from the highlight-theme polish).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme/theme_controller.dart';

/// Screen at `/settings/server`. See file header for scope notes.
class ServerSettingsScreen extends ConsumerWidget {
  const ServerSettingsScreen({super.key});

  /// go_router path for this screen. Mirrors the `/settings/server`
  /// path called out in PRD §7.7's navigation map.
  static const String routePath = '/settings/server';

  /// go_router name for navigation by-name. Stable so deep links
  /// keep working when sibling Settings tabs land.
  static const String routeName = 'server-settings';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(themeModeProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Server')),
      body: ListView(
        children: <Widget>[
          // Appearance section — PRD §7.8 "Theme toggle (M8) …
          // Settings → Server tab → 'Appearance' row: System
          // (follows OS) | Light | Dark."
          const _SectionHeader(text: 'Appearance'),
          _ThemeModeTile(
            value: ThemeMode.system,
            groupValue: mode,
            title: 'System',
            subtitle: 'Follow the OS theme',
          ),
          _ThemeModeTile(
            value: ThemeMode.light,
            groupValue: mode,
            title: 'Light',
            subtitle: 'Bright background — useful in direct sunlight',
          ),
          _ThemeModeTile(
            value: ThemeMode.dark,
            groupValue: mode,
            title: 'Dark',
            subtitle: 'Default — easier on the eyes at night',
          ),
        ],
      ),
    );
  }
}

/// Static caption above a settings group. Plain Text so the screen
/// stays scannable on small phones (PRD §6.1: "Tap targets ≥ 44pt;
/// text never below 14sp by default.").
class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Text(
        text,
        style: Theme.of(context)
            .textTheme
            .labelLarge
            ?.copyWith(color: scheme.primary),
      ),
    );
  }
}

/// A single radio row for one of the three [ThemeMode] options.
class _ThemeModeTile extends ConsumerWidget {
  const _ThemeModeTile({
    required this.value,
    required this.groupValue,
    required this.title,
    required this.subtitle,
  });

  final ThemeMode value;
  final ThemeMode groupValue;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // RadioListTile.groupValue / onChanged are marked deprecated in
    // Flutter 3.41+ in favour of a `RadioGroup` ancestor. The pre-
    // release migration is non-trivial (the new RadioGroup is not
    // a drop-in for one-row-per-tile layouts on this SDK version)
    // and the deprecated APIs are still functional. Suppress the
    // info-level warnings for now; the migration is tracked as
    // future polish.
    // ignore: deprecated_member_use
    return RadioListTile<ThemeMode>(
      value: value,
      // ignore: deprecated_member_use
      groupValue: groupValue,
      title: Text(title),
      subtitle: Text(subtitle),
      // Reading the controller directly (vs. watching) — we only
      // need a one-shot write; the AsyncNotifier's state update
      // re-emits `themeModeProvider` and the parent rebuilds.
      // ignore: deprecated_member_use
      onChanged: (newMode) {
        if (newMode == null) return;
        ref.read(themeModeControllerProvider.notifier).setMode(newMode);
      },
    );
  }
}
