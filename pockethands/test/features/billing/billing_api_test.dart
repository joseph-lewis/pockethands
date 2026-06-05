// Tests for [BillingApi] (Commercial Launch PRD §4 T-C2). Installs a fake
// [HttpClientAdapter] under a fresh [Dio] so the client's real validateStatus,
// decode, and error-mapping branches execute against the production code path
// (same strategy as test/services/git_ops_api_test.dart).

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/billing/billing_api.dart';
import 'package:pockethands/features/billing/plan.dart';

class _StubAdapter implements HttpClientAdapter {
  _StubAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  RequestOptions? lastOptions;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<dynamic>? cancelFuture,
  ) async {
    lastOptions = options;
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object body, {int status = 200}) => ResponseBody.fromBytes(
      utf8.encode(jsonEncode(body)),
      status,
      headers: const {
        Headers.contentTypeHeader: ['application/json'],
      },
    );

Dio _dio(_StubAdapter adapter) {
  final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 1)));
  dio.httpClientAdapter = adapter;
  return dio;
}

const String _baseUrl = 'http://example.test';

void main() {
  test('fetchCurrentPlan parses a Free plan body and hits the right path',
      () async {
    final adapter = _StubAdapter((_) async => _json(<String, dynamic>{
          'tier': 'free',
          'label': 'Free',
          'status': 'active',
          'price_monthly_usd': 0,
          'limits': <String, dynamic>{
            'storage_gb': 1,
            'concurrent_loops': 1,
          },
        }));
    final api = BillingApi(dio: _dio(adapter));

    final plan = await api.fetchCurrentPlan(baseUrl: _baseUrl);
    expect(plan.tier, BillingTier.free);
    expect(plan.label, 'Free');
    expect(plan.limits.concurrentLoops, 1);
    expect(
      adapter.lastOptions!.uri.toString(),
      'http://example.test/api/billing/me/entitlements',
    );
  });

  test('non-2xx throws BillingApiException with status code', () async {
    final adapter = _StubAdapter(
      (_) async => _json(<String, dynamic>{'detail': 'nope'}, status: 401),
    );
    final api = BillingApi(dio: _dio(adapter));

    expect(
      () => api.fetchCurrentPlan(baseUrl: _baseUrl),
      throwsA(isA<BillingApiException>()
          .having((e) => e.statusCode, 'statusCode', 401)),
    );
  });

  test('invalid base URL throws before any request', () async {
    final adapter = _StubAdapter((_) async => _json(const <String, dynamic>{}));
    final api = BillingApi(dio: _dio(adapter));

    expect(
      () => api.fetchCurrentPlan(baseUrl: 'not a url'),
      throwsA(isA<BillingApiException>()),
    );
    expect(adapter.lastOptions, isNull);
  });

  test('fetchCurrentPlanOrFree swallows errors and returns Free', () async {
    final adapter = _StubAdapter(
      (_) async => _json(<String, dynamic>{'detail': 'boom'}, status: 500),
    );
    final api = BillingApi(dio: _dio(adapter));

    final plan = await api.fetchCurrentPlanOrFree(baseUrl: _baseUrl);
    expect(plan, Plan.free);
  });

  test('createCheckoutSession posts {tier,cycle} and returns the url',
      () async {
    final adapter = _StubAdapter(
      (_) async => _json(<String, dynamic>{'url': 'https://checkout.test/s/1'}),
    );
    final api = BillingApi(dio: _dio(adapter));

    final url = await api.createCheckoutSession(
      baseUrl: _baseUrl,
      tier: BillingTier.power,
      cycle: BillingCycle.yearly,
    );
    expect(url, 'https://checkout.test/s/1');

    final opts = adapter.lastOptions!;
    expect(opts.method, 'POST');
    expect(opts.uri.toString(), 'http://example.test/api/billing/checkout');
    expect(opts.data, <String, dynamic>{'tier': 'power', 'cycle': 'yearly'});
  });

  test('createCheckoutSession rejects an un-purchasable tier before any request',
      () async {
    final adapter = _StubAdapter((_) async => _json(const <String, dynamic>{}));
    final api = BillingApi(dio: _dio(adapter));

    expect(
      () => api.createCheckoutSession(
        baseUrl: _baseUrl,
        tier: BillingTier.free,
        cycle: BillingCycle.monthly,
      ),
      throwsA(isA<BillingApiException>()),
    );
    expect(adapter.lastOptions, isNull);
  });

  test('createCheckoutSession maps a non-2xx to a typed exception', () async {
    final adapter = _StubAdapter(
      (_) async => _json(<String, dynamic>{'detail': 'not configured'},
          status: 503),
    );
    final api = BillingApi(dio: _dio(adapter));

    expect(
      () => api.createCheckoutSession(
        baseUrl: _baseUrl,
        tier: BillingTier.pro,
        cycle: BillingCycle.monthly,
      ),
      throwsA(isA<BillingApiException>()
          .having((e) => e.statusCode, 'statusCode', 503)
          .having((e) => e.message, 'message', 'not configured')),
    );
  });

  test('createPortalSession returns the portal url', () async {
    final adapter = _StubAdapter(
      (_) async => _json(<String, dynamic>{'url': 'https://portal.test/p/1'}),
    );
    final api = BillingApi(dio: _dio(adapter));

    final url = await api.createPortalSession(baseUrl: _baseUrl);
    expect(url, 'https://portal.test/p/1');
    expect(adapter.lastOptions!.uri.toString(),
        'http://example.test/api/billing/portal');
  });

  test('createPortalSession surfaces 409 (never subscribed) as typed exception',
      () async {
    final adapter = _StubAdapter(
      (_) async => _json(<String, dynamic>{'detail': 'subscribe first'},
          status: 409),
    );
    final api = BillingApi(dio: _dio(adapter));

    expect(
      () => api.createPortalSession(baseUrl: _baseUrl),
      throwsA(isA<BillingApiException>()
          .having((e) => e.statusCode, 'statusCode', 409)),
    );
  });

  test('a 2xx without a url field is a 502 typed exception', () async {
    final adapter = _StubAdapter((_) async => _json(const <String, dynamic>{}));
    final api = BillingApi(dio: _dio(adapter));

    expect(
      () => api.createPortalSession(baseUrl: _baseUrl),
      throwsA(isA<BillingApiException>()
          .having((e) => e.statusCode, 'statusCode', 502)),
    );
  });
}
