// Settings hub — the grouped destination index for PocketHands settings.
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
//   • Diagnostics       — Server & Appearance.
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
// Deliberately deferred to keep this task narrowly scoped:
//   • The orphaned **Diagnostics** routes (notification history, OAuth logs,
//     secret metadata — QA W3/W4/W6) are probed and wired in T-NV-S3; they
//     have no registered route yet, so pushing them by name would throw.
//   • **Rules — Project** is intentionally omitted: its route
//     (`/conversations/:id/rules`) requires a conversation id, so it is
//     conversation-scoped and reached from the chat overflow menu, not a
//     global settings destination.
//
// IMPORTANT: keep the class name + route constants stable so callers
// (Home gear icon, app.dart route) don't need to change.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../agent_config_sync/agent_config_sync_screen.dart';
import '../knowledge_health/knowledge_health_screen.dart';
import '../linked_providers/linked_providers_screen.dart';
import '../llm_profiles/llm_profiles_screen.dart';
import '../mcp/mcp_global_screen.dart';
import '../mcp_catalog/mcp_catalog_screen.dart';
import '../rules/rules_global_screen.dart';
import '../server/server_settings_screen.dart';
import '../system_prompt/system_prompt_screen.dart';

/// App version mirrored from pubspec.yaml `version: 1.0.0+1`. See the file
/// header for why this is hand-kept instead of read via package_info_plus.
const String _kAppVersionName = '1.0.0';
const String _kAppBuildNumber = '1';

/// Canonical OpenHands documentation site (All Hands AI).
const String _kOpenHandsDocsUrl = 'https://docs.all-hands.dev/';

class SettingsHubScreen extends ConsumerWidget {
  const SettingsHubScreen({super.key});

  static const String routePath = '/settings';
  static const String routeName = 'settingsHub';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 16),
        children: const [
          _SectionHeader(label: 'Profile & Account'),
          _SettingsRow(
            icon: Icons.link,
            title: 'Linked Providers',
            subtitle: 'GitHub + GitLab account linking',
            routeName: LinkedProvidersScreen.routeName,
          ),
          Divider(),
          _SectionHeader(label: 'AI & Agents'),
          _SettingsRow(
            icon: Icons.tune,
            title: 'LLM Profiles',
            subtitle: 'Default model and per-conversation overrides',
            routeName: LlmProfilesScreen.routeName,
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
          _SettingsRow(
            icon: Icons.extension_outlined,
            title: 'MCP — Global',
            subtitle: 'MCP servers available across every project',
            routeName: McpGlobalScreen.routeName,
          ),
          _SettingsRow(
            icon: Icons.inventory_2_outlined,
            title: 'MCP Catalog',
            subtitle: 'Server-managed MCP fleet + community catalog',
            routeName: McpCatalogScreen.routeName,
          ),
          _SettingsRow(
            icon: Icons.sync,
            title: 'Agent Config Sync',
            subtitle: 'Import .cursor / .claude / microagents config',
            routeName: AgentConfigSyncScreen.routeName,
          ),
          Divider(),
          _SectionHeader(label: 'Knowledge'),
          _SettingsRow(
            icon: Icons.health_and_safety_outlined,
            title: 'Knowledge Store Health',
            subtitle: 'Obsidian + MemPalace reachability & freshness',
            routeName: KnowledgeHealthScreen.routeName,
          ),
          Divider(),
          _SectionHeader(label: 'Diagnostics'),
          _SettingsRow(
            icon: Icons.dns_outlined,
            title: 'Server & Appearance',
            subtitle: 'Base URL, theme, about',
            routeName: ServerSettingsScreen.routeName,
          ),
          Divider(),
          _SectionHeader(label: 'About'),
          _AboutVersionRow(),
          _AboutDocsRow(),
        ],
      ),
    );
  }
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
      title: const Text('OpenHands Docs'),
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
