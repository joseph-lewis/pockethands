// Root app widget — sets up theming and routing.
//
// Routing rules (PRD §7.8 + §9 "JWT expires after 30 days"):
//   - When no active account is present, every route except
//     `/onboarding` redirects to `/onboarding` so the user lands in the
//     wizard's "Sign in with GitHub" step.
//   - The AuthInterceptor (see `core/api/auth_interceptor.dart`) flips
//     the active-account pointer to "signed out" on any 401, then the
//     `authControllerProvider` change triggers a re-evaluation of this
//     redirect and the user is sent back to sign-in automatically —
//     no widget needs to know about it.
//
// The post-sign-in landing screen (`HomeScreen` with the server pill
// and avatar) is a later tracker task. For now we keep the user on
// `/onboarding` even after a successful sign-in; the wizard's final
// step shows a "signed in as <handle>" confirmation.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/auth/auth_controller.dart';
import 'features/onboarding/onboarding_screen.dart';

/// Path the auth redirect sends signed-out users to.
const String kSignInRoute = '/onboarding';

/// Top-level go_router instance. Provider-scoped so future iterations
/// can override it in tests or swap initial routes based on auth state.
final goRouterProvider = Provider<GoRouter>((ref) {
  // `refreshListenable` wakes the router up when `authControllerProvider`
  // emits a new value (sign-in succeeded, or 401 cleared the active
  // pointer). Without it `redirect` would only fire on route changes,
  // and a background 401 would leave the user stranded on the home
  // screen with an empty header. See go_router's `refreshListenable` doc.
  final notifier = _AuthRouterListenable(ref);
  ref.onDispose(notifier.dispose);

  return GoRouter(
    initialLocation: kSignInRoute,
    refreshListenable: notifier,
    redirect: (context, state) {
      final auth = ref.read(authControllerProvider);
      // While we're loading from secure storage at startup, stay put —
      // we'll re-evaluate the redirect on the next tick.
      if (auth.isLoading) return null;
      final account = auth.valueOrNull;
      final goingToSignIn = state.matchedLocation == kSignInRoute;
      if (account == null && !goingToSignIn) {
        return kSignInRoute;
      }
      return null;
    },
    routes: <RouteBase>[
      GoRoute(
        path: kSignInRoute,
        name: 'onboarding',
        builder: (context, state) => const OnboardingScreen(),
      ),
    ],
  );
});

/// `ChangeNotifier` adapter so go_router can re-run `redirect` whenever
/// the auth state changes. Keeps a `ProviderSubscription` alive for the
/// lifetime of the router and `notifyListeners()` on every emission.
class _AuthRouterListenable extends ChangeNotifier {
  _AuthRouterListenable(Ref ref) {
    _sub = ref.listen<AsyncValue<dynamic>>(
      authControllerProvider,
      (_, _) => notifyListeners(),
    );
  }

  late final ProviderSubscription<AsyncValue<dynamic>> _sub;

  @override
  void dispose() {
    _sub.close();
    super.dispose();
  }
}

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
