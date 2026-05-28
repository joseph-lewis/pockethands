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
  const ProviderPickerScreen({super.key, this.onProviderSelected});

  /// Route path — registered in `app.dart` by T-LP-6.
  static const String routePath = '/settings/profiles/new';
  static const String routeName = 'add-llm-provider';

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
    return Scaffold(
      appBar: AppBar(
        title: const Text('Add LLM provider'),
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
            child: ListView.builder(
              itemCount: kBuiltInProviders.length,
              itemBuilder: (context, index) {
                final template = kBuiltInProviders[index];
                return ListTile(
                  key: ValueKey('provider-tile-${template.provider.routeId}'),
                  leading: Icon(template.icon),
                  title: Text(template.displayName),
                  subtitle: Text(template.description),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _handleTap(context, template),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
