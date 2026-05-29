// Tests for [GitlabLinkService] (Settings → Linked Providers, PRD §1.2,
// §2.2, T-GL-F12).
//
// Acceptance criteria for T-GL-F12 are exactly three flows:
//
//   1. `ok` callback URL parses correctly.
//   2. `failed&reason=token_exchange` parses correctly.
//   3. Cancelled flow (user closes browser) surfaces as
//      `LinkResult.failed('cancelled')`.
//
// Strategy:
//
//   * The pure parser (`GitlabLinkService.parseCallback`) and the
//     pure URL builder (`GitlabLinkService.buildLinkStartUrl`) are
//     exercised directly — no platform plumbing required, and this is
//     the most honest coverage of the production code path the deep
//     link actually goes through.
//
//   * For the cancellation case (and the happy-path end-to-end wiring)
//     we install a fake [FlutterWebAuth2Platform] via the platform
//     interface's [MockPlatformInterfaceMixin] escape hatch — that
//     lets `FlutterWebAuth2.authenticate` resolve / throw without
//     touching a real browser, while still running every line of
//     [GitlabLinkService.link] (URL build → platform call → callback
//     parse / exception classification). Mirrors the mocking pattern
//     used elsewhere in the Flutter plugin ecosystem (see
//     `plugin_platform_interface` docs).

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:flutter_web_auth_2_platform_interface/flutter_web_auth_2_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:pockethands/features/settings/linked_providers/gitlab_link_service.dart';

/// Fake platform implementation that lets each test pin the result of
/// `FlutterWebAuth2.authenticate` — either a canned callback URL
/// (success / server-failure paths) or a thrown exception
/// (cancellation / io error paths).
///
/// Uses [MockPlatformInterfaceMixin] so the [PlatformInterface.verify]
/// token check is bypassed in tests (the production token is private).
class _FakeFlutterWebAuth2Platform extends FlutterWebAuth2Platform
    with MockPlatformInterfaceMixin {
  _FakeFlutterWebAuth2Platform({this.result, this.error, this.hang = false})
      : assert(
          hang || ((result == null) != (error == null)),
          'Provide exactly one of result/error (or set hang: true)',
        );

  /// Canned callback URL to return from `authenticate(...)`.
  final String? result;

  /// Exception to throw from `authenticate(...)`. Most commonly a
  /// [PlatformException] mimicking the real plugin's CANCELED throw.
  final Object? error;

  /// When true, `authenticate(...)` returns a future that never
  /// completes — simulating a server that authorises on gitlab.com but
  /// never 302s the deeplink back (PRD T-11). Lets the `.timeout(...)`
  /// path fire deterministically. Uses a bare [Completer] (no Timer) so
  /// no pending-timer leaks survive the test.
  final bool hang;

  String? lastUrl;
  String? lastCallbackUrlScheme;
  int authenticateCalls = 0;

  @override
  Future<String> authenticate({
    required String url,
    required String callbackUrlScheme,
    required Map<String, dynamic> options,
  }) async {
    authenticateCalls++;
    lastUrl = url;
    lastCallbackUrlScheme = callbackUrlScheme;
    if (hang) {
      return Completer<String>().future; // never completes
    }
    if (error != null) {
      throw error!;
    }
    return result!;
  }

  @override
  Future<dynamic> clearAllDanglingCalls() async {}
}

