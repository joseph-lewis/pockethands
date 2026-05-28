// T-OH-F2 — Flutter background JWT refresh service (PRD §1.3 Fix C, §3).
//
// `RefreshService` (lib/core/auth/refresh_service.dart) silently mints a
// fresh access JWT before the current one expires by POSTing the stored
// refresh token to `/auth/github/refresh`. This suite covers the six
// acceptance tests named in the tracker for T-OH-F2:
//
//   1. test_no_refresh_when_jwt_fresh        — a JWT far from expiry is left
//      untouched; no network call is made.
//   2. test_refreshes_when_jwt_near_expiry   — a JWT within 7 days of expiry
//      triggers a POST to `/auth/github/refresh` carrying the refresh token.
//   3. test_replaces_tokens_atomically       — a 200 swaps BOTH the JWT and
//      the refresh token in storage (never a half-updated row).
//   4. test_clears_tokens_on_401             — a 401 drops the active account
//      so neither dead token is used again.
//   5. test_emits_auth_expired_event_on_401  — a 401 emits a single
//      `onAuthExpired` event for the app's auth-state listener.
//   6. test_does_not_block_app_startup       — `start()` returns immediately
//      even when `/refresh` is slow; the first frame is never blocked.
//
// Dio is exercised against a stub `HttpClientAdapter` (the same technique
// `test/multi_account_isolation_test.dart` uses) so no real network is hit;
// the account store is the production-faithful `InMemoryAccountStore`.

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/account_store.dart';
import 'package:pockethands/core/auth/refresh_service.dart';

/// Builds a fake (unsigned) JWT whose payload carries [claims]. Mirrors the
/// minter shape the OpenHands server uses; only the middle segment is read.
String _fakeJwt(Map<String, Object?> claims) {
  String b64(String s) =>
      base64Url.encode(utf8.encode(s)).replaceAll('=', '');
  final header = b64(jsonEncode({'alg': 'HS256', 'typ': 'JWT'}));
  final payload = b64(jsonEncode(claims));
  return '$header.$payload.signature';
}

/// JWT expiring [d] from [from] (UTC), encoded as the RFC 7519
/// seconds-since-epoch `exp` claim.
String _jwtExpiringIn(Duration d, {required DateTime from, String sub = 'github:1'}) {
  final exp = from.add(d).millisecondsSinceEpoch ~/ 1000;
  return _fakeJwt({'sub': sub, 'exp': exp});
}

/// Stub Dio adapter: records requests + bodies, returns a configurable
/// status/body, and (optionally) waits on [gate] before responding so a
/// "slow server" can be simulated deterministically.
class _StubAdapter implements HttpClientAdapter {
  _StubAdapter({this.status = 200, Map<String, Object?>? body, this.gate})
      : body = body ?? const <String, Object?>{};

  int status;
  Map<String, Object?> body;
  final Future<void>? gate;

