// Settings hub — the grouped destination index for GoCode settings.
//
// Built by POCKETHANDS_NAV_OVERHAUL.md Phase 3 (T-NV-H1), replacing the
// Phase 0 flat placeholder. The Home AppBar's gear icon pushes here so the
// previously-inline settings entries live in one uncluttered place with
// working back navigation (AC-5, AC-6, AC-7, AC-8).
//
// Structure (PRD §AC-7) — a grouped ListView of sections, each row a shared
// [_SettingsRow] (leading icon, title, optional subtitle, trailing chevron)
// that PUSHES its target route by name so the target gets a back arrow:
//   • Profile & Account — Linked Providers.
//   • AI & Agents       — LLM Profiles, System Prompt, Rules (Global),
//                         MCP (Global), MCP Catalog, Agent Config Sync.
//   • Knowledge         — Knowledge Store Health.
//   • Diagnostics       — Active Runs, Server & Appearance.
//   • About             — app version (T-NV-H2) + OpenHands docs link.
//
// The **About** section (T-NV-H2) shows the build version and a tappable
// OpenHands-docs row. `package_info_plus` is NOT a dependency and the PRD
// (§7 / file whitelist) forbids adding packages here, so the version string
// is mirrored by hand from pubspec.yaml's `version:` field — keep them in
// sync on every version bump. `url_launcher` is only a transitive dep (not
// declared), so importing it would raise depend_on_referenced_packages;
// instead the docs row copies the URL to the clipboard (§3.UX item 12).
//
// Orphaned-route wiring (T-NV-S3): the only still-orphaned, real route from
// the QA W3/W4/W6 family is **Active Runs** (`/active`, W3) — now wired into
// Diagnostics below. W4 (System Prompt / Rules — Global / MCP — Global) and
// W6 (Server & Appearance) were already wired above in T-NV-H1 (iter-007).
// The three screen names the PRD lists for T-NV-S3 (notification_history /
// oauth_logs / secret_metadata) do NOT exist anywhere in the codebase — see
// docs/follow_ups.md for the documented discrepancy and rationale.
//
// Deliberately deferred to keep this task narrowly scoped:
//   • **Rules — Project** is intentionally omitted: its route
//     (`/conversations/:id/rules`) requires a conversation id, so it is
//     conversation-scoped and reached from the chat overflow menu, not a
//     global settings destination.
//
// IMPORTANT: keep the class name + route constants stable so callers
// (Home gear icon, app.dart route) don't need to change.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/api/api_client.dart';
import '../../../core/auth/auth_controller.dart';
import '../../../core/auth/logout_service.dart';
import '../../../core/server/server_config.dart';
import '../../../services/push_notification_service.dart';
import '../../active_runs/active_runs_screen.dart';
import '../../local_models/model_manager_screen.dart';
import '../agent_config_sync/project_configs_screen.dart';
import '../knowledge_health/knowledge_health_screen.dart';
import '../linked_providers/linked_providers_screen.dart';
import '../llm_profiles/llm_profiles_screen.dart';
import '../mcp/mcp_global_screen.dart';
import '../mcp_admin_service.dart';
import '../mcp_catalog/mcp_catalog_screen.dart';
import '../notify/notify_settings_screen.dart';
import '../project_settings/project_settings_screen.dart';
import '../rules/rules_global_screen.dart';
import '../server/server_settings_screen.dart';
import '../system_prompt/system_prompt_screen.dart';

/// App version mirrored from pubspec.yaml `version: 1.0.0+1`. See the file
/// header for why this is hand-kept instead of read via package_info_plus.
const String _kAppVersionName = '1.0.0';
const String _kAppBuildNumber = '1';

/// Canonical OpenHands documentation site (All Hands AI).
const String _kOpenHandsDocsUrl = 'https://docs.all-hands.dev/';

/// Width (logical px) at/above which the hub switches to a two-column layout
/// (T-NV-H3). 768dp is the PRD's tablet breakpoint; 360dp/412dp phones stay
/// single-column. Read against the body's own constraints via [LayoutBuilder].
const double _kTwoColumnBreakpoint = 768;

