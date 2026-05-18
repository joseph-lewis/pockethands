// Root app widget — sets up theming and routing.
//
// For M2 the app boots straight into the onboarding wizard (steps 1–3 per
// PRD §7.8). Account-aware routing — i.e. skipping onboarding once a signed-in
// account exists — is the responsibility of a later tracker task ("Multi-account
// storage in `flutter_secure_storage` keyed by `account.<github_user_id>`"),
// so this iteration keeps the root simple.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'features/onboarding/onboarding_screen.dart';

/// Top-level go_router instance. Provider-scoped so future iterations can
/// override it in tests or swap initial routes based on auth state.
final goRouterProvider = Provider<GoRouter>((ref) {
  return GoRouter(
    initialLocation: '/onboarding',
    routes: <RouteBase>[
      GoRoute(
        path: '/onboarding',
        name: 'onboarding',
        builder: (context, state) => const OnboardingScreen(),
      ),
    ],
  );
});

class PocketHandsApp extends ConsumerWidget {
  const PocketHandsApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(goRouterProvider);
    return MaterialApp.router(
      title: 'PocketHands',
      // Dark by default — this is a developer tool, not a wellness app
      // (PRD §6.1). The light/system toggle is a later (M8) task.
      themeMode: ThemeMode.dark,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.deepPurple,
          brightness: Brightness.dark,
        ),
      ),
      routerConfig: router,
    );
  }
}
