// Riverpod provider for [HomeSearchService] (GOCODE_HOME_UX §5).
//
// Pulled into its own file (per the PRD §5 file plan) so the pure local
// fuzzy layer in `lib/services/home_search_service.dart` stays
// dependency-free and trivially unit-testable, while the AI-fallback
// client gets the authenticated Dio (JWT auto-attached, 401 → sign-out)
// the same way every other feature service does.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../services/home_search_service.dart';

/// Injectable [HomeSearchService] built on the shared authenticated Dio so
/// the AI-search requests carry the active account's JWT (the endpoints are
/// user-scoped server-side — §3.3, §4.1). Tests override this to assert the
/// debounced AI fallback fires without touching the network.
final homeSearchServiceProvider = Provider<HomeSearchService>((ref) {
  return HomeSearchService(dio: ref.watch(authenticatedDioProvider));
});