/// The hub's grouped destinations, declared once so the single-column and
/// two-column layouts render identical content (T-NV-H3). Order matches PRD
/// §AC-7. The two-column layout balances these across columns by row count,
/// so each section stays self-contained (never split across a column break).
const List<_Section> _kSections = [
  // GOCODE_NOTIFY_ENHANCEMENT PRD §5.1 (T-A6) — Notify is a core brand feature
  // now, so its section is PROMOTED to the very top of the hub (above "Profile
  // & Account") and renamed "GoCode Notify".
  //
  // T15 consolidation: the section used to carry THREE rows — the Notify
  // settings surface plus a "Connect a device" CTA and a "Connected devices"
  // manager. Those last two are now redundant: NotifySettingsScreen already
  // hosts a "Connected machines" group (list + rename + revoke) and a "Connect
  // another machine" entry into the same pairing screen. So the hub collapses
  // to a SINGLE "GoCode Notify" entry whose one screen contains every former
  // sub-surface (what gets notified · quiet hours · auto-push · connected
  // devices · connect a new device). Fewer top-level rows, no lost capability.
  _Section(
    label: 'GoCode Notify',
    rows: [
      _SettingsRow(
        icon: Icons.notifications_active_outlined,
        title: 'GoCode Notify',
        subtitle:
            'Auto-push, quiet hours, what gets notified & connected devices',
        routeName: NotifySettingsScreen.routeName,
      ),
    ],
  ),
  _Section(
    label: 'Profile & Account',
    rows: [
      _SettingsRow(
        icon: Icons.link,
        title: 'Linked Providers',
        subtitle: 'GitHub + GitLab account linking',
        routeName: LinkedProvidersScreen.routeName,
      ),
      // Sign out of the active account. Revokes the session server-side
      // (best-effort) + clears local secure storage, then flips the
      // in-memory auth state to null so the GoRouter redirect bounces the
      // user back to /onboarding. Lets the user log out without
      // uninstalling. See [_LogoutRow].
      _LogoutRow(),
    ],
  ),
  _Section(
    label: 'AI & Agents',
    rows: [
      // Promoted to the top of the section (T-RC-6): "My MCP servers" is now
      // the primary MCP entry point — the user's own per-user, isolated MCP
      // list (renamed from "MCP — Global").
      _SettingsRow(
        icon: Icons.extension_outlined,
        title: 'My MCP servers',
        subtitle: 'Your private MCP servers — each in an isolated container',
        routeName: McpGlobalScreen.routeName,
      ),
      _SettingsRow(
        icon: Icons.tune,
        title: 'LLM Profiles',
        subtitle: 'Default model and per-conversation overrides',
        routeName: LlmProfilesScreen.routeName,
      ),
      // Offline-Ask PRD §5 T-L2 — in-app Model Manager. Download a small
      // local GGUF model to enable read-only, on-device Offline Ask.
      _SettingsRow(
        icon: Icons.download_for_offline_outlined,
        title: 'On-device models',
        subtitle: 'Download a local model for read-only Offline Ask',
        routeName: ModelManagerScreen.routeName,
      ),
      // GoCode Project Settings PRD §5.1 — the GLOBAL entry point. Opens the
      // same Project Settings surface with no repo scope → edits the global
      // defaults blob (default models, git-publish defaults, notify + phone
      // push). Per-repo overrides are reached from a project's home instead.
      _SettingsRow(
        icon: Icons.folder_special_outlined,
        title: 'Project defaults (global)',
        subtitle: 'Default models, git publishing & notifications',
        routeName: ProjectSettingsScreen.routeName,
      ),
      _SettingsRow(
        icon: Icons.description_outlined,
        title: 'System Prompt',
        subtitle: 'Global instructions sent to the agent',
        routeName: SystemPromptScreen.routeName,
      ),
      _SettingsRow(
        icon: Icons.rule_folder_outlined,
        title: 'Rules — Global',
        subtitle: 'Rules applied to every conversation',
        routeName: RulesGlobalScreen.routeName,
      ),
      // Repurposed as an admin-only operational view (T-RC-5): the row is
      // rendered only when the admin probe says so — see [_AdminCatalogRow].
      _AdminCatalogRow(),
      _SettingsRow(
        icon: Icons.folder_special_outlined,
        title: 'Project Configs',
        subtitle: "Each project's rules, skills & MCP — read from git",
        routeName: ProjectConfigsScreen.routeName,
      ),
    ],
  ),
  _Section(
    label: 'Knowledge',
    rows: [
      // T17 — the single Memory toggle (T-8 / Issue #9b) now lives INSIDE
      // Knowledge Store Health as its top control, since it's the one switch
      // that governs the two stores this screen reports on. The standalone
      // "Memory" hub entry was removed to avoid a duplicate control; the
      // /settings/memory route is kept for any existing deep links.
      _SettingsRow(
        icon: Icons.health_and_safety_outlined,
        title: 'Knowledge Store Health',
        subtitle: 'Memory toggle · Obsidian + MemPalace reachability',
        routeName: KnowledgeHealthScreen.routeName,
      ),
    ],
  ),
  _Section(
    label: 'Diagnostics',
    rows: [
      // Active Runs (QA W3): route `/active` was registered in app.dart but
      // had no in-app caller — wired here by T-NV-S3 so it is reachable.
      _SettingsRow(
        icon: Icons.play_circle_outline,
        title: 'Active Runs',
        subtitle: 'Conversations currently running',
        routeName: ActiveRunsScreen.routeName,
      ),
      _SettingsRow(
        icon: Icons.dns_outlined,
        title: 'Server & Appearance',
        subtitle: 'Base URL, theme, about',
        routeName: ServerSettingsScreen.routeName,
      ),
      // One-tap end-to-end push verification (Phase 8). POSTs to
      // `/api/v1/push/device-tokens/test`, which fans a "PocketHands test
      // push" out to every device token registered for this account, then
      // reports the outcome inline. See [_SendTestPushRow].
      _SendTestPushRow(),
    ],
  ),
  _Section(
    label: 'About',
    rows: [
      _AboutVersionRow(),
      _AboutDocsRow(),
      // Open-source attribution surface (commercialization requirement —
      // see docs/THIRD_PARTY_LICENSES.md). Tapping opens Flutter's built-in
      // LicensePage, which walks the LicenseRegistry; the OpenHands MIT
      // notice is registered at startup in `main()` so it appears alongside
      // every pubspec-discovered Dart package's license.
      _AboutLicensesRow(),
    ],
  ),
];

