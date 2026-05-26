// T-OH-F1 — Flutter parses the refresh token from the OAuth deep-link
// callback and persists it alongside the JWT (PRD §1.3 Fix C, §2.5).
//
// The hardened OpenHands server now 302s to
//   oh://auth/callback?token=<jwt>&refresh=<rt>
// on a successful login. This suite covers the three acceptance tests
// named in the tracker for T-OH-F1:
//
//   1. test_parses_token_and_refresh_from_callback — both query params
//      surface on the success outcome.
//   2. test_handles_missing_refresh_gracefully — an older server that
//      only returns `?token=` still yields a success outcome, with a
//      null refresh token (backwards-compat per PRD §2.5).
//   3. test_refresh_token_stored_in_secure_storage — an Account carrying
//      a refresh token round-trips through the production
//      `SecureAccountStore` (backed by `flutter_secure_storage`), so the
//      token is actually persisted in the same secure-storage row as the
//      JWT.
//
// The deep-link parse lives in `GitHubOAuthService.parseCallback`
// (lib/core/auth/github_oauth_service.dart), NOT a `deep_link_handler.dart`
// — see .ralph/notes/T-OH-S1-recon.md §3. The test file keeps the
// tracker-named path; it exercises the real parser + real store.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/account_store.dart';
import 'package:pockethands/core/auth/github_oauth_service.dart';

/// In-memory stand-in for the `flutter_secure_storage` platform channel so
/// the production [SecureAccountStore] can be exercised under
/// `flutter test` (no real Keychain / EncryptedSharedPreferences). Mirrors
/// the method names + arg shapes in
/// `MethodChannelFlutterSecureStorage` (read/write/delete/readAll/...).
class _FakeSecureStorageChannel {
  final Map<String, String> store = <String, String>{};

  static const MethodChannel _channel =
      MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, _handle);
  }

  void uninstall() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  }

  Future<Object?> _handle(MethodCall call) async {
    final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
    switch (call.method) {
      case 'write':
        store[args['key'] as String] = args['value'] as String;
        return null;
      case 'read':
        return store[args['key'] as String];
      case 'delete':
        store.remove(args['key'] as String);
        return null;
      case 'deleteAll':
        store.clear();
        return null;
      case 'containsKey':
        return store.containsKey(args['key'] as String);
      case 'readAll':
        return Map<String, String>.from(store);
      default:
        return null;
    }
  }
}

void main() {
  group('T-OH-F1 deep-link callback parses refresh token', () {
    test('test_parses_token_and_refresh_from_callback', () {
      const callback =
          'oh://auth/callback?token=jwt-abc&refresh=rt-xyz&login=octocat';

      final outcome = GitHubOAuthService.parseCallback(callback);

      expect(outcome.kind, GitHubOAuthOutcomeKind.success);
      expect(outcome.jwt, 'jwt-abc');
      expect(outcome.refreshToken, 'rt-xyz',
          reason: 'The `refresh` query param must surface on the outcome.');
      expect(outcome.githubLogin, 'octocat');
    });

    test('test_handles_missing_refresh_gracefully', () {
      // Old-server compatibility (PRD §2.5): a callback with only `?token=`
      // must still be a success — the refresh token is simply absent.
      const callback = 'oh://auth/callback?token=jwt-only&login=octocat';

      final outcome = GitHubOAuthService.parseCallback(callback);

      expect(outcome.kind, GitHubOAuthOutcomeKind.success);
      expect(outcome.jwt, 'jwt-only');
      expect(outcome.refreshToken, isNull,
          reason: 'No `refresh` param ⇒ null, never empty-string or throw.');

      // An explicitly empty refresh value is also treated as absent.
      final emptyRefresh = GitHubOAuthService.parseCallback(
        'oh://auth/callback?token=jwt-only&refresh=',
      );
      expect(emptyRefresh.kind, GitHubOAuthOutcomeKind.success);
      expect(emptyRefresh.refreshToken, isNull);
    });

    test('test_refresh_token_stored_in_secure_storage', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final fakeChannel = _FakeSecureStorageChannel();
      fakeChannel.install();
      addTearDown(fakeChannel.uninstall);

      // Parse a hardened-server callback, build the Account the way the
      // onboarding controller does, and persist it through the REAL
      // secure-storage-backed store.
      final outcome = GitHubOAuthService.parseCallback(
        'oh://auth/callback?token=jwt-abc&refresh=rt-xyz&login=octocat',
      );
      final store = SecureAccountStore();
      final account = Account(
        userId: 'github:42229769',
        jwt: outcome.jwt!,
        refreshToken: outcome.refreshToken,
        login: outcome.githubLogin,
      );
      await store.upsert(account);

      // Read it back through the store: the refresh token must have been
      // persisted in the same secure-storage row as the JWT.
      final readBack = await store.read('github:42229769');
      expect(readBack, isNotNull);
      expect(readBack!.jwt, 'jwt-abc');
      expect(readBack.refreshToken, 'rt-xyz',
          reason:
              'Refresh token must be persisted alongside the JWT in secure storage.');

      // And the raw secure-storage payload genuinely contains it (proves
      // it went through `flutter_secure_storage`, not just the in-memory
      // model).
      final rawRow = fakeChannel.store['${kAccountKeyPrefix}github:42229769'];
      expect(rawRow, isNotNull);
      expect(rawRow, contains('rt-xyz'));
    });
  });
}
