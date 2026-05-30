// Tests for [GitLabOAuthService] (onboarding GitLab sign-in, PRD §1.2
// row 2 / T-11).
//
// The pure URL builder ([GitLabOAuthService.buildLoginUrl]) and the
// end-to-end [GitLabOAuthService.signIn] wiring are exercised here. For
// the signIn paths that go through `FlutterWebAuth2.authenticate` we
// install a fake [FlutterWebAuth2Platform] via the platform interface's
// [MockPlatformInterfaceMixin] escape hatch — the same pattern used by
// `gitlab_link_service_test.dart` — so the dance can resolve / throw /
// hang without touching a real browser.
//
// T-11 focus: a server that authorises on gitlab.com but never 302s back
// to `oh://auth/callback` must NOT hang forever. The injected
// `authTimeout` fires `.timeout(...)` and maps the hang onto a retryable
// [GitHubOAuthOutcomeKind.ioError] outcome.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:flutter_web_auth_2_platform_interface/flutter_web_auth_2_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'package:pockethands/core/auth/github_oauth_service.dart';
import 'package:pockethands/core/auth/gitlab_oauth_service.dart';

/// Fake platform that pins the result of `FlutterWebAuth2.authenticate`
/// — a canned callback URL, a thrown exception, or a never-completing
/// future (`hang: true`) to exercise the `.timeout(...)` path.
class _FakeFlutterWebAuth2Platform extends FlutterWebAuth2Platform
    with MockPlatformInterfaceMixin {
  _FakeFlutterWebAuth2Platform({this.result, this.error, this.hang = false})
      : assert(
          hang || ((result == null) != (error == null)),
          'Provide exactly one of result/error (or set hang: true)',
        );

  final String? result;
  final Object? error;

  /// When true, returns a future that never completes — simulates a
  /// server that never redirects the deeplink back (PRD T-11). A bare
  /// [Completer] (no Timer) means no pending-timer leak survives the test.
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
  // `FlutterWebAuth2.authenticate` touches `WidgetsBinding.instance` the
  // moment it's called, so the test binding must exist before any signIn
  // test runs.
  TestWidgetsFlutterBinding.ensureInitialized();

  FlutterWebAuth2Platform? saved;
  setUp(() {
    saved = FlutterWebAuth2Platform.instance;
  });
  tearDown(() {
    if (saved != null) {
      FlutterWebAuth2Platform.instance = saved!;
    }
  });

  group('GitLabOAuthService.buildLoginUrl', () {
    test('targets /auth/gitlab/login with the encoded callback redirect', () {
      final url =
          GitLabOAuthService.buildLoginUrl('https://oh.jeltechsolutions.com');
      final parsed = Uri.parse(url);
      expect(parsed.scheme, 'https');
      expect(parsed.host, 'oh.jeltechsolutions.com');
      expect(parsed.path, '/auth/gitlab/login');
      // buildLoginUrl sends the client=app marker variant so the server's
      // OAuth-success callback 302s straight to oh://auth/callback for the
      // in-app Custom Tab session (see github_oauth_service.dart, commit
      // 63215e6). The redirect we *send* therefore carries ?client=app.
      expect(parsed.queryParameters['redirect'], kOAuthCallbackUrlAppClient);
    });

    test('strips a trailing slash from the server base URL', () {
      final url =
          GitLabOAuthService.buildLoginUrl('https://oh.jeltechsolutions.com/');
      expect(url, contains('https://oh.jeltechsolutions.com/auth/gitlab/login'));
      expect(url, isNot(contains('//auth/gitlab/login')));
    });
  });

  group('GitLabOAuthService.signIn end-to-end with fake platform', () {
    test('success callback → GitHubOAuthOutcomeKind.success with jwt', () async {
      final fake = _FakeFlutterWebAuth2Platform(
        result: 'oh://auth/callback?token=jwt.alpha.beta',
      );
      FlutterWebAuth2Platform.instance = fake;

      const svc = GitLabOAuthService();
      final outcome =
          await svc.signIn(serverBaseUrl: 'https://oh.jeltechsolutions.com');

      expect(outcome.kind, GitHubOAuthOutcomeKind.success);
      expect(outcome.jwt, 'jwt.alpha.beta');
      expect(fake.authenticateCalls, 1);
      expect(fake.lastCallbackUrlScheme, 'oh');
      expect(fake.lastUrl, contains('/auth/gitlab/login'));
    });

    test('user-cancellation (PlatformException CANCELED) → cancelled',
        () async {
      final fake = _FakeFlutterWebAuth2Platform(
        error: PlatformException(
          code: 'CANCELED',
          message: 'User canceled login flow',
        ),
      );
      FlutterWebAuth2Platform.instance = fake;

      const svc = GitLabOAuthService();
      final outcome =
          await svc.signIn(serverBaseUrl: 'https://oh.jeltechsolutions.com');

      expect(outcome.kind, GitHubOAuthOutcomeKind.cancelled);
    });

    test('server never redirects back → ioError (timeout) (T-11)', () async {
      // PRD T-11: GitLab authorises but the server never 302s back to
      // oh://auth/callback. The injected tiny authTimeout fires the
      // `.timeout(...)` path so the hang becomes a retryable error.
      final fake = _FakeFlutterWebAuth2Platform(hang: true);
      FlutterWebAuth2Platform.instance = fake;

      const svc = GitLabOAuthService(
        authTimeout: Duration(milliseconds: 20),
      );
      final outcome =
          await svc.signIn(serverBaseUrl: 'https://oh.jeltechsolutions.com');

      expect(outcome.kind, GitHubOAuthOutcomeKind.ioError);
      expect(outcome.message, contains('timed out'));
      expect(fake.authenticateCalls, 1);
    });
  });
}