class SettingsHubScreen extends ConsumerWidget {
  const SettingsHubScreen({super.key, this.embeddedInShell = false});

  /// True when mounted as the Settings tab body inside [HomeShell] rather than
  /// a standalone pushed route. When embedded the AppBar drops its auto
  /// back-button (it's a root tab). The standalone route keeps `false`.
  final bool embeddedInShell;

  static const String routePath = '/settings';
  static const String routeName = 'settingsHub';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      appBar: AppBar(
        // No back arrow when this is the Settings tab root in HomeShell.
        automaticallyImplyLeading: !embeddedInShell,
        title: const Text('Settings'),
      ),
      // Responsive (T-NV-H3): one scrolling column on phones, two balanced
      // columns at tablet width (>= 768dp). LayoutBuilder reads the body's
      // own constraints so it reacts to the available width, not just the
      // physical device class. Golden coverage at 360/412/768 lands in
      // T-NV-H4.
      body: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >= _kTwoColumnBreakpoint) {
            return const _TwoColumnBody();
          }
          return const _SingleColumnBody();
        },
      ),
    );
  }
}

/// A single column of all sections — the phone layout (< 768dp). Scrolls as
/// one list; dividers separate consecutive sections.
class _SingleColumnBody extends StatelessWidget {
  const _SingleColumnBody();