void main() {
  // `FlutterWebAuth2.authenticate` touches `WidgetsBinding.instance`
  // (to install a lifecycle observer) the moment it's called, so the
  // test binding must be initialized before any test that goes through
  // `GitlabLinkService.link(...)`. Pure-parser tests don't need this
  // but it's cheap to do once up front.
  TestWidgetsFlutterBinding.ensureInitialized();

  // Each test installs its own fake platform; reset between tests to
  // avoid bleed-through.
  FlutterWebAuth2Platform? saved;
  setUp(() {
    saved = FlutterWebAuth2Platform.instance;
  });
  tearDown(() {
    if (saved != null) {
      FlutterWebAuth2Platform.instance = saved!;
    }
  });

  group('GitlabLinkService.parseCallback (T-GL-F12 pure parser)', () {
    test('ok callback URL parses with username', () {
      const url = 'oh://auth/linked?provider=gitlab&link=ok&username=jlewis-gl';
      final result = GitlabLinkService.parseCallback(url);
      expect(result, isA<LinkResultOk>());
      expect((result as LinkResultOk).username, 'jlewis-gl');
    });

    test('ok callback URL with missing username yields empty string', () {
      const url = 'oh://auth/linked?provider=gitlab&link=ok';
      final result = GitlabLinkService.parseCallback(url);
      expect(result, isA<LinkResultOk>());
      expect((result as LinkResultOk).username, '');
    });

    test('failed&reason=token_exchange parses to '
        'LinkResult.failed(reasonTokenExchange)', () {
      const url =
          'oh://auth/linked?provider=gitlab&link=failed&reason=token_exchange';
      final result = GitlabLinkService.parseCallback(url);
      expect(result, isA<LinkResultFailed>());
      expect((result as LinkResultFailed).reason, 'token_exchange');
      expect(result.reason, LinkResult.reasonTokenExchange);
    });

    test('failed&reason=userinfo passes through unchanged', () {
      const url =
          'oh://auth/linked?provider=gitlab&link=failed&reason=userinfo';
      final result = GitlabLinkService.parseCallback(url);
      expect((result as LinkResultFailed).reason, LinkResult.reasonUserinfo);
    });

    test('failed without a reason → malformed_callback', () {
      const url = 'oh://auth/linked?provider=gitlab&link=failed';
      final result = GitlabLinkService.parseCallback(url);
      expect(
        (result as LinkResultFailed).reason,
        LinkResult.reasonMalformedCallback,
      );
    });

    test('missing link= query → malformed_callback', () {
      const url = 'oh://auth/linked?provider=gitlab';
      final result = GitlabLinkService.parseCallback(url);
      expect(
        (result as LinkResultFailed).reason,
        LinkResult.reasonMalformedCallback,
      );
    });

    test('unknown link state value → unknown_link_state', () {
      const url = 'oh://auth/linked?provider=gitlab&link=pending';
      final result = GitlabLinkService.parseCallback(url);
      expect(
        (result as LinkResultFailed).reason,
        LinkResult.reasonUnknownLinkState,
      );
    });

    test('unparseable URL → malformed_callback', () {
      // A URI parser will accept most strings; force the failure by
      // passing something with invalid percent-encoding.
      const url = 'http://%XX-bad-encoding';
      final result = GitlabLinkService.parseCallback(url);
      expect(
        (result as LinkResultFailed).reason,
        LinkResult.reasonMalformedCallback,
      );
    });

    test('conflict callback parses conflict_id + orphan_chats (T-LE-F6)', () {
      const url = 'oh://auth/linked?provider=gitlab&link=conflict'
          '&conflict_id=gitlab:7891011&orphan_chats=3';
      final result = GitlabLinkService.parseCallback(url);
      expect(result, isA<LinkResultConflict>());
      final conflict = result as LinkResultConflict;
      expect(conflict.conflictId, 'gitlab:7891011');
      expect(conflict.orphanChats, 3);
    });

    test('conflict callback with missing orphan_chats → null chat count', () {
      const url = 'oh://auth/linked?provider=gitlab&link=conflict'
          '&conflict_id=gitlab:7891011';
      final result = GitlabLinkService.parseCallback(url);
      expect(result, isA<LinkResultConflict>());
      expect((result as LinkResultConflict).orphanChats, isNull);
    });

    test('conflict callback without conflict_id → malformed_callback', () {
      const url = 'oh://auth/linked?provider=gitlab&link=conflict';
      final result = GitlabLinkService.parseCallback(url);
      expect(
        (result as LinkResultFailed).reason,
        LinkResult.reasonMalformedCallback,
      );
    });
  });

  group('GitlabLinkService.buildLinkStartUrl (T-GL-F12 URL builder)', () {
    test('URL-encodes redirect and JWT, keeps the path canonical', () {
      final url = GitlabLinkService.buildLinkStartUrl(
        serverBaseUrl: 'https://oh.jeltechsolutions.com',
        jwt: 'jwt.alpha.beta',
      );
      final parsed = Uri.parse(url);
      expect(parsed.scheme, 'https');
      expect(parsed.host, 'oh.jeltechsolutions.com');
      expect(parsed.path, '/auth/gitlab/link/start');
      expect(parsed.queryParameters['redirect'], 'oh://auth/linked');
      expect(parsed.queryParameters['jwt'], 'jwt.alpha.beta');
    });

    test('strips a trailing slash from the server base URL', () {
      final url = GitlabLinkService.buildLinkStartUrl(
        serverBaseUrl: 'https://oh.jeltechsolutions.com/',
        jwt: 'tok',
      );
      // No double-slash before the path.
      expect(url, contains('https://oh.jeltechsolutions.com/auth/gitlab/'));
      expect(url, isNot(contains('//auth/gitlab/')));
    });

    test('survives a JWT that contains URL-special characters', () {
      const jwtWithSpecials = 'a.b=/+c.d/e=f';
      final url = GitlabLinkService.buildLinkStartUrl(
        serverBaseUrl: 'https://example.test',
        jwt: jwtWithSpecials,
      );
      final parsed = Uri.parse(url);
      // The Uri parser must round-trip the JWT verbatim — proves the
      // encoding survived a real server's query-string parse.
      expect(parsed.queryParameters['jwt'], jwtWithSpecials);
    });
  });

  group('GitlabLinkService.link end-to-end with fake platform (T-GL-F12)',
      () {
    test('ok callback URL → LinkResult.ok(username)', () async {
      final fake = _FakeFlutterWebAuth2Platform(
        result: 'oh://auth/linked?provider=gitlab&link=ok&username=jlewis-gl',
      );
      FlutterWebAuth2Platform.instance = fake;

      final svc = const GitlabLinkService();
      final result = await svc.link(
        serverBaseUrl: 'https://oh.jeltechsolutions.com',
        jwt: 'jwt.alpha.beta',
      );

      expect(result, isA<LinkResultOk>());
      expect((result as LinkResultOk).username, 'jlewis-gl');

      // Wiring check: the platform was asked to open the canonical
      // link-start URL with the OAuth scheme our deep-link handler
      // registers for.
      expect(fake.authenticateCalls, 1);
      expect(fake.lastCallbackUrlScheme, 'oh');
      expect(fake.lastUrl, contains('/auth/gitlab/link/start'));
      expect(fake.lastUrl, contains('jwt=jwt.alpha.beta'));
    });

    test('server-side failed&reason=token_exchange → '
        'LinkResult.failed(token_exchange)', () async {
      final fake = _FakeFlutterWebAuth2Platform(
        result:
            'oh://auth/linked?provider=gitlab&link=failed&reason=token_exchange',
      );
      FlutterWebAuth2Platform.instance = fake;

      final svc = const GitlabLinkService();
      final result = await svc.link(
        serverBaseUrl: 'https://oh.jeltechsolutions.com',
        jwt: 'jwt.alpha.beta',
      );

      expect(result, isA<LinkResultFailed>());
      expect((result as LinkResultFailed).reason, 'token_exchange');
      expect(result.reason, LinkResult.reasonTokenExchange);
    });

    test('user-cancellation (PlatformException CANCELED) → '
        'LinkResult.failed(cancelled) — T-GL-F12 acceptance', () async {
      // The real plugin throws this exact shape when the user dismisses
      // the in-app browser; see flutter_web_auth_2 platform impls.
      final fake = _FakeFlutterWebAuth2Platform(
        error: PlatformException(
          code: 'CANCELED',
          message: 'User canceled login flow',
        ),
      );
      FlutterWebAuth2Platform.instance = fake;

      final svc = const GitlabLinkService();
      final result = await svc.link(
        serverBaseUrl: 'https://oh.jeltechsolutions.com',
        jwt: 'jwt.alpha.beta',
      );

      expect(result, isA<LinkResultFailed>());
      expect((result as LinkResultFailed).reason, 'cancelled');
      expect(result.reason, LinkResult.reasonCancelled);
      expect(fake.authenticateCalls, 1);
    });

    test('non-cancellation platform error → LinkResult.failed(io_error)',
        () async {
      final fake = _FakeFlutterWebAuth2Platform(
        error: PlatformException(
          code: 'NO_CUSTOM_TABS',
          message: 'No browser available to handle intent',
        ),
      );
      FlutterWebAuth2Platform.instance = fake;

      final svc = const GitlabLinkService();
      final result = await svc.link(
        serverBaseUrl: 'https://oh.jeltechsolutions.com',
        jwt: 'jwt.alpha.beta',
      );

      expect((result as LinkResultFailed).reason, LinkResult.reasonIoError);
    });

    test('server never redirects back → LinkResult.failed(timeout) (T-11)',
        () async {
      // PRD T-11: GitLab authorises on gitlab.com but the server never
      // 302s back to oh://auth/linked. Without the timeout the in-app
      // browser spins forever; with it, the hang becomes a retryable
      // failure. A bare Completer (no Timer) hangs the authenticate call
      // and a tiny injected authTimeout fires the `.timeout(...)` path.
      final fake = _FakeFlutterWebAuth2Platform(hang: true);
      FlutterWebAuth2Platform.instance = fake;

      const svc = GitlabLinkService(
        authTimeout: Duration(milliseconds: 20),
      );
      final result = await svc.link(
        serverBaseUrl: 'https://oh.jeltechsolutions.com',
        jwt: 'jwt.alpha.beta',
      );

      expect(result, isA<LinkResultFailed>());
      expect((result as LinkResultFailed).reason, LinkResult.reasonTimeout);
      expect(fake.authenticateCalls, 1);
    });
  });
}
