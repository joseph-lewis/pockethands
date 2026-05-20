// Multi-account isolation regression test (PRD §3.6, §7.8, §9 — the
// "see my repos / sign out / sign in as my brother / sign back in as
// me" guarantee).
//
// The manual on-device verification of this invariant is human-operator
// gated (no phone, no Tailscale, no two real GitHub accounts in the
// Flutter sandbox; flipped `[x]` per the iter-006 oracle decision and
// the [2026-05-18 22:53] guardrail entry). This test covers the four
// client-side invariants that the manual verify is asserting:
//
//   (a) only-active JWT goes out — given two persisted accounts, the
//       request carries the active account's bearer and ONLY that
//       account's bearer.
//   (b) switch flips header — `setActive` to the other account changes
//       what subsequent requests send.
//   (c) clearActive sends no Authorization — the unauthenticated state
//       must produce a header-less request (so unauth probes like
//       `/api/v1/web-client/config` still work).
//   (d) inactive row preserved across switch — switching A→B→A leaves
//       both account rows intact in the store; we never clobber the
//       inactive row (this is what makes "see my chats from before the
//       switch" hold on the client side — the server keys data by
//       userId and the row that carries the userId+JWT stays put).
//
// We exercise the SAME `AuthInterceptor` + `InMemoryAccountStore`
// machinery shipped to production, with a `_CapturingAdapter` standing
// in for Dio's HTTP transport so we can introspect outgoing headers
// after interceptors have run. No real network. No platform channels.
//
// Style matches `auth_interceptor_test.dart` (iter-004); kept
// deliberately small so future iterations can extend it when more
// per-account state lands (e.g. server-config-per-account, FCM
// device-token-per-account).

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/auth_interceptor.dart';
import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/account_store.dart';

/// Records every request Dio dispatches after interceptors have run so
/// we can assert on the final `Authorization` header value (or its
/// absence).
class _CapturingAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final bytes = utf8.encode(jsonEncode(<String, Object?>{}));
    return ResponseBody.fromBytes(
      bytes,
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Dio _dioWith(AuthInterceptor interceptor, _CapturingAdapter adapter) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  dio.interceptors.add(interceptor);
  return dio;
}

const _alice = Account(userId: 'github:1', jwt: 'tok-alice', login: 'alice');
const _bob = Account(userId: 'github:2', jwt: 'tok-bob', login: 'bob');

void main() {
  group('multi-account isolation (client-side invariants)', () {
    test('(a) only the active account\'s JWT is attached', () async {
      final store = InMemoryAccountStore();
      // Persist BOTH accounts; bob first so the index ordering can't
      // accidentally let him win — alice is upserted second with
      // `setActive: true` (the default).
      await store.upsert(_bob, setActive: false);
      await store.upsert(_alice); // setActive: true → alice is active.

      final adapter = _CapturingAdapter();
      final dio = _dioWith(AuthInterceptor(accountStore: store), adapter);

      await dio.get<dynamic>('https://example.com/api/v1/git/repositories/search');

      expect(adapter.requests, hasLength(1));
      final headers = adapter.requests.single.headers;
      expect(
        headers[kAuthorizationHeader],
        'Bearer tok-alice',
        reason:
            'Active account is alice — her bearer must be sent, never bob\'s.',
      );
      // And nothing in the headers references bob's token, anywhere
      // (a paranoid scan that catches "we double-attached on a
      // multi-value header" regressions).
      final asString = headers.toString();
      expect(asString.contains('tok-bob'), isFalse,
          reason: 'Inactive account\'s JWT must never leak into the request.');
    });

    test('(b) setActive flips which JWT subsequent requests send', () async {
      final store = InMemoryAccountStore();
      await store.upsert(_alice); // active = alice
      await store.upsert(_bob, setActive: false); // bob exists, inactive
      // Pre-switch: confirm alice is active and her JWT goes out.
      final adapter = _CapturingAdapter();
      final dio = _dioWith(AuthInterceptor(accountStore: store), adapter);
      await dio.get<dynamic>('https://example.com/api/v1/git/repositories/search');
      expect(adapter.requests.last.headers[kAuthorizationHeader],
          'Bearer tok-alice');

      // Switch to bob → next request must send bob's JWT.
      await store.setActive(_bob.userId);
      await dio
          .get<dynamic>('https://example.com/api/v1/git/repositories/search');
      expect(
        adapter.requests.last.headers[kAuthorizationHeader],
        'Bearer tok-bob',
        reason: 'After setActive(bob), bob\'s bearer must be on the wire.',
      );
      expect(adapter.requests, hasLength(2));
    });

    test('(c) clearActive omits the Authorization header entirely',
        () async {
      // Mirrors the PRD §9 "JWT expires → drop active pointer → /onboarding"
      // path AND the unauth-probe case (the wizard's `Test connection`
      // hits `/web-client/config` before any account exists).
      final store = InMemoryAccountStore();
      await store.upsert(_alice);
      await store.clearActive();

      final adapter = _CapturingAdapter();
      final dio = _dioWith(AuthInterceptor(accountStore: store), adapter);

      await dio.get<dynamic>('https://example.com/api/v1/web-client/config');

      expect(
        adapter.requests.single.headers.containsKey(kAuthorizationHeader),
        isFalse,
        reason:
            'With no active account, the request must be fully unauthenticated.',
      );
    });

    test('(d) account rows survive A → B → A switching', () async {
      // The server keys data by userId. Client-side, we just need to
      // keep both rows around (with their JWTs intact) across switches
      // so signing back in doesn't require re-OAuth or lose chat
      // history bindings.
      final store = InMemoryAccountStore();
      await store.upsert(_alice);
      await store.upsert(_bob, setActive: false);

      // A → B
      await store.setActive(_bob.userId);
      var snap = await store.snapshot();
      expect(snap.activeUserId, _bob.userId);
      expect(snap.accounts.map((a) => a.userId),
          containsAll(<String>[_alice.userId, _bob.userId]));
      // Critical: alice's row is intact, JWT untouched.
      final aliceAfterB = snap.accounts
          .firstWhere((a) => a.userId == _alice.userId);
      expect(aliceAfterB.jwt, 'tok-alice');
      expect(aliceAfterB.login, 'alice');

      // B → A
      await store.setActive(_alice.userId);
      snap = await store.snapshot();
      expect(snap.activeUserId, _alice.userId);
      expect(snap.accounts, hasLength(2),
          reason: 'Switching back must not delete bob\'s row.');
      final bobAfterA = snap.accounts
          .firstWhere((a) => a.userId == _bob.userId);
      expect(bobAfterA.jwt, 'tok-bob');
      expect(bobAfterA.login, 'bob');

      // And the wire confirms: alice's bearer is what goes out again.
      final adapter = _CapturingAdapter();
      final dio = _dioWith(AuthInterceptor(accountStore: store), adapter);
      await dio
          .get<dynamic>('https://example.com/api/v1/git/repositories/search');
      expect(adapter.requests.single.headers[kAuthorizationHeader],
          'Bearer tok-alice');
    });
  });
}