  @override
  Widget build(BuildContext context) {
    return ListView(
      key: const Key('settingsHubSingleColumn'),
      padding: const EdgeInsets.only(bottom: 16),
      children: [
        for (var i = 0; i < _kSections.length; i++)
          _SectionBlock(section: _kSections[i], showTopDivider: i > 0),
      ],
    );
  }
}

/// Two side-by-side columns — the tablet layout (>= 768dp). Sections are
/// greedily balanced by row count so neither column is lopsided, then the
/// whole thing scrolls together inside one [SingleChildScrollView].
class _TwoColumnBody extends StatelessWidget {
  const _TwoColumnBody();

  @override
  Widget build(BuildContext context) {
    final left = <_Section>[];
    final right = <_Section>[];
    var leftRows = 0;
    var rightRows = 0;
    for (final section in _kSections) {
      if (leftRows <= rightRows) {
        left.add(section);
        leftRows += section.rows.length;
      } else {
        right.add(section);
        rightRows += section.rows.length;
      }
    }
    return SingleChildScrollView(
      key: const Key('settingsHubTwoColumn'),
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: _SectionColumn(sections: left)),
          Expanded(child: _SectionColumn(sections: right)),
        ],
      ),
    );
  }
}

/// Renders a vertical run of [_SectionBlock]s for one column of the
/// two-column layout. [MainAxisSize.min] keeps it bounded inside the
/// surrounding scroll view.
class _SectionColumn extends StatelessWidget {
  const _SectionColumn({required this.sections});

  final List<_Section> sections;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < sections.length; i++)
          _SectionBlock(section: sections[i], showTopDivider: i > 0),
      ],
    );
  }
}

/// One section: an optional leading [Divider] (between consecutive sections),
/// a [_SectionHeader], then the section's rows. Self-contained so it can be
/// placed in either layout without splitting.
class _SectionBlock extends StatelessWidget {
  const _SectionBlock({required this.section, this.showTopDivider = false});

  final _Section section;
  final bool showTopDivider;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showTopDivider) const Divider(),
        _SectionHeader(label: section.label),
        ...section.rows,
      ],
    );
  }
}

/// Immutable description of a hub section: its header label and the rows it
/// contains. Declared as compile-time constants in [_kSections].
class _Section {
  const _Section({required this.label, required this.rows});

  final String label;
  final List<Widget> rows;
}

/// Uppercase section label that opens each group in the hub. Uses the
/// theme's primary color so it adapts to light/dark without hard-coded hues.
class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Text(
        label.toUpperCase(),
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.primary,
          letterSpacing: 1.1,
        ),
      ),
    );
  }
}

/// Shared row widget for every settings destination (PRD §AC-7 /
/// T-NV-H1: "leading icon, title, optional subtitle, trailing chevron.
/// Tapping pushes the target route by name").
///
/// `context.pushNamed` (not `goNamed`) so the pushed screen lands on top of
/// the hub and gets a back arrow that returns here, not to Home (AC-8).
class _SettingsRow extends StatelessWidget {
  const _SettingsRow({
    required this.icon,
    required this.title,
    required this.routeName,
    this.subtitle,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final String routeName;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: subtitle == null ? null : Text(subtitle!),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => context.pushNamed(routeName),
    );
  }
}

/// The "Server resources (admin)" destination — the repurposed
/// [McpCatalogScreen] (PRD §AC-8 / T-RC-5). It surfaces live container
/// status and the reconciler, which is operational noise for ordinary
/// users, so the hub row is rendered ONLY for the server admin.
///
/// [isAdminProbeProvider] probes the admin gate (HTTP 200 → admin). While it
/// loads, or for a non-admin / signed-out caller, the row collapses to a
/// zero-size widget. The route itself stays registered in `app.dart`, so an
/// admin can still deep-link to the screen directly.
class _AdminCatalogRow extends ConsumerWidget {
  const _AdminCatalogRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ref.watch(isAdminProbeProvider).maybeWhen(
          data: (isAdmin) => isAdmin
              ? const _SettingsRow(
                  icon: Icons.dns_outlined,
                  title: 'Server resources (admin)',
                  subtitle: 'Operational view of MCPs on this server',
                  routeName: McpCatalogScreen.routeName,
                )
              : const SizedBox.shrink(),
          orElse: () => const SizedBox.shrink(),
        );
  }
}

