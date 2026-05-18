// In-memory holder for the OpenHands server's base URL.
//
// Why this exists now (PRD §7.1, §7.7-Server tab, §10):
//   The HomeScreen app bar shows a server status pill that periodically
//   pings the configured server. Until the full Settings → Server screen
//   lands (a later tracker task), we still need *somewhere* to keep the
//   active server URL so the pill — and any future authenticated client —
//   can read it.
//
// Design notes:
//   - Default is `kDefaultServerBaseUrl` (the PRD's reference deployment).
//   - The onboarding wizard updates this provider on a successful sign-in
//     so the pill reflects the URL the user just probed.
//   - Persistence (e.g. via `shared_preferences`) is deliberately NOT
//     implemented here — the wizard re-runs on cold start until M8's
//     full onboarding rewrite, and the default URL is correct for our
//     reference deployment. Promoting this to disk lives with the
//     Settings → Server screen task.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_client.dart';

/// Default base URL pre-filled across the app. Points at our reference
/// deployment (PRD §3.4, §10). Mirrored in
/// `features/onboarding/onboarding_controller.dart` so the wizard's
/// initial state agrees with the post-onboarding home pill.
const String kDefaultServerBaseUrl = 'https://oh.jeltechsolutions.com';

@immutable
class ServerConfig {
  const ServerConfig({required this.baseUrl});

  /// Trimmed, scheme-validated base URL (no trailing slash). Always
  /// safe to concatenate `'/api/v1/...'` onto.
  final String baseUrl;

  @override
  bool operator ==(Object other) =>
      other is ServerConfig && other.baseUrl == baseUrl;

  @override
  int get hashCode => baseUrl.hashCode;
}

class ServerConfigController extends Notifier<ServerConfig> {
  @override
  ServerConfig build() => const ServerConfig(baseUrl: kDefaultServerBaseUrl);

  /// Called from the onboarding wizard once the user has confirmed a
  /// URL is reachable. Falls back to the previous value if the input
  /// is not a valid http(s) URL (callers should not be sending invalid
  /// input — `normalizeBaseUrl` is also what the wizard's "Test
  /// connection" button uses).
  void setBaseUrl(String value) {
    final normalized = ApiClient.normalizeBaseUrl(value);
    if (normalized == null) return;
    if (normalized == state.baseUrl) return;
    state = ServerConfig(baseUrl: normalized);
  }
}

final serverConfigProvider =
    NotifierProvider<ServerConfigController, ServerConfig>(
  ServerConfigController.new,
);
