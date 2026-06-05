// Per-user isolation regression test for the Notify settings surface
// (PRD "Finish the Polish" §G3 / T-P6 + tracker box #5 "Per-user isolation
// verified for every new account-scoped surface").
//
// Context: the community-submit surfaces this PRD originally referenced were
// SUPERSEDED by POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED (2026-05-28; see
// the green guard test `test/mcp_community_routes_gone_test.dart`). Per oracle
// Q-20260605T155748Z, the ONLY account-scoped surface this PRD actually touched
// is the notify-threshold settings (`min_duration_seconds`), which rides the
// existing per-user `project_settings`/JWT plumbing. This test pins that
// isolation guarantee so a future regression can't silently leak one user's
// notify settings to another.
//
// The notify settings server store is the single source of truth and derives
// the caller's identity from the bearer JWT alone — the client MUST NEVER supply
// a `user_id` (fail-closed isolation, see `notify_settings_service.dart` header
// + PRD §0.4). We exercise the SAME `AuthInterceptor` + `InMemoryAccountStore`
// machinery shipped to production, with a capturing adapter standing in for
// Dio's transport, and assert four client-side isolation invariants:
//
//   (a) only-active JWT — a notify read carries the active account's bearer and
//       ONLY that account's bearer (an inactive account's token never leaks).
//   (b) switch flips scope — `setActive` to the other account routes subsequent
//       notify reads/writes to that user (no cross-user write bleed).
//   (c) no client-supplied user_id — neither the read query nor the write body
//       carries any `user_id`/`uid`/`account`-style field; identity is JWT-only.
//   (d) fail-closed when signed out — with no active account the request goes
//       out fully unauthenticated, so the server rejects it rather than serving
//       some ambient user's settings.
//
// Style mirrors `test/multi_account_isolation_test.dart` (the existing
// client-side isolation regression). No real network, no platform channels.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/api/auth_interceptor.dart';
import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/account_store.dart';
import 'package:pockethands/features/settings/notify/notify_settings_service.dart';

/// Records every request Dio dispatches after interceptors have run so we can
/// introspect the outgoing `Authorization` header, query params, and body.
class _CapturingAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    // Minimal valid NotifySettingsResult JSON — fromJson tolerates an empty
    // map, so `{}` is enough to drive the Ok path without faking a full blob.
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

const _baseUrl = 'https://example.com';

void main() {
  group('notify settings — per-user isolation (client-side invariants)', () {
    test('(a) a notify read carries ONLY the active account\'s JWT', () async {
      final store = InMemoryAccountStore();
      // Persist bob first/inactive so index ordering can't let him win; alice
      // is upserted second and becomes active (setActive defaults to true).
      await store.upsert(_bob, setActive: false);
      await store.upsert(_alice);

      final adapter = _CapturingAdapter();
      final dio = _dioWith(AuthInterceptor(accountStore: store), adapter);
      final service = NotifySettingsService(dio: dio);

      final result = await service.getSettings(baseUrl: _baseUrl);
      expect(result, isA<NotifySettingsLoadOk>());

      expect(adapter.requests, hasLength(1));
      final headers = adapter.requests.single.headers;
      expect(
        headers[kAuthorizationHeader],
        'Bearer tok-alice',
        reason: 'Active account is alice — only her bearer may be sent.',
      );
      expect(
        headers.toString().contains('tok-bob'),
        isFalse,
        reason: 'An inactive account\'s JWT must never leak into the request.',
      );
    });

    test('(b) setActive re-scopes subsequent notify reads + writes', () async {
      final store = InMemoryAccountStore();
      await store.upsert(_alice); // active = alice
      await store.upsert(_bob, setActive: false);

      final adapter = _CapturingAdapter();
      final dio = _dioWith(AuthInterceptor(accountStore: store), adapter);
      final service = NotifySettingsService(dio: dio);

      // Alice reads her settings.
      await service.getSettings(baseUrl: _baseUrl);
      expect(adapter.requests.last.headers[kAuthorizationHeader],
          'Bearer tok-alice');

      // Switch to bob, then WRITE a threshold change — it must go out as bob,
      // never as alice (no cross-user write bleed).
      await store.setActive(_bob.userId);
      final write = await service.updateSettings(
        baseUrl: _baseUrl,
        diff: <String, dynamic>{'min_duration_seconds': 120},
      );
      expect(write, isA<NotifySettingsLoadOk>());
      expect(
        adapter.requests.last.headers[kAuthorizationHeader],
        'Bearer tok-bob',
        reason: 'After setActive(bob), the write must be scoped to bob.',
      );
      expect(adapter.requests, hasLength(2));
    });

    test('(c) the client NEVER supplies a user_id — JWT is the only identity',
        () async {
      final store = InMemoryAccountStore();
      await store.upsert(_alice);

      final adapter = _CapturingAdapter();
      final dio = _dioWith(AuthInterceptor(accountStore: store), adapter);
      final service = NotifySettingsService(dio: dio);

      // Read: scan path + query params for any identity field.
      await service.getSettings(
        baseUrl: _baseUrl,
        repoKey: 'github.com/alice/repo',
        repoLabel: 'repo',
      );
      final read = adapter.requests.single;
      expect(read.uri.path, '/api/v1/notify/settings');
      for (final key in read.queryParameters.keys) {
        expect(
          key.toLowerCase(),
          isNot(anyOf('user_id', 'uid', 'userid', 'account', 'account_id')),
          reason: 'Read query must not carry a client-supplied identity ($key).',
        );
      }
      // The whole request URI must not smuggle an identity either.
      expect(read.uri.toString().toLowerCase().contains('user_id'), isFalse);

      // Write: scan the body for any identity field — only `settings` and
      // `updated_by` are allowed.
      await service.updateSettings(
        baseUrl: _baseUrl,
        diff: <String, dynamic>{'min_duration_seconds': 90},
      );
      final write = adapter.requests.last;
      final body = write.data;
      expect(body, isA<Map<String, dynamic>>());
      final bodyMap = body as Map<String, dynamic>;
      expect(
        bodyMap.keys,
        unorderedEquals(<String>{'settings', 'updated_by'}),
        reason: 'Write body must carry no user_id — identity is JWT-only.',
      );
      expect((bodyMap['settings'] as Map).containsKey('user_id'), isFalse);
    });

    test('(d) signed-out notify read is fail-closed (no Authorization header)',
        () async {
      // No active account → the request must go out fully unauthenticated so
      // the server rejects it (401), rather than serving an ambient user.
      final store = InMemoryAccountStore();
      await store.upsert(_alice);
      await store.clearActive();

      final adapter = _CapturingAdapter();
      final dio = _dioWith(AuthInterceptor(accountStore: store), adapter);
      final service = NotifySettingsService(dio: dio);

      await service.getSettings(baseUrl: _baseUrl);
      expect(
        adapter.requests.single.headers.containsKey(kAuthorizationHeader),
        isFalse,
        reason: 'Signed out → no bearer → server fail-closes the notify read.',
      );
    });
  });
}
