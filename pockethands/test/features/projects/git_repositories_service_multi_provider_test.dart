// Tests for [GitRepositoriesService] multi-provider behaviour (T-GL-F13).
//
// Acceptance criteria from .ralph/tracker.md T-GL-F13:
//   1. Single-provider [search] hits exactly one URL and that URL carries
//      `?provider=github` (the param is plumbed through, not dropped).
//   2. [searchAllLinkedProviders] fires N parallel requests (one per
//      provider), merges their results into a single list, and each
//      returned [Repository] keeps the `gitProvider` field decoded from
//      its source payload.
//   3. One provider returning 401 does NOT abort the others — the
//      caller still gets the successful provider's rows.
//
// Strategy: install an [HttpClientAdapter] under a fresh [Dio] so the
// service's real `validateStatus`, query-string assembly, and JSON
// decoding all execute. Mirrors the pattern in
// `test/features/settings/linked_providers/linked_providers_service_test.dart`.

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/projects/git_repositories_service.dart';
import 'package:pockethands/features/projects/repository.dart';

class _CapturingAdapter implements HttpClientAdapter {
  _CapturingAdapter(this.handler);

  /// Per-request handler. The adapter records every request it sees so
  /// tests can assert on URLs, query strings, and fan-out behaviour.
  final Future<ResponseBody> Function(RequestOptions options) handler;
  final List<RequestOptions> allOptions = <RequestOptions>[];

  RequestOptions? get lastOptions =>
      allOptions.isEmpty ? null : allOptions.last;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<dynamic>? cancelFuture,
  ) async {
    allOptions.add(options);
    return handler(options);
  }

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

Dio _buildDio(_CapturingAdapter adapter) {
  final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 1)));
  dio.httpClientAdapter = adapter;
  return dio;
}

const String _baseUrl = 'http://example.test';

/// Builds the JSON shape `/api/v1/git/repositories/search` returns —
/// a bare array of rows (see [Repository.listFromJson]).
List<Map<String, Object>> _repoRows(
  String provider,
  List<String> fullNames,
) {
  return [
    for (final fn in fullNames)
      <String, Object>{
        'full_name': fn,
        'git_provider': provider,
        'is_private': false,
      },
  ];
}

