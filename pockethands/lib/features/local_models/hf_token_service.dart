// T1.3 — Optional HuggingFace access-token support for gated model downloads.
//
// Stores the token in `flutter_secure_storage` under the key
// `hf_token` (global, not per-account — the HF token is independent of the
// GitHub OAuth login). The happy path (ungated models) requires NO token; this
// is only consulted when the catalog entry would be gated or when the user
// explicitly sets a token.
//
// The token is NEVER committed to git, logged, or surfaced in error messages.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

const _kHfTokenKey = 'hf_token';

/// Read/write interface for the optional HuggingFace access token.
class HfTokenService {
  HfTokenService(this._storage);

  final FlutterSecureStorage _storage;

  /// Returns the stored token, or `null` if none is set.
  Future<String?> read() => _storage.read(key: _kHfTokenKey);

  /// Stores [token] securely. Pass an empty string to clear.
  Future<void> write(String token) async {
    if (token.isEmpty) {
      await _storage.delete(key: _kHfTokenKey);
    } else {
      await _storage.write(key: _kHfTokenKey, value: token);
    }
  }

  /// Removes the token from secure storage.
  Future<void> clear() => _storage.delete(key: _kHfTokenKey);
}

/// Process-wide [HfTokenService] provider.
final hfTokenServiceProvider = Provider<HfTokenService>((ref) {
  return HfTokenService(const FlutterSecureStorage());
});

/// Async provider: the current HF token (nullable string). Refreshed on write.
///
/// Consumers that need to react to token changes should
/// `ref.invalidate(hfTokenProvider)` after a write.
final hfTokenProvider = FutureProvider<String?>((ref) async {
  final svc = ref.watch(hfTokenServiceProvider);
  return svc.read();
});
