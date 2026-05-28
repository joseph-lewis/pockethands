// T-OH-F3 — Flutter logout revokes server-side refresh tokens (PRD §1.3, §3).
//
// `LogoutService` (lib/core/auth/logout_service.dart) POSTs to
// `/api/v1/auth/logout` (Bearer JWT) to revoke all of the user's server-side
// refresh tokens BEFORE clearing the local account row, and clears local
// storage even when the server call fails (best-effort). This suite covers the
// two acceptance tests named in the tracker for T-OH-F3:
//
//   1. test_logout_calls_server_then_clears_local — a successful logout hits
//      POST /api/v1/auth/logout with the JWT as a Bearer credential, then the
//      local account row is gone.
//   2. test_logout_clears_local_even_if_server_fails — when /logout errors
//      (network failure), the local account row is STILL cleared.
//
// Dio is exercised against a stub `HttpClientAdapter` (the same technique
// `refresh_service_test.dart` / `multi_account_isolation_test.dart` use) so no
// real network is hit; the account store is the production-faithful
// `InMemoryAccountStore`.

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/account_store.dart';
import 'package:pockethands/core/auth/logout_service.dart';

/// Stub Dio adapter: records requests, returns a configurable status, and —
/// when [fail] is true — throws so a network failure can be simulated.
class _StubAdapter implements HttpClientAdapter {
  _StubAdapter({this.status = 204, this.fail = false});

  int status;
  bool fail;

  final List<RequestOptions> requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (fail) {
      throw DioException.connectionError(
        requestOptions: options,
        reason: 'simulated network failure',
      );
    }
    return ResponseBody.fromBytes(utf8.encode(''), status, headers: {});
  }

  @override
  void close({bool force = false}) {}
}

Dio _dioWith(_StubAdapter adapter) => Dio()..httpClientAdapter = adapter;

const _baseUrl = 'https://oh.example.com';

void main() {
  group('T-OH-F3 LogoutService', () {
    test('test_logout_calls_server_then_clears_local', () async {
      final store = InMemoryAccountStore();
      await store.upsert(Account(
        userId: 'github:1',
        jwt: 'jwt-active',
        refreshToken: 'rt-original',
        login: 'octocat',
      ));
      final adapter = _StubAdapter(status: 204);
      final service = LogoutService(
        accountStore: store,
        dio: _dioWith(adapter),
        baseUrl: () => _baseUrl,
      );

      await service.logout();

      // Server was called: correct endpoint, POST, JWT as a Bearer credential.
      expect(adapter.requests, hasLength(1),
          reason: 'logout must POST to /api/v1/auth/logout exactly once.');
      expect(adapter.requests.single.uri.toString(),
          '$_baseUrl/api/v1/auth/logout');
      expect(adapter.requests.single.method, 'POST');
      expect(adapter.requests.single.headers['Authorization'],
          'Bearer jwt-active',
          reason: 'The active JWT must authenticate the revocation request.');

      // Local storage cleared AFTER the server call.
      final snap = await store.snapshot();
      expect(snap.activeAccount, isNull,
          reason: 'The active account must be cleared on logout.');
      expect(snap.accounts, isEmpty,
          reason: 'The account row must be removed from local storage.');
    });

    test('test_logout_clears_local_even_if_server_fails', () async {
      final store = InMemoryAccountStore();
      await store.upsert(Account(
        userId: 'github:1',
        jwt: 'jwt-active',
        refreshToken: 'rt-original',
      ));
      // Server is unreachable — every request throws.
      final adapter = _StubAdapter(fail: true);
      final service = LogoutService(
        accountStore: store,
        dio: _dioWith(adapter),
        baseUrl: () => _baseUrl,
      );

      // Must not throw — best-effort logout swallows the network error.
      await service.logout();

      expect(adapter.requests, hasLength(1),
          reason: 'logout still attempts the server revocation.');
      final snap = await store.snapshot();
      expect(snap.activeAccount, isNull,
          reason:
              'Local storage must be cleared even when /logout fails — the user wanted to log out.');
      expect(snap.accounts, isEmpty);
    });
  });
}
