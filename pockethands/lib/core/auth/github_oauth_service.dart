// GitHub OAuth handoff used by onboarding wizard step 3 (PRD §7.8).
//
// The actual OAuth dance happens on the server: the app opens
// `<baseUrl>/auth/github/login?redirect=oh://auth/callback` inside an
// `ASWebAuthenticationSession` (iOS) / Custom Tab (Android) via
// `flutter_web_auth_2`. The user authorizes on github.com; the OpenHands
// server callback mints a JWT and 302s to `oh://auth/callback?token=<jwt>`
// (or `?error=<code>&login=<handle>` if the GitHub login is not on the
// `OPENHANDS_ALLOWED_GITHUB_LOGINS` allow-list). `flutter_web_auth_2`
// captures the deep link and returns it to us as a `String`.
//
// Post OAuth-hardening (PRD §1.3 Fix C), the hardened server ALSO appends
// `&refresh=<rt>` to the success redirect so the app can silently refresh
// the access JWT in the background. We parse it here when present; older
// servers omit it and the app degrades gracefully to 30-day re-login.
//
// We only parse the result here. Persistence (`flutter_secure_storage`
// keyed by `account.<github_user_id>`) is the next tracker task — for
// now we hand the parsed JWT back to the caller, which keeps it
// in-memory.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';

/// Deep-link scheme registered in `ios/Runner/Info.plist`
/// (CFBundleURLSchemes) and `android/app/src/main/AndroidManifest.xml`
/// (intent-filter on `com.linusu.flutter_web_auth_2.CallbackActivity`).
/// Matches PRD §3.6 and §7.8.
const kOAuthCallbackScheme = 'oh';
// The bare deeplink the app listens for. flutter_web_auth_2 matches on the
// SCHEME (oh) only, so query params on the redirect are preserved.
const kOAuthCallbackUrl = 'oh://auth/callback';

// The redirect we send to /auth/<provider>/login. The client=app marker
// tells the server this is the in-app flutter_web_auth_2 Custom Tab session,
// so its OAuth-success callback 302s straight to oh://auth/callback (which
// the Custom Tab reliably intercepts + auto-closes) instead of rendering the
// 200 HTML interstitial (whose JS-driven oh:// navigation the Custom Tab does
// NOT reliably catch, parking the user on the success page -- re-opened
// deeplink bug, 2026-05-30). Plain browsers omit it and still get the
// interstitial.
const kOAuthCallbackUrlAppClient = 'oh://auth/callback?client=app';

/// Outcome categories surfaced by step 3 of the onboarding wizard.
enum GitHubOAuthOutcomeKind {
  /// Server minted a valid-looking JWT and returned it via the deep link.
  success,

  /// User dismissed the `flutter_web_auth_2` session before completing.
  cancelled,

  /// Callback URL carried `error=not_allowed` — login wasn't on the
  /// `OPENHANDS_ALLOWED_GITHUB_LOGINS` allow-list (PRD §3.6).
  notAllowed,

  /// Callback URL carried a different `error` code we don't specialize on.
  serverError,

  /// Network / platform failure starting or completing the web-auth session.
  ioError,
}

@immutable
class GitHubOAuthOutcome {
  const GitHubOAuthOutcome({
    required this.kind,
    this.jwt,
    this.refreshToken,
    this.githubLogin,
    this.message,
  });

  final GitHubOAuthOutcomeKind kind;

  /// Raw JWT string from `?token=...`. Only set when [kind] == success.
  /// We do NOT decode / verify the signature here — the auth interceptor
  /// (later tracker task) will do that against the server.
  final String? jwt;

  /// Server-minted refresh token from `?refresh=...` (PRD §1.3 Fix C).
  /// `null` when the server is an older build that doesn't issue refresh
  /// tokens — the app then degrades to the legacy 30-day re-login flow.
  /// Only ever set when [kind] == success and a non-empty `refresh` query
  /// param was present.
  final String? refreshToken;

  /// GitHub handle parsed out of `?login=...` (only present on
  /// `notAllowed` outcomes, per the server's 403 error body).
  final String? githubLogin;

  /// Human-readable description for `serverError` / `ioError` outcomes.
  final String? message;
}

class GitHubOAuthService {
  const GitHubOAuthService();

  /// Kicks off the OAuth flow against [serverBaseUrl] (e.g.
  /// `https://oh.jeltechsolutions.com`) and resolves to the parsed
  /// outcome. Never throws — every failure mode is mapped onto a
  /// [GitHubOAuthOutcome] for the UI layer.
  Future<GitHubOAuthOutcome> signIn({required String serverBaseUrl}) async {
    final loginUrl = buildLoginUrl(serverBaseUrl);
    final String resultUrl;
    try {
      resultUrl = await FlutterWebAuth2.authenticate(
        url: loginUrl,
        callbackUrlScheme: kOAuthCallbackScheme,
      );
    } on Exception catch (e) {
      // `flutter_web_auth_2` throws `PlatformException` with
      // `CANCELED` when the user dismisses the session. We treat any
      // exception whose message mentions "cancel" as cancellation;
      // everything else is an io error.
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
    return parseCallback(resultUrl);
  }

  /// Builds the server-side OAuth entry-point URL.
  ///
  /// Exposed at library level so unit tests can pin the encoded redirect
  /// query parameter without spinning up `flutter_web_auth_2`.
  static String buildLoginUrl(String serverBaseUrl) {
    final base = serverBaseUrl.endsWith('/')
        ? serverBaseUrl.substring(0, serverBaseUrl.length - 1)
        : serverBaseUrl;
    final encodedRedirect =
        Uri.encodeQueryComponent(kOAuthCallbackUrlAppClient);
    return '$base/auth/github/login?redirect=$encodedRedirect';
  }

  /// Visible for testing — pure callback-URL parser.
  static GitHubOAuthOutcome parseCallback(String resultUrl) {
    final uri = Uri.tryParse(resultUrl);
    if (uri == null) {
      return const GitHubOAuthOutcome(
        kind: GitHubOAuthOutcomeKind.ioError,
        message: 'Server returned an unparseable callback URL.',
      );
    }
    final token = uri.queryParameters['token'];
    final refresh = uri.queryParameters['refresh'];
    final error = uri.queryParameters['error'];
    final login = uri.queryParameters['login'];
    if (token != null && token.isNotEmpty) {
      return GitHubOAuthOutcome(
        kind: GitHubOAuthOutcomeKind.success,
        jwt: token,
        refreshToken: refresh != null && refresh.isNotEmpty ? refresh : null,
        githubLogin: login,
      );
    }
    if (error == 'not_allowed') {
      return GitHubOAuthOutcome(
        kind: GitHubOAuthOutcomeKind.notAllowed,
        githubLogin: login,
      );
    }
    if (error != null && error.isNotEmpty) {
      return GitHubOAuthOutcome(
        kind: GitHubOAuthOutcomeKind.serverError,
        message: error,
      );
    }
    return const GitHubOAuthOutcome(
      kind: GitHubOAuthOutcomeKind.serverError,
      message: 'Server did not return a token or an error code.',
    );
  }
}

final githubOAuthServiceProvider =
    Provider<GitHubOAuthService>((ref) => const GitHubOAuthService());