/// "Log out" destination — signs the active account out so the user can
/// switch accounts or leave without uninstalling the app.
///
/// Tapping shows a confirmation dialog, then:
///   1. [LogoutService.logout] — best-effort `POST /api/v1/auth/logout`
///      (revokes server-side refresh tokens) followed by an unconditional
///      clear of the active account's secure-storage row.
///   2. [AuthController.markSignedOut] — flips the in-memory auth state to
///      `null`. The GoRouter `refreshListenable` in `app.dart` listens to
///      [authControllerProvider], so the redirect re-runs and bounces the
///      user to `/onboarding` automatically (no manual navigation here).
///
/// It is a [ConsumerWidget] (not a plain [_SettingsRow]) because it needs to
/// read providers and run an async action, mirroring [_AdminCatalogRow]'s
/// pattern of living inline in the `const` [_kSections] list.
class _LogoutRow extends ConsumerWidget {
  const _LogoutRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return ListTile(
      leading: Icon(Icons.logout, color: theme.colorScheme.error),
      title: Text(
        'Log out',
        style: TextStyle(color: theme.colorScheme.error),
      ),
      subtitle: const Text('Sign out of this account on this device'),
      onTap: () => _confirmAndLogout(context, ref),
    );
  }

  Future<void> _confirmAndLogout(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Log out?'),
        content: const Text(
          'You will be signed out on this device and returned to the '
          'sign-in screen. Your account and data on the server are not '
          'deleted — you can sign back in any time.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Log out'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;
    if (!context.mounted) return;

    // Capture the messenger before the await — the widget tree is torn down
    // by the post-logout redirect, so reading ScaffoldMessenger.of(context)
    // afterwards would throw.
    final messenger = ScaffoldMessenger.of(context);

    try {
      await ref.read(logoutServiceProvider).logout();
      // Flip in-memory state → null → _AuthRouterListenable fires →
      // GoRouter redirect sends the user to /onboarding. No explicit
      // navigation needed here.
      ref.read(authControllerProvider.notifier).markSignedOut();
    } catch (e) {
      // logout() already clears local storage even if the server call fails,
      // so a thrown error here is unusual (e.g. secure-storage failure). Tell
      // the user and leave them signed in rather than half-logged-out.
      messenger.showSnackBar(
        SnackBar(content: Text('Log out failed: $e')),
      );
    }
  }
}

/// Diagnostics → "Send test notification". A one-tap end-to-end check of
/// the push pipeline (Phase 8 tracker line): it asks the server to fire a
/// "PocketHands test push" to every device token registered for this
/// account via `POST /api/v1/push/device-tokens/test`, then surfaces the
/// outcome in a SnackBar so the user can confirm FCM is wired without
/// kicking off a real agent run.
///
/// A [ConsumerStatefulWidget] (not a plain [_SettingsRow]) because it runs
/// an async action, shows an in-row progress spinner while in flight, and
/// reads three providers (the push service, the server base URL, the
/// active JWT). It mirrors [_LogoutRow]'s pattern of living inline in the
/// `const` [_kSections] list.
class _SendTestPushRow extends ConsumerStatefulWidget {
  const _SendTestPushRow();

  @override
  ConsumerState<_SendTestPushRow> createState() => _SendTestPushRowState();
}

