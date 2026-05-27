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
    return Scaffold(
      appBar: AppBar(
        title: const Text('Add LLM provider'),
      ),
      body: ListView.builder(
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
    );
  }
}