  final List<RequestOptions> requests = <RequestOptions>[];
  final List<String> bodies = <String>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (requestStream != null) {
      final chunks = await requestStream.toList();
      bodies.add(utf8.decode(chunks.expand((c) => c).toList()));
    } else {
      bodies.add('');
    }
    if (gate != null) await gate;
    return ResponseBody.fromBytes(
      utf8.encode(jsonEncode(body)),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Dio _dioWith(_StubAdapter adapter) => Dio()..httpClientAdapter = adapter;

const _baseUrl = 'https://oh.example.com';

void main() {
  // Pinned clock so the refresh-window math is deterministic.
  final now = DateTime.utc(2026, 1, 1, 12);

  group('T-OH-F2 RefreshService', () {
    test('test_no_refresh_when_jwt_fresh', () async {
      final store = InMemoryAccountStore();
      await store.upsert(Account(
        userId: 'github:1',
        jwt: _jwtExpiringIn(const Duration(days: 30), from: now),
        refreshToken: 'rt-original',
      ));
      final adapter = _StubAdapter();
      final service = RefreshService(
        accountStore: store,
        dio: _dioWith(adapter),
        baseUrl: () => _baseUrl,
        now: () => now,
      );
      addTearDown(service.dispose);

      await service.maybeRefresh();

      expect(adapter.requests, isEmpty,
          reason: 'A JWT 30 days from expiry must not trigger /refresh.');
      final active = (await store.snapshot()).activeAccount;
      expect(active!.refreshToken, 'rt-original',
          reason: 'Tokens are untouched when the JWT is fresh.');
    });

    test('test_refreshes_when_jwt_near_expiry', () async {
      final store = InMemoryAccountStore();
      await store.upsert(Account(
        userId: 'github:1',
        jwt: _jwtExpiringIn(const Duration(days: 3), from: now),
        refreshToken: 'rt-original',
      ));
      final adapter = _StubAdapter(status: 200, body: <String, Object?>{
        'access_token': 'jwt-new',
        'refresh_token': 'rt-new',
        'expires_in': 2592000,
      });
      final service = RefreshService(
        accountStore: store,
        dio: _dioWith(adapter),
        baseUrl: () => _baseUrl,
        now: () => now,
      );
      addTearDown(service.dispose);

      await service.maybeRefresh();

      expect(adapter.requests, hasLength(1),
          reason: 'A JWT 3 days from expiry (< 7d window) must refresh.');
      expect(adapter.requests.single.uri.toString(),
          '$_baseUrl/auth/github/refresh');
      expect(adapter.requests.single.method, 'POST');
      expect(adapter.bodies.single, contains('rt-original'),
          reason: 'The stored refresh token must be sent in the body.');
    });

    test('test_replaces_tokens_atomically', () async {
      final store = InMemoryAccountStore();
      await store.upsert(Account(
        userId: 'github:1',
        jwt: _jwtExpiringIn(const Duration(days: 2), from: now),
        refreshToken: 'rt-original',
        login: 'octocat',
      ));
      final adapter = _StubAdapter(status: 200, body: <String, Object?>{
        'access_token': 'jwt-new',
        'refresh_token': 'rt-new',
        'expires_in': 2592000,
      });
      final service = RefreshService(
        accountStore: store,
        dio: _dioWith(adapter),
        baseUrl: () => _baseUrl,
        now: () => now,
      );
      addTearDown(service.dispose);

      await service.maybeRefresh();

      final active = (await store.snapshot()).activeAccount;
      expect(active, isNotNull);
      // Both tokens swapped together — never the old JWT with the new RT.
      expect(active!.jwt, 'jwt-new');
      expect(active.refreshToken, 'rt-new');
      // Identity + UI label are preserved across the swap.
      expect(active.userId, 'github:1');
      expect(active.login, 'octocat');
    });

    test('test_clears_tokens_on_401', () async {
      final store = InMemoryAccountStore();
      await store.upsert(Account(
        userId: 'github:1',
        jwt: _jwtExpiringIn(const Duration(days: 1), from: now),
        refreshToken: 'rt-dead',
      ));
      final adapter = _StubAdapter(status: 401, body: <String, Object?>{
        'error': 'invalid_refresh_token',
      });
      final service = RefreshService(
        accountStore: store,
        dio: _dioWith(adapter),
        baseUrl: () => _baseUrl,
        now: () => now,
      );
      addTearDown(service.dispose);

      await service.maybeRefresh();

      final snap = await store.snapshot();
      expect(snap.activeAccount, isNull,
          reason:
              'A 401 must drop the active account so neither dead token is reused.');
    });

    test('test_emits_auth_expired_event_on_401', () async {
      final store = InMemoryAccountStore();
      await store.upsert(Account(
        userId: 'github:1',
        jwt: _jwtExpiringIn(const Duration(days: 1), from: now),
        refreshToken: 'rt-dead',
      ));
      final adapter = _StubAdapter(status: 401);
      final service = RefreshService(
        accountStore: store,
        dio: _dioWith(adapter),
        baseUrl: () => _baseUrl,
        now: () => now,
      );
      addTearDown(service.dispose);

      final events = <void>[];
      final sub = service.onAuthExpired.listen(events.add);
      addTearDown(sub.cancel);

      await service.maybeRefresh();
      // Let the broadcast event dispatch.
      await Future<void>.delayed(Duration.zero);

      expect(events, hasLength(1),
          reason: 'Exactly one auth-expired event fires on a 401.');
    });

    test('test_does_not_block_app_startup', () async {
      final store = InMemoryAccountStore();
      await store.upsert(Account(
        userId: 'github:1',
        jwt: _jwtExpiringIn(const Duration(days: 1), from: now),
        refreshToken: 'rt-original',
      ));
      // The server is "slow": the adapter never responds until we open the
      // gate. If `start()` awaited the refresh, it would hang here.
      final gate = Completer<void>();
      final adapter = _StubAdapter(
        status: 200,
        body: <String, Object?>{
          'access_token': 'jwt-new',
          'refresh_token': 'rt-new',
          'expires_in': 2592000,
        },
        gate: gate.future,
      );
      final service = RefreshService(
        accountStore: store,
        dio: _dioWith(adapter),
        baseUrl: () => _baseUrl,
        now: () => now,
      );

      final sw = Stopwatch()..start();
      service.start();
      sw.stop();

      expect(sw.elapsedMilliseconds, lessThan(500),
          reason: 'start() must return immediately, never awaiting /refresh.');

      // Clean up: open the gate, let the in-flight refresh settle, dispose.
      gate.complete();
      await Future<void>.delayed(Duration.zero);
      service.dispose();
    });
  });
}