class _SendTestPushRowState extends ConsumerState<_SendTestPushRow> {
  bool _sending = false;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: const ValueKey('settings-send-test-push'),
      leading: const Icon(Icons.notifications_active_outlined),
      title: const Text('Send test notification'),
      subtitle: const Text('Fire a test push to this account’s devices'),
      trailing: _sending
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.send_outlined),
      // Disabled while a send is in flight so a double-tap can't fire two
      // requests.
      onTap: _sending ? null : () => _sendTestPush(context),
    );
  }

  Future<void> _sendTestPush(BuildContext context) async {
    // Capture the messenger before the await so we never touch a stale
    // BuildContext across the async gap (avoids use_build_context_sync).
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _sending = true);
    try {
      final service = ref.read(pushNotificationServiceProvider);
      // Build a fresh Dio pointed at the configured server base URL —
      // same pattern as `fcmLifecycleCoordinatorProvider`'s dioBuilder so
      // a server-address change is always picked up — and read the live
      // active-account JWT.
      final baseUrl = ref.read(serverConfigProvider).baseUrl;
      final dio = Dio(
        BaseOptions(baseUrl: ApiClient.normalizeBaseUrl(baseUrl) ?? baseUrl),
      );
      final jwt = ref.read(authControllerProvider).value?.jwt;
      final result = await service.sendTestNotification(dio: dio, jwt: jwt);
      messenger.showSnackBar(SnackBar(content: Text(_describe(result))));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /// Map a [PushTestResult] to a concise human message for the SnackBar.
  static String _describe(PushTestResult result) {
    if (!result.ok) {
      return result.message ?? 'Test push failed.';
    }
    if (!result.fcmEnabled) {
      return 'Push is not configured on the server yet.';
    }
    if (result.sent == 0) {
      return 'No devices registered for this account yet.';
    }
    final plural = result.sent == 1 ? 'device' : 'devices';
    return 'Test push sent to ${result.sent} $plural.';
  }
}

/// About → build version. Non-interactive informational row. The string is
/// mirrored from pubspec.yaml (see [_kAppVersionName] / [_kAppBuildNumber]).
class _AboutVersionRow extends StatelessWidget {
  const _AboutVersionRow();

  @override
  Widget build(BuildContext context) {
    return const ListTile(
      leading: Icon(Icons.info_outline),
      title: Text('Version'),
      subtitle: Text('$_kAppVersionName (build $_kAppBuildNumber)'),
    );
  }
}

/// About → OpenHands docs. Tapping copies the docs URL to the clipboard and
/// confirms with a SnackBar (no url_launcher available — see file header).
/// The URL is shown as the subtitle so it stays useful even offline.
class _AboutDocsRow extends StatelessWidget {
  const _AboutDocsRow();

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.menu_book_outlined),
      title: const Text('GoCode Docs'),
      subtitle: const Text(_kOpenHandsDocsUrl),
      trailing: const Icon(Icons.open_in_new),
      onTap: () async {
        // Capture the messenger before the await so we never touch a stale
        // BuildContext after the async gap (avoids use_build_context_sync).
        final messenger = ScaffoldMessenger.of(context);
        await Clipboard.setData(
          const ClipboardData(text: _kOpenHandsDocsUrl),
        );
        messenger.showSnackBar(
          const SnackBar(content: Text('Docs link copied to clipboard')),
        );
      },
    );
  }
}

/// About → Open-source Licenses. Opens Flutter's built-in [LicensePage],
/// which walks the [LicenseRegistry] and renders one section per
/// registered package. Flutter auto-discovers every Dart package in
/// `pubspec.lock`; GoCode additionally registers the OpenHands MIT
/// notice at startup in `main()` (server-side code shipped under
/// `.pockethands-patches/v0/` is not a pubspec dependency, so it would
/// otherwise be missing).
///
/// The full master attribution document lives in
/// `docs/THIRD_PARTY_LICENSES.md` and the in-app surface here is the
/// user-facing mirror of it.
class _AboutLicensesRow extends StatelessWidget {
  const _AboutLicensesRow();

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: const Icon(Icons.gavel_outlined),
      title: const Text('Open-source Licenses'),
      subtitle: const Text(
        'Attribution for OpenHands and bundled Dart packages',
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () {
        showLicensePage(
          context: context,
          applicationName: 'GoCode',
          applicationVersion: '$_kAppVersionName (build $_kAppBuildNumber)',
          applicationLegalese:
              '© ${DateTime.now().year} JelTech Solutions. '
              'GoCode is built on top of OpenHands (MIT). '
              'See "OpenHands (server runtime, MIT)" below for the '
              'attribution notice and license text.',
        );
      },
    );
  }
}
