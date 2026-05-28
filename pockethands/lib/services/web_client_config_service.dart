// Reads the unauthenticated `/api/v1/web-client/config` capability
// document to discover which OAuth providers the server has configured.
//
// PRD "Login With Either" §1.3 + §5.4: the onboarding sign-in step renders
// one "Sign in with <provider>" button per entry in `available_providers`.
// When the server has the GitLab OAuth env vars unset it omits "gitlab"
// from the list and the app hides that button (symmetric for GitHub when
// its env vars are unset — §1.3).
//
// The fetch is best-effort: on ANY failure (offline, non-2xx, malformed
// body, or an older server that doesn't emit the field) it degrades to
// GitHub-only — the provider that has always been the baseline — so
// existing onboarding keeps working unchanged.

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api/api_client.dart' show ApiClient;
import '../core/server/server_config.dart' show kDefaultServerBaseUrl;

/// Typed view over the slice of `/api/v1/web-client/config` this feature
/// cares about: which sign-in providers the server has configured.
class WebClientConfig {
  const WebClientConfig({required this.availableProviders});

  /// Lower-cased provider keys the server advertises, e.g.
  /// `['github', 'gitlab']`.
  final List<String> availableProviders;

  bool get hasGitHub => availableProviders.contains('github');
  bool get hasGitLab => availableProviders.contains('gitlab');

  /// Safe default when the server can't be reached or doesn't advertise the
  /// field: GitHub has always been the baseline provider, so we never leave
  /// the sign-in screen with zero buttons on a transient failure.
  static const WebClientConfig githubOnly =
      WebClientConfig(availableProviders: ['github']);

  /// Parses the `available_providers` array out of a decoded config body.
  /// Unknown / missing / empty shapes degrade to [githubOnly].
  factory WebClientConfig.fromJson(Object? body) {
    if (body is Map) {
      final raw = body['available_providers'];
      if (raw is List) {
        final providers = <String>[
          for (final p in raw)
            if (p is String && p.trim().isNotEmpty) p.trim().toLowerCase(),
        ];
        if (providers.isNotEmpty) {
          return WebClientConfig(availableProviders: providers);
        }
      }
    }
    return githubOnly;
  }
}

/// Fetches [WebClientConfig] from a server's `/api/v1/web-client/config`.
class WebClientConfigService {
  WebClientConfigService({Dio? dio}) : _dio = dio ?? Dio();

  final Dio _dio;

  static const String configPath = '/api/v1/web-client/config';

  /// Best-effort fetch. NEVER throws — every failure path degrades to
  /// [WebClientConfig.githubOnly] so the sign-in screen always renders at
  /// least the GitHub button.
  Future<WebClientConfig> fetch(String baseUrl) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) return WebClientConfig.githubOnly;
    try {
      final response = await _dio.get<dynamic>(
        '$normalized$configPath',
        options: Options(
          // Inspect the status ourselves; non-2xx shouldn't throw.
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 5),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code >= 200 && code < 300) {
        return WebClientConfig.fromJson(response.data);
      }
      return WebClientConfig.githubOnly;
    } catch (_) {
      return WebClientConfig.githubOnly;
    }
  }
}

/// Injectable service (override in tests).
final webClientConfigServiceProvider = Provider<WebClientConfigService>(
  (ref) => WebClientConfigService(),
);

/// Resolves the active server's available sign-in providers. Auto-disposed
/// so the onboarding wizard doesn't pin a stale config after it closes.
///
/// Probes [kDefaultServerBaseUrl] — the single-tenant hosted deployment the
/// onboarding flow always targets (see `onboarding_controller.dart`). Widget
/// tests that need a specific provider set override
/// [webClientConfigServiceProvider] (or this provider directly).
final webClientConfigProvider = FutureProvider.autoDispose<WebClientConfig>(
  (ref) async {
    final service = ref.watch(webClientConfigServiceProvider);
    return service.fetch(kDefaultServerBaseUrl);
  },
);
