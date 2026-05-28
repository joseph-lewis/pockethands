// Tests for the bootstrap JWT validation wired into [AuthController]
// (PRD §2 T-FR-2; AC-1, AC-5 + "Login With Either" AC-F7 / T-LE-F8).
//
// The boot probe now hits the auth-gated `/api/v1/auth/whoami` endpoint
// (T-LE-F8) instead of the unauthenticated-friendly config endpoint, so
// the "valid" branch returns a real whoami body. Three branches, one per
// [JwtBootstrapResult]:
//   - valid (200 whoami)      → active account stays signed in.
//   - expired (401)           → signed out + active pointer cleared
//                               (AC-1/AC-F7: bounce to /onboarding), row kept.
//   - networkUnknown (timeout)→ stays signed in (AC-5: never log out on
//                               a transient blip).
//
// Strategy mirrors `jwt_bootstrap_validator_test.dart`: override the
// `authenticatedDioProvider` with a Dio whose [HttpClientAdapter] is a
// stub (the `whoamiServiceProvider` builds over it), and seed an
// `InMemoryAccountStore` with one active account so we exercise the real
// `build()` → validator → store code path.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/account_store.dart';
import 'package:pockethands/core/auth/auth_controller.dart';

/// Fake adapter: runs [handler] for every request. The handler returns a
/// [ResponseBody] (HTTP-level reply) or throws a [DioException]
/// (connection-level failure) to simulate a timeout.
class _StubAdapter implements HttpClientAdapter {
  _StubAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<dynamic>? cancelFuture,
  ) =>
      handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object body, {int status = 200}) {
  return ResponseBody.fromBytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: const {
      Headers.contentTypeHeader: ['application/json'],
    },
  );
}

Dio _dioReturning(_StubAdapter adapter) {
  final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 1)));
  dio.httpClientAdapter = adapter;
  return dio;
}

const Account _account = Account(
  userId: 'github:42',
  jwt: 'stale.jwt.token',
  login: 'octocat',
);

ProviderContainer _container({
  required Dio dio,
  required AccountStore store,
}) {
  final container = ProviderContainer(
    overrides: <Override>[
      accountStoreProvider.overrideWithValue(store),
      authenticatedDioProvider.overrideWithValue(dio),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  group('AuthController bootstrap JWT validation (T-FR-2)', () {
    test('valid (200 whoami) → keeps the active account signed in', () async {
      final store = InMemoryAccountStore();
      await store.upsert(_account);
      final container = _container(
        dio: _dioReturning(
          _StubAdapter(
            (o) async =>
                _json(<String, Object>{'canonical_user_id': 'github:42'}),
          ),
        ),
        store: store,
      );

      final account = await container.read(authControllerProvider.future);

      expect(account, isNotNull);
      expect(account!.userId, _account.userId);
      expect((await store.snapshot()).activeUserId, _account.userId);
    });

    test('expired (401) → signs out and clears the active pointer (AC-1)',
        () async {
      final store = InMemoryAccountStore();
      await store.upsert(_account);
      final container = _container(
        dio: _dioReturning(
          _StubAdapter(
            (o) async => _json(<String, Object>{'error': 'auth_required'}, status: 401),
          ),
        ),
        store: store,
      );

      final account = await container.read(authControllerProvider.future);

      expect(account, isNull, reason: 'definitive 401 must bounce to onboarding');
      final snap = await store.snapshot();
      expect(snap.activeUserId, isNull,
          reason: 'active pointer cleared so cold start lands on /onboarding');
      expect(snap.accounts, isNotEmpty,
          reason: 'row itself is kept so re-auth reuses it');
    });

    test('networkUnknown (timeout) → keeps the user signed in (AC-5)',
        () async {
      final store = InMemoryAccountStore();
      await store.upsert(_account);
      final container = _container(
        dio: _dioReturning(
          _StubAdapter(
            (o) async => throw DioException(
              requestOptions: o,
              type: DioExceptionType.connectionTimeout,
              error: 'simulated timeout',
            ),
          ),
        ),
        store: store,
      );

      final account = await container.read(authControllerProvider.future);

      expect(account, isNotNull, reason: 'AC-5: never log out on a network blip');
      expect(account!.userId, _account.userId);
      expect((await store.snapshot()).activeUserId, _account.userId);
    });
  });
}
