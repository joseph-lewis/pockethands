// Tests for the dio auth interceptor (PRD §6.2, §7.8, §9).
//
// Two behaviours under test:
//   1. onRequest: attaches `Authorization: Bearer <jwt>` from the
//      active account, leaves explicit per-request headers alone, and
//      sends nothing when there's no active account.
//   2. onError: on a 401 it clears the active-account pointer and
//      fires the `onUnauthorized` callback exactly once.
//
// We drive the interceptor through a real `Dio` instance whose
// transport is replaced by a `_FakeAdapter` — no real network, fully
// deterministic.

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/core/api/auth_interceptor.dart';
import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/account_store.dart';
import 'package:pockethands/core/auth/auth_controller.dart';

/// Captures requests and returns a programmable response, so we can
/// assert on the headers Dio emits AFTER interceptors run.
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter({int statusCode = 200, Map<String, String> body = const {}})
      : _statusCode = statusCode,
        _body = body;

  int _statusCode;
  Map<String, String> _body;
  final List<RequestOptions> requests = <RequestOptions>[];

  void reply({required int statusCode, Map<String, String> body = const {}}) {
    _statusCode = statusCode;
    _body = body;
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final bytes = utf8.encode(jsonEncode(_body));
    return ResponseBody.fromBytes(
      bytes,
      _statusCode,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Dio _dioWithInterceptor(AuthInterceptor interceptor, _FakeAdapter adapter) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  dio.interceptors.add(interceptor);
  return dio;
}

void main() {
  group('AuthInterceptor.onRequest', () {
    test('attaches Bearer JWT from the active account', () async {
      final store = InMemoryAccountStore();
      await store.upsert(
        const Account(userId: 'github:1', jwt: 'jwt-abc', login: 'me'),
      );
      final adapter = _FakeAdapter();
      final dio = _dioWithInterceptor(
        AuthInterceptor(accountStore: store),
        adapter,
      );

      await dio.get<dynamic>('https://example.com/api/v1/settings');

      expect(adapter.requests, hasLength(1));
      expect(
        adapter.requests.single.headers[kAuthorizationHeader],
        'Bearer jwt-abc',
      );
    });

    test('does NOT overwrite an explicit Authorization header', () async {
      final store = InMemoryAccountStore();
      await store.upsert(
        const Account(userId: 'github:1', jwt: 'jwt-abc'),
      );
      final adapter = _FakeAdapter();
      final dio = _dioWithInterceptor(
        AuthInterceptor(accountStore: store),
        adapter,
      );

      await dio.get<dynamic>(
        'https://example.com/api/v1/settings',
        options: Options(headers: {kAuthorizationHeader: 'Bearer override'}),
      );

      expect(
        adapter.requests.single.headers[kAuthorizationHeader],
        'Bearer override',
      );
    });

    test('omits the header entirely when no account is active', () async {
      final store = InMemoryAccountStore();
      // No upsert — store is empty.
      final adapter = _FakeAdapter();
      final dio = _dioWithInterceptor(
        AuthInterceptor(accountStore: store),
        adapter,
      );

      await dio.get<dynamic>('https://example.com/api/v1/web-client/config');

      expect(
        adapter.requests.single.headers.containsKey(kAuthorizationHeader),
        isFalse,
      );
    });

    test('omits the header when the active-account pointer was cleared',
        () async {
      // Re-creating the PRD §9 "JWT expired, signed out" state: row
      // still in the store but no active pointer.
      final store = InMemoryAccountStore();
      await store.upsert(
        const Account(userId: 'github:1', jwt: 'jwt-stale'),
      );
      await store.clearActive();
      final adapter = _FakeAdapter();
      final dio = _dioWithInterceptor(
        AuthInterceptor(accountStore: store),
        adapter,
      );

      await dio.get<dynamic>('https://example.com/api/v1/settings');

      expect(
        adapter.requests.single.headers.containsKey(kAuthorizationHeader),
        isFalse,
      );
    });
  });

  group('AuthInterceptor.onError', () {
    test('on 401, clears the active pointer and fires onUnauthorized',
        () async {
      final store = InMemoryAccountStore();
      await store.upsert(
        const Account(userId: 'github:1', jwt: 'jwt-stale', login: 'me'),
      );
      expect((await store.snapshot()).activeUserId, 'github:1');

      var callbackCount = 0;
      final interceptor = AuthInterceptor(
        accountStore: store,
        onUnauthorized: () => callbackCount++,
      );
      final adapter = _FakeAdapter(statusCode: 401);
      final dio = _dioWithInterceptor(interceptor, adapter);

      await expectLater(
        dio.get<dynamic>('https://example.com/api/v1/settings'),
        throwsA(isA<DioException>()),
      );

      final snap = await store.snapshot();
      expect(snap.activeUserId, isNull,
          reason: '401 must clear the active-account pointer');
      // Account row preserved so the user can re-auth into the same id.
      expect(snap.accounts, hasLength(1));
      expect(callbackCount, 1);
    });

    test('non-401 errors are passed through untouched', () async {
      final store = InMemoryAccountStore();
      await store.upsert(
        const Account(userId: 'github:1', jwt: 'jwt-abc'),
      );

      var callbackCount = 0;
      final interceptor = AuthInterceptor(
        accountStore: store,
        onUnauthorized: () => callbackCount++,
      );
      final adapter = _FakeAdapter(statusCode: 500);
      final dio = _dioWithInterceptor(interceptor, adapter);

      await expectLater(
        dio.get<dynamic>('https://example.com/api/v1/settings'),
        throwsA(isA<DioException>()),
      );

      // Active account untouched; no sign-out triggered.
      expect((await store.snapshot()).activeUserId, 'github:1');
      expect(callbackCount, 0);
    });

    test('403 (allow-list rejection) is NOT treated as sign-out',
        () async {
      // PRD §3.6: a 403 from the allow-list check means the JWT itself
      // is fine — it's the GitHub login that isn't allowed. We must
      // not clear the active account on a 403 or we'd loop the user
      // into a re-auth that produces the same 403.
      final store = InMemoryAccountStore();
      await store.upsert(
        const Account(userId: 'github:1', jwt: 'jwt-abc'),
      );
      var callbackCount = 0;
      final interceptor = AuthInterceptor(
        accountStore: store,
        onUnauthorized: () => callbackCount++,
      );
      final adapter = _FakeAdapter(statusCode: 403);
      final dio = _dioWithInterceptor(interceptor, adapter);

      await expectLater(
        dio.get<dynamic>('https://example.com/api/v1/settings'),
        throwsA(isA<DioException>()),
      );

      expect((await store.snapshot()).activeUserId, 'github:1');
      expect(callbackCount, 0);
    });
  });

  group('authenticatedDioProvider', () {
    test('attaches the auth interceptor and integrates with the store',
        () async {
      final store = InMemoryAccountStore();
      await store.upsert(
        const Account(userId: 'github:7', jwt: 'wired-jwt'),
      );
      final container = ProviderContainer(
        overrides: [
          accountStoreProvider.overrideWithValue(store),
        ],
      );
      addTearDown(container.dispose);

      final dio = container.read(authenticatedDioProvider);
      final adapter = _FakeAdapter();
      dio.httpClientAdapter = adapter;

      await dio.get<dynamic>('https://example.com/anything');

      expect(
        adapter.requests.single.headers[kAuthorizationHeader],
        'Bearer wired-jwt',
      );
    });

    test('a 401 through the provider clears the auth controller cache',
        () async {
      final store = InMemoryAccountStore();
      await store.upsert(
        const Account(userId: 'github:7', jwt: 'stale'),
      );
      final container = ProviderContainer(
        overrides: [
          accountStoreProvider.overrideWithValue(store),
        ],
      );
      addTearDown(container.dispose);

      // Prime the auth controller with the active account.
      final initial = await container.read(authControllerProvider.future);
      expect(initial?.userId, 'github:7');

      final dio = container.read(authenticatedDioProvider);
      final adapter = _FakeAdapter(statusCode: 401);
      dio.httpClientAdapter = adapter;

      await expectLater(
        dio.get<dynamic>('https://example.com/anything'),
        throwsA(isA<DioException>()),
      );

      // Active pointer cleared in the store...
      expect((await store.snapshot()).activeUserId, isNull);
      // ...and the controller cache reflects the sign-out.
      expect(container.read(authControllerProvider).valueOrNull, isNull);
    });
  });

  group('AuthController', () {
    test('build() returns the active account from the store', () async {
      final store = InMemoryAccountStore();
      await store.upsert(
        const Account(userId: 'github:1', jwt: 'j', login: 'me'),
      );
      final container = ProviderContainer(
        overrides: [
          accountStoreProvider.overrideWithValue(store),
        ],
      );
      addTearDown(container.dispose);

      final value = await container.read(authControllerProvider.future);
      expect(value?.userId, 'github:1');
      expect(value?.login, 'me');
    });

    test('build() returns null when no account is active', () async {
      final store = InMemoryAccountStore();
      final container = ProviderContainer(
        overrides: [
          accountStoreProvider.overrideWithValue(store),
        ],
      );
      addTearDown(container.dispose);

      final value = await container.read(authControllerProvider.future);
      expect(value, isNull);
    });

    test('refresh() re-reads the store after an upsert', () async {
      final store = InMemoryAccountStore();
      final container = ProviderContainer(
        overrides: [
          accountStoreProvider.overrideWithValue(store),
        ],
      );
      addTearDown(container.dispose);

      // Initial load: nobody.
      expect(await container.read(authControllerProvider.future), isNull);

      await store.upsert(
        const Account(userId: 'github:9', jwt: 'fresh', login: 'bro'),
      );
      await container.read(authControllerProvider.notifier).refresh();
      final v = await container.read(authControllerProvider.future);
      expect(v?.userId, 'github:9');
    });

    test('markSignedOut() flips the cache to data(null)', () async {
      final store = InMemoryAccountStore();
      await store.upsert(
        const Account(userId: 'github:1', jwt: 'j'),
      );
      final container = ProviderContainer(
        overrides: [
          accountStoreProvider.overrideWithValue(store),
        ],
      );
      addTearDown(container.dispose);
      // Prime.
      await container.read(authControllerProvider.future);
      container.read(authControllerProvider.notifier).markSignedOut();
      expect(container.read(authControllerProvider).valueOrNull, isNull);
    });
  });
}
