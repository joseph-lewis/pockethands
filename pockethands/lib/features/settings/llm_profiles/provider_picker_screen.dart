// Provider-picker screen for the "Add LLM provider" flow (PRD POCKETHANDS
// LLM Profiles overhaul, T-LP-5 / AC-1).
//
// This is the new create-flow entry point that replaces the old
// "tap FAB → editor dialog" path. The user lands here, picks a provider,
// and is taken to the BYOK credentials form (T-LP-7). The FAB rewiring +
// route registration land in T-LP-6; the credentials screen itself lands
// in T-LP-7 and registers a GoRoute named [credentialsRouteName].

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'llm_provider.dart';

/// Lists the five built-in providers (`kBuiltInProviders`) as tappable
/// tiles. Tapping a tile dispatches the chosen [LlmProviderTemplate] to
/// the credentials form, passing the provider as a typed argument.
class ProviderPickerScreen extends StatelessWidget {
  const ProviderPickerScreen({
    super.key,
    this.onProviderSelected,
    this.restrictToGroup,
  });

  /// Route path — registered in `app.dart` by T-LP-6.
  static const String routePath = '/settings/profiles/new';
  static const String routeName = 'add-llm-provider';

  /// Query-parameter name the onboarding "Quick free setup" choice (T-F4)
  /// uses to deep-link into the picker scoped to a single
  /// [LlmProviderGroup]. The `app.dart` route builder reads
  /// `?group=<LlmProviderGroup.name>` and forwards it as [restrictToGroup].
  static const String groupQueryParam = 'group';

  /// When non-null, the picker renders ONLY this group's tiles (and titles
  /// the AppBar for the free path). Used by the onboarding T-F4 "Quick free
  /// setup" choice to drop the user straight onto the free BYO-key options.
  /// Null (the default, e.g. the LLM Profiles "add" entry point and the
  /// "Use your own key" onboarding choice) shows all three groups.
  final LlmProviderGroup? restrictToGroup;

  /// Name of the credentials-form route a tile tap pushes. T-LP-7 must
  /// register a GoRoute (`/settings/profiles/new/byok/:providerId`) under
  /// this exact name so the default dispatch below resolves. Kept here as
  /// the single source of truth shared with that screen.
  static const String credentialsRouteName = 'add-llm-provider-credentials';

  /// Tap handler override. When null (production default) a tile tap pushes
  /// the credentials route by name with the provider's [LlmProvider.routeId]
  /// as the `providerId` path parameter. Injected in widget tests to assert
  /// tap dispatch without registering the (not-yet-built) credentials route.
  final void Function(LlmProviderTemplate template)? onProviderSelected;

  void _handleTap(BuildContext context, LlmProviderTemplate template) {
    final override = onProviderSelected;
    if (override != null) {
      override(template);
      return;
    }
    context.pushNamed(
      credentialsRouteName,
      pathParameters: {'providerId': template.provider.routeId},
    );
  }

  @override
  Widget build(BuildContext context) {
    // Show the "Done" affordance only when there's something above us in
    // the navigation stack to pop to (the onboarding wizard's step 4, or
    // the LLM Profiles tab). Without this guard a deep-link directly into
    // the picker would render a tappable "Done" that pops nothing — which
    // GoRouter handles by no-op'ing but still feels broken.
    final canPop = Navigator.of(context).canPop();
    final title = restrictToGroup == LlmProviderGroup.byoKeyFree
        ? 'Get a free model'
        : 'Add LLM provider';
    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        actions: [
          if (canPop)
            // Lets the user finish the "add provider" flow without having
            // to use the back button. Especially important after the
            // credentials/select-models screens auto-pop back to here on
            // a successful create — the user has done what they came to
            // do and needs a forward affordance to exit. See PRD
            // POCKETHANDS LLM Profiles overhaul §4.1 (Phase A flow polish).
            TextButton(
              key: const ValueKey('provider-picker-done'),
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Done'),
            ),
        ],
      ),
      body: Column(
        children: [
          // Short banner so the user understands they can add more than
          // one provider before tapping Done. Without this the picker
          // looks like a "pick exactly one" list.
          if (canPop)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Text(
                'Add as many providers as you like, then tap Done.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
              ),
            ),
          Expanded(
            child: ListView(
              children: _buildSections(context),
            ),
          ),
        ],
      ),
    );
  }

  /// Builds the three labelled provider sections (PRD §4 / T-F2): the free
  /// BYO-key group first, then premium frontier, then the catch-all. Walks
  /// [LlmProviderGroup.values] in declaration order and, within each group,
  /// the providers in [kProviderPickerOrder].
  List<Widget> _buildSections(BuildContext context) {
    final children = <Widget>[];
    for (final group in LlmProviderGroup.values) {
      if (restrictToGroup != null && group != restrictToGroup) continue;
      final templates = [
        for (final provider in kProviderPickerOrder)
          if (provider.group == group) templateFor(provider),
      ];
      if (templates.isEmpty) continue;
      children.add(_SectionHeader(group: group));
      for (final template in templates) {
        children.add(_ProviderTile(
          template: template,
          onTap: () => _handleTap(context, template),
        ));
      }
    }
    return children;
  }
}

/// A labelled section divider above a group of provider tiles.
class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.group});

  final LlmProviderGroup group;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      key: ValueKey('provider-section-${group.name}'),
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
      child: Text(
        group.title,
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// One provider row. Free-tier providers carry a "Free" badge and their
/// honest caveat one-liner (PRD §4 / G6) below the description.
class _ProviderTile extends StatelessWidget {
  const _ProviderTile({required this.template, required this.onTap});

  final LlmProviderTemplate template;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      key: ValueKey('provider-tile-${template.provider.routeId}'),
      leading: Icon(template.icon),
      isThreeLine: template.freeTier && template.caveat.isNotEmpty,
      title: Row(
        children: [
          Flexible(child: Text(template.displayName)),
          if (template.freeTier) ...[
            const SizedBox(width: 8),
            _FreeBadge(provider: template.provider),
          ],
        ],
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(template.description),
          if (template.freeTier && template.caveat.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                template.caveat,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ),
        ],
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: onTap,
    );
  }
}

/// Small "Free" pill rendered on free-tier provider tiles.
class _FreeBadge extends StatelessWidget {
  const _FreeBadge({required this.provider});

  final LlmProvider provider;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      key: ValueKey('provider-free-badge-${provider.routeId}'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        'Free',
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onPrimaryContainer,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
