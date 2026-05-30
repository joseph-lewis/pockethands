// GitLab OAuth sign-in handoff used by onboarding wizard step 2
// (PRD "Login With Either" §1.2 row 2 / AC-F2).
//
// Mirror of [GitHubOAuthService] (core/auth/github_oauth_service.dart):
// the OAuth dance happens on the server. The app opens
// `<baseUrl>/auth/gitlab/login?redirect=oh://auth/callback` inside a
// `flutter_web_auth_2` session; the user authorizes on gitlab.com; the
// OpenHands server callback runs the canonical alias-aware sign-in path,
// mints a JWT (whose `sub` is the CANONICAL user id) and 302s to
// `oh://auth/callback?token=<jwt>` (or `?provider=gitlab&error=<code>`
// on a failure path). `flutter_web_auth_2` captures the deep link and
// hands it back as a `String`.
//
// This is a SIGN-IN flow (a primary identity), distinct from
// [GitlabLinkService] (settings/linked_providers/gitlab_link_service.dart)
// which is an account-LINK flow — they differ only in the server path
// (`/auth/gitlab/login` vs `/auth/gitlab/link/start`) and the callback
// host (`oh://auth/callback` vs `oh://auth/linked`), so the two never
// collide on the `FlutterWebAuth2` callback dispatcher.
//
// The server's GitLab login callback returns the IDENTICAL query shape
// as the GitHub login callback (`?token=&refresh=&login=&error=`) — the
// JWT is minted by the same `_mint_jwt` signer so the token is
// byte-identical in shape. We therefore reuse [GitHubOAuthOutcome] and
// [GitHubOAuthService.parseCallback] verbatim rather than duplicating the
// provider-agnostic outcome union. (The GitLab login path has no
// allow-list, so the `notAllowed` outcome never fires for GitLab; the
// controller's switch still handles it for exhaustiveness.)

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';

import 'github_oauth_service.dart';

/// Ceiling on how long [GitLabOAuthService.signIn] waits for the OAuth
/// dance to redirect back to `oh://auth/callback` before giving up
/// (PRD T-11). A server that authorises on gitlab.com but never 302s the
/// deeplink would otherwise leave `FlutterWebAuth2.authenticate` spinning
/// forever; the timeout converts that into a retryable, user-visible
/// error instead of a frozen browser.
const Duration kGitlabSignInAuthTimeout = Duration(seconds: 120);

class GitLabOAuthService {
  const GitLabOAuthService({this.authTimeout = kGitlabSignInAuthTimeout});

  /// Maximum time to wait for the OAuth dance to redirect back before
  /// converting the hang into an [GitHubOAuthOutcomeKind.ioError] outcome
  /// (PRD T-11). Defaults to [kGitlabSignInAuthTimeout]; overridable so
  /// tests can pin a tiny value without a real wall-clock wait.
  final Duration authTimeout;

  /// Kicks off the GitLab sign-in flow against [serverBaseUrl] (e.g.
  /// `https://oh.jeltechsolutions.com`) and resolves to the parsed
  /// outcome. Never throws — every failure mode is mapped onto a
  /// [GitHubOAuthOutcome] for the UI layer, exactly as
  /// [GitHubOAuthService.signIn] does for GitHub.
  Future<GitHubOAuthOutcome> signIn({required String serverBaseUrl}) async {
    final loginUrl = buildLoginUrl(serverBaseUrl);
    final String resultUrl;
    try {
      resultUrl = await FlutterWebAuth2.authenticate(
        url: loginUrl,
        callbackUrlScheme: kOAuthCallbackScheme,
      ).timeout(authTimeout);
    } on TimeoutException {
      // PRD T-11: the GitLab callback never redirected back to
      // oh://auth/callback, so the in-app browser would hang forever.
      // Surface a retryable error instead. (Listed before `on Exception`
      // because TimeoutException implements Exception.)
      return const GitHubOAuthOutcome(
        kind: GitHubOAuthOutcomeKind.ioError,
        message: 'GitLab sign-in timed out — please try again.',
      );
    } on Exception catch (e) {
      // `flutter_web_auth_2` throws `PlatformException` with `CANCELED`
      // when the user dismisses the session. Mirror the GitHub-flow
      // heuristic: any exception whose message mentions "cancel" is
      // user-cancellation; everything else is an io error.
      final s = e.toString().toLowerCase();
      if (s.contains('cancel')) {
        return const GitHubOAuthOutcome(
          kind: GitHubOAuthOutcomeKind.cancelled,
        );
      }
      return GitHubOAuthOutcome(
        kind: GitHubOAuthOutcomeKind.ioError,
        message: e.toString(),
      );
    }
    return GitHubOAuthService.parseCallback(resultUrl);
  }

  /// Builds the server-side GitLab OAuth entry-point URL.
  ///
  /// Exposed at library level so unit tests can pin the encoded redirect
  /// query parameter without spinning up `flutter_web_auth_2`. Differs
  /// from [GitHubOAuthService.buildLoginUrl] only in the `/auth/gitlab/`
  /// path segment.
  static String buildLoginUrl(String serverBaseUrl) {
    final base = serverBaseUrl.endsWith('/')
        ? serverBaseUrl.substring(0, serverBaseUrl.length - 1)
        : serverBaseUrl;
    final encodedRedirect =
        Uri.encodeQueryComponent(kOAuthCallbackUrlAppClient);
    return '$base/auth/gitlab/login?redirect=$encodedRedirect';
  }
}

final gitlabOAuthServiceProvider =
    Provider<GitLabOAuthService>((ref) => const GitLabOAuthService());