void main() {
  group('GitRepositoriesService.search (T-GL-F13 single-provider)', () {
    test(
        'provider="github" → exactly one request with ?provider=github '
        'in the query string',
        () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(_repoRows('github', ['octocat/Hello-World'])),
      );
      final svc = GitRepositoriesService(dio: _buildDio(adapter));

      final out = await svc.search(
        baseUrl: _baseUrl,
        query: '',
        provider: 'github',
      );

      // Exactly one wire request.
      expect(adapter.allOptions, hasLength(1));
      final req = adapter.lastOptions!;
      expect(req.method, 'GET');
      expect(req.path, '$_baseUrl/api/v1/git/repositories/search');
      // The ?provider=github param is plumbed through. We assert on the
      // assembled URI (Dio serialises queryParameters into it).
      expect(req.uri.queryParameters['provider'], 'github');
      // No `query` param when caller passed empty.
      expect(req.uri.queryParameters.containsKey('query'), isFalse);

      // Sanity: response is decoded.
      expect(out, isA<GitRepositoriesOk>());
      expect((out as GitRepositoriesOk).items, hasLength(1));
      expect(out.items.single.gitProvider, 'github');
    });

    test('provider=null → ?provider= param is omitted entirely', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(_repoRows('github', ['a/b'])),
      );
      final svc = GitRepositoriesService(dio: _buildDio(adapter));

      await svc.search(baseUrl: _baseUrl, query: 'demo');

      expect(adapter.allOptions, hasLength(1));
      final req = adapter.lastOptions!;
      expect(req.uri.queryParameters.containsKey('provider'), isFalse);
      expect(req.uri.queryParameters['query'], 'demo');
    });

    test('provider="gitlab" → ?provider=gitlab plumbed through', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(_repoRows('gitlab', ['group/proj'])),
      );
      final svc = GitRepositoriesService(dio: _buildDio(adapter));

      await svc.search(baseUrl: _baseUrl, provider: 'gitlab');
      expect(adapter.lastOptions!.uri.queryParameters['provider'], 'gitlab');
    });
  });

  group(
      'GitRepositoriesService.searchAllLinkedProviders '
      '(T-GL-F13 fan-out + merge + per-row gitProvider preserved)', () {
    test('two providers → 2 parallel requests, merged list, gitProvider kept',
        () async {
      // Record every request — and gate them on a Completer so we can
      // prove they ran in parallel (both must arrive before either is
      // allowed to complete).
      final firstSeen = Completer<void>();
      final secondSeen = Completer<void>();

      final adapter = _CapturingAdapter((opts) async {
        final p = opts.uri.queryParameters['provider'];
        if (p == 'github') {
          firstSeen.complete();
          // Don't return until the gitlab request has also arrived —
          // proves Future.wait fan-out (sequential calls would deadlock).
          await secondSeen.future;
          return _json(_repoRows('github', ['octocat/Hello-World', 'a/b']));
        } else if (p == 'gitlab') {
          secondSeen.complete();
          await firstSeen.future;
          return _json(_repoRows('gitlab', ['group/proj']));
        }
        fail('Unexpected provider in fan-out: $p');
      });
      final svc = GitRepositoriesService(dio: _buildDio(adapter));

      final merged = await svc.searchAllLinkedProviders(
        baseUrl: _baseUrl,
        providers: const ['github', 'gitlab'],
        query: '',
      );

      // 2 parallel requests landed on the adapter.
      expect(adapter.allOptions, hasLength(2));
      final providers =
          adapter.allOptions.map((o) => o.uri.queryParameters['provider']).toSet();
      expect(providers, {'github', 'gitlab'});

      // Merge preserves both sets (3 rows total) and per-row gitProvider.
      expect(merged, hasLength(3));
      final byName = {for (final r in merged) r.fullName: r.gitProvider};
      expect(byName['octocat/Hello-World'], 'github');
      expect(byName['a/b'], 'github');
      expect(byName['group/proj'], 'gitlab');
    });

    test('one provider 401 → other provider still returned (no abort)',
        () async {
      final adapter = _CapturingAdapter((opts) async {
        final p = opts.uri.queryParameters['provider'];
        if (p == 'github') {
          return _json(<String, Object>{'detail': 'token expired'},
              status: 401);
        }
        if (p == 'gitlab') {
          return _json(_repoRows('gitlab', ['group/proj', 'group/lib']));
        }
        fail('Unexpected provider: $p');
      });
      final svc = GitRepositoriesService(dio: _buildDio(adapter));

      final merged = await svc.searchAllLinkedProviders(
        baseUrl: _baseUrl,
        providers: const ['github', 'gitlab'],
        query: 'q',
      );

      // GitHub's 401 dropped silently → only gitlab rows remain. The
      // call DID NOT throw and DID NOT short-circuit gitlab's success.
      expect(merged, hasLength(2));
      expect(merged.every((r) => r.gitProvider == 'gitlab'), isTrue);
      expect(merged.map((r) => r.fullName).toSet(),
          {'group/proj', 'group/lib'});

      // Both wires were attempted (parallel fan-out, not bail-on-first).
      expect(adapter.allOptions, hasLength(2));
      expect(
        adapter.allOptions
            .map((o) => o.uri.queryParameters['provider'])
            .toSet(),
        {'github', 'gitlab'},
      );
    });

    test('one provider 403 (not connected) → other provider still returned',
        () async {
      // T-6: a 403 maps to GitRepositoriesProviderNotConnected for the
      // single-provider path, but in the fan-out it must behave like the
      // 401 case — drop that provider's slot, never abort the others.
      final adapter = _CapturingAdapter((opts) async {
        final p = opts.uri.queryParameters['provider'];
        if (p == 'github') {
          return _json(<String, Object>{'detail': 'provider not connected'},
              status: 403);
        }
        if (p == 'gitlab') {
          return _json(_repoRows('gitlab', ['group/proj']));
        }
        fail('Unexpected provider: $p');
      });
      final svc = GitRepositoriesService(dio: _buildDio(adapter));

      final merged = await svc.searchAllLinkedProviders(
        baseUrl: _baseUrl,
        providers: const ['github', 'gitlab'],
        query: '',
      );

      expect(merged, hasLength(1));
      expect(merged.single.gitProvider, 'gitlab');
      expect(adapter.allOptions, hasLength(2));
    });

    test('one provider 5xx error → other provider still returned', () async {
      final adapter = _CapturingAdapter((opts) async {
        final p = opts.uri.queryParameters['provider'];
        if (p == 'gitlab') {
          return _json(<String, Object>{}, status: 500);
        }
        return _json(_repoRows('github', ['octocat/Hello-World']));
      });
      final svc = GitRepositoriesService(dio: _buildDio(adapter));

      final merged = await svc.searchAllLinkedProviders(
        baseUrl: _baseUrl,
        providers: const ['github', 'gitlab'],
        query: '',
      );

      expect(merged, hasLength(1));
      expect(merged.single.fullName, 'octocat/Hello-World');
      expect(merged.single.gitProvider, 'github');
    });

    test('empty providers list → zero requests, empty result', () async {
      final adapter = _CapturingAdapter(
        (opts) async => fail('Should not fire any request when providers=[]'),
      );
      final svc = GitRepositoriesService(dio: _buildDio(adapter));

      final merged = await svc.searchAllLinkedProviders(
        baseUrl: _baseUrl,
        providers: const <String>[],
        query: 'anything',
      );

      expect(merged, isEmpty);
      expect(adapter.allOptions, isEmpty);
    });

    test('query param is forwarded to every provider in the fan-out',
        () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(_repoRows(
            opts.uri.queryParameters['provider'] ?? 'github', const [])),
      );
      final svc = GitRepositoriesService(dio: _buildDio(adapter));

      await svc.searchAllLinkedProviders(
        baseUrl: _baseUrl,
        providers: const ['github', 'gitlab'],
        query: 'flutter',
      );

      expect(adapter.allOptions, hasLength(2));
      for (final opts in adapter.allOptions) {
        expect(opts.uri.queryParameters['query'], 'flutter');
      }
    });
  });
}
