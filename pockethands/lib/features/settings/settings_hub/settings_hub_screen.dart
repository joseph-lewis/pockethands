// Settings hub — temporary placeholder (Phase 0 of POCKETHANDS_NAV_OVERHAUL.md).
//
// This screen exists ONLY to give the Home AppBar's gear icon a target so
// the existing settings-style screens (LLM Profiles, Agent Config Sync,
// Knowledge Store Health, MCP Catalog) can be removed from the cluttered
// Home AppBar without losing reachability.
//
// The proper Settings hub (with grouped sections per
// POCKETHANDS_NAV_OVERHAUL.md §AC-7) is built by Ralph in this PRD's Phase
// 1–3. This placeholder is intentionally minimal: a flat ListView of every
// settings destination the Home AppBar previously surfaced, with `pushNamed`
// semantics so the back button works.
//
// IMPORTANT: when Ralph builds the real hub, REPLACE this file's body —
// keep the class name + route constants so callers don't need to change.

import 'package:flutter/material.dart';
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

class SettingsHubScreen extends ConsumerWidget {
  const SettingsHubScreen({super.key});

  static const String routePath = '/settings';
  static const String routeName = 'settingsHub';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
      ),
      body: ListView(
        children: [
          _SectionHeader(
            label: 'Temporary placeholder',
            // intentionally surfaced — Ralph: this banner goes away when
            // you build the real hub in Phase 1–3.
            subtle: theme.colorScheme.onSurfaceVariant,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Text(
              'Settings hub coming soon. Until then these settings screens '
              'are reachable here so the Home AppBar can stay uncluttered.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          _SectionHeader(label: 'AI & Agents'),
          _SettingsTile(
            icon: Icons.tune,
            title: 'LLM Profiles',
            subtitle: 'Default model and per-conversation overrides',
            routeName: LlmProfilesScreen.routeName,
          ),
          _SettingsTile(
            icon: Icons.description_outlined,
            title: 'System Prompt',
            subtitle: 'Global instructions sent to the agent',
            routeName: SystemPromptScreen.routeName,
          ),
          _SettingsTile(
            icon: Icons.rule_folder_outlined,
            title: 'Rules — Global',
            subtitle: 'Rules applied to every conversation',
            routeName: RulesGlobalScreen.routeName,
          ),
          _SettingsTile(
            icon: Icons.extension_outlined,
            title: 'MCP — Global',
            subtitle: 'MCP servers available across every project',
            routeName: McpGlobalScreen.routeName,
          ),
          _SettingsTile(
            icon: Icons.inventory_2_outlined,
            title: 'MCP Catalog',
            subtitle: 'Server-managed MCP fleet + community catalog',
            routeName: McpCatalogScreen.routeName,
          ),
          _SettingsTile(
            icon: Icons.sync,
            title: 'Agent Config Sync',
            subtitle: 'Import .cursor / .claude / microagents config',
            routeName: AgentConfigSyncScreen.routeName,
          ),
          const Divider(),
          _SectionHeader(label: 'Knowledge'),
          _SettingsTile(
            icon: Icons.health_and_safety_outlined,
            title: 'Knowledge Store Health',
            subtitle: 'Obsidian + MemPalace reachability & freshness',
            routeName: KnowledgeHealthScreen.routeName,
          ),
          const Divider(),
          _SectionHeader(label: 'Profile & Account'),
          _SettingsTile(
            icon: Icons.link,
            title: 'Linked Providers',
            subtitle: 'GitHub + GitLab account linking',
            routeName: LinkedProvidersScreen.routeName,
          ),
          _SettingsTile(
            icon: Icons.dns_outlined,
            title: 'Server & Appearance',
            subtitle: 'Base URL, theme, about',
            routeName: ServerSettingsScreen.routeName,
          ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.label, this.subtle});

  final String label;
  final Color? subtle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Text(
        label.toUpperCase(),
        style: theme.textTheme.labelSmall?.copyWith(
          color: subtle ?? theme.colorScheme.primary,
          letterSpacing: 1.1,
        ),
      ),
    );
  }
}

class _SettingsTile extends StatelessWidget {
  const _SettingsTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.routeName,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String routeName;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => context.pushNamed(routeName),
    );
  }
}
