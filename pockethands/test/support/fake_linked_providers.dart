// Test-only helper for stubbing the linked-providers controller.
//
// HomeBody's projects section gates its repo fan-out on
// `linkedProvidersControllerProvider` having resolved (T14a — so GitLab
// eager-loads instead of "sometimes" not showing until a manual
// Projects→GitLab visit). Widget tests that pump HomeBody must therefore
// resolve that controller, otherwise the projects section sits in its
// loading state forever and `pumpAndSettle` never settles. This helper
// provides a controller whose `build()` returns a fixed list immediately —
// no real `GET /auth/linked-providers` round-trip needed.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:pockethands/features/settings/linked_providers/linked_provider.dart';
import 'package:pockethands/features/settings/linked_providers/linked_providers_controller.dart';

/// [LinkedProvidersController] whose `build()` resolves to a fixed list
/// immediately. Default: no providers linked (HomeBody then falls back to
/// the GitHub-only provider kind).
class FakeLinkedProvidersController extends LinkedProvidersController {
  FakeLinkedProvidersController([this.providers = const <LinkedProvider>[]]);
  final List<LinkedProvider> providers;

  @override
  Future<List<LinkedProvider>> build() async => providers;
}

/// Riverpod [Override] that resolves `linkedProvidersControllerProvider` to
/// [providers] (default: none linked). Drop this into a test's
/// `ProviderScope(overrides: [...])` so any widget that gates on the linked
/// list settles without hitting the network.
Override fakeLinkedProvidersOverride([
  List<LinkedProvider> providers = const <LinkedProvider>[],
]) =>
    linkedProvidersControllerProvider
        .overrideWith(() => FakeLinkedProvidersController(providers));
