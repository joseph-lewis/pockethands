// GitLab account-linking handoff for the Settings → Linked Providers
// screen (PRD §1.2, §2.2, T-GL-F3).
//
// This is a *link* flow, NOT a sign-in flow — the user is already
// signed in via GitHub OAuth and the existing GitHub-minted JWT is
// the proof of identity. The Flutter side just opens
// `<server>/auth/gitlab/link/start?redirect=oh://auth/linked&jwt=<JWT>`
// inside `flutter_web_auth_2`; the server validates the JWT, mints a
// signed state cookie, 302s to gitlab.com, and (after the user
// authorises on gitlab.com) the server's `/auth/gitlab/link/callback`
// writes the GitLab access token into the existing
// `~/.openhands/users/github:<id>/provider_tokens.json` under a
// `gitlab` key, then 302s back to the deep-link callback URL with
// `?provider=gitlab&link=ok&username=<u>` (or
// `?link=failed&reason=<short>` on any failure path — see PRD §2.2
// step 9 and §1.5).
//
// We reuse `kOAuthCallbackScheme = 'oh'` from
// `github_oauth_service.dart` so the existing iOS/Android deep-link
// plumbing carries this flow unchanged, but the host/path is
// distinct (`oh://auth/linked` vs the sign-in flow's
// `oh://auth/callback`) so the two flows never collide.
//
// The JWT is passed as a **query parameter** rather than an
// `Authorization: Bearer` header because the browser-redirect dance
// can't carry headers. Per PRD §1.2 / §5 rule 11 the server accepts
// `?jwt=` ONLY on `/auth/gitlab/link/start` — no other endpoint —
// and the value is consumed once before the 302 to GitLab. We do
// NOT log the JWT.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';

import '../../../core/auth/github_oauth_service.dart' show kOAuthCallbackScheme;

/// Deep-link the OpenHands server 302s back to once the GitLab OAuth
/// dance finishes (success or failure). Distinct from the sign-in
/// flow's `oh://auth/callback` so the two flows never collide on the
/// `FlutterWebAuth2` callback dispatcher. Matches the URL recorded in
/// the server's `gitlab_oauth.py` happy-path test (T-GL-S16).
const kGitlabLinkCallbackUrl = 'oh://auth/linked';

/// Ceiling on how long [GitlabLinkService.link] waits for the OAuth
/// dance to redirect back to [kGitlabLinkCallbackUrl] before giving up
/// (PRD T-11). Without this, a server that authorises on gitlab.com but
/// never 302s the deeplink leaves `FlutterWebAuth2.authenticate` spinning
/// forever — the exact "hangs after Authorize" symptom. The timeout turns
/// that infinite hang into a retryable [LinkResult.failed] the UI can
/// surface and let the user try again.
const Duration kGitlabLinkAuthTimeout = Duration(seconds: 120);

/// Outcome of a GitLab link attempt. Discriminated union: callers
/// match on the runtime type (or use `switch` patterns under Dart 3)
/// to read the type-narrowed fields. PRD §2.2 step 9 defines the two
/// shapes; the v1 server only emits the strings `ok` and `failed`,
/// but the client tolerates anything else (mapped to
/// `failed(reason: 'unknown_link_state')`) so a future server build
/// never crashes the app.
@immutable
sealed class LinkResult {
  const LinkResult();

  /// GitLab linked successfully. [username] is the GitLab handle as
  /// reported by `GET https://gitlab.com/api/v4/user` and 302'd back
  /// in `?username=<u>`. May be empty if the server omitted the
  /// username for any reason; callers should treat empty as "linked,
  /// but display name unknown" rather than failing.
  const factory LinkResult.ok(String username) = LinkResultOk;

  /// GitLab link failed. [reason] is a short machine-readable code
  /// the UI can switch on (`token_exchange`, `userinfo`, `network`,
  /// `cancelled`, `state_mismatch`, etc.). The known reasons emitted
  /// by the server today are listed in
  /// [LinkResult.reasonTokenExchange] etc. — but unknown codes are
  /// passed through unchanged so the UI can surface them.
  const factory LinkResult.failed(String reason) = LinkResultFailed;

  /// The GitLab id being linked ALREADY owns its own PocketHands
  /// account (an "orphan" from a prior independent sign-up — PRD §0
  /// Scenario C). The server wrote NOTHING and 302'd back with
  /// `?link=conflict&conflict_id=<provider:id>&orphan_chats=<n>`. The
  /// UI shows the merge dialog (AC-F5, T-LE-F6) which resolves the
  /// conflict via `POST /merge`. [conflictId] is the orphan's
  /// `<provider>:<numeric-id>` identity (sent verbatim as the merge
  /// body's `orphan_provider_id`); [orphanChats] is the orphan's chat
  /// count for the explanatory copy (null when the server omitted it).
  const factory LinkResult.conflict(String conflictId, int? orphanChats) =
      LinkResultConflict;

  // ─── Reason code constants (machine-readable strings) ───────────
  //
  // These mirror the server's emissions in PRD §2.2 / §1.5. Kept as
  // String constants (not an enum) so the UI can survive a future
  // server build that adds a new reason without a schema bump.

  /// `?link=failed&reason=token_exchange` — GitLab's `/oauth/token`
  /// returned non-2xx. Most often a misconfigured `redirect_uri`.
  static const String reasonTokenExchange = 'token_exchange';

  /// `?link=failed&reason=userinfo` — the `/api/v4/user` call failed.
  /// Usually a stale/revoked access token.
  static const String reasonUserinfo = 'userinfo';

  /// `?link=failed&reason=network` — `httpx.AsyncClient` raised at
  /// the transport layer (timeout, DNS, connection reset).
  static const String reasonNetwork = 'network';

  /// `?link=failed&reason=state_mismatch` — state cookie HMAC failed
  /// or the cookie didn't match the `state` query param.
  static const String reasonStateMismatch = 'state_mismatch';

  /// `?link=failed&reason=state_expired` — state cookie 10-minute
  /// TTL elapsed before GitLab redirected back.
  static const String reasonStateExpired = 'state_expired';

  /// User dismissed the `flutter_web_auth_2` session — `cancelled`
  /// never appears on the wire (the server never sees the dismiss),
  /// it's synthesised client-side from the `PlatformException` the
  /// plugin throws.
  static const String reasonCancelled = 'cancelled';

  /// `flutter_web_auth_2` threw a non-cancellation platform / IO
  /// error before the redirect dance could complete.
  static const String reasonIoError = 'io_error';

  /// The server 302'd back to `oh://auth/linked` but the URL didn't
  /// carry a parseable `?link=ok|failed` query — protect against a
  /// future server build whose query shape drifts.
  static const String reasonMalformedCallback = 'malformed_callback';

  /// The server 302'd with a `link=` value other than `ok` or
  /// `failed`. Distinct from [reasonMalformedCallback] so the UI can
  /// log it for a future PRD revision.
  static const String reasonUnknownLinkState = 'unknown_link_state';

  /// The OAuth dance never redirected back to [kGitlabLinkCallbackUrl]
  /// within [kGitlabLinkAuthTimeout] (PRD T-11). Synthesised client-side
  /// when the in-app browser would otherwise spin forever after Authorize
  /// — surfaced as a retryable error rather than a frozen session.
  static const String reasonTimeout = 'timeout';
}

@immutable
final class LinkResultOk extends LinkResult {
  const LinkResultOk(this.username);

  /// GitLab handle reported by `GET /api/v4/user`. May be empty when
  /// the server omitted `?username=` (defensive — should not happen
  /// in practice).
  final String username;

  @override
  bool operator ==(Object other) {
    return other is LinkResultOk && other.username == username;
  }

  @override
  int get hashCode => Object.hash(LinkResultOk, username);

  @override
  String toString() => 'LinkResult.ok(username: $username)';
}

@immutable
final class LinkResultFailed extends LinkResult {
  const LinkResultFailed(this.reason);

  /// Short, machine-readable code — see [LinkResult.reasonTokenExchange]
  /// and friends for the known set.
  final String reason;

  @override
  bool operator ==(Object other) {
    return other is LinkResultFailed && other.reason == reason;
  }

  @override
  int get hashCode => Object.hash(LinkResultFailed, reason);

  @override
  String toString() => 'LinkResult.failed(reason: $reason)';
}

@immutable
final class LinkResultConflict extends LinkResult {
  const LinkResultConflict(this.conflictId, this.orphanChats);

  /// The orphan account's `<provider>:<numeric-id>` identity (e.g.
  /// `gitlab:7891011`), parsed from the callback's `conflict_id`. Sent
  /// verbatim as the merge body's `orphan_provider_id`.
  final String conflictId;

  /// Number of chats in the orphan account (callback `orphan_chats`),
  /// or null when the server omitted / garbled it. Used only for the
  /// merge dialog's explanatory copy.
  final int? orphanChats;

  @override
  bool operator ==(Object other) {
    return other is LinkResultConflict &&
        other.conflictId == conflictId &&
        other.orphanChats == orphanChats;
  }

  @override
  int get hashCode => Object.hash(LinkResultConflict, conflictId, orphanChats);

  @override
  String toString() =>
      'LinkResult.conflict(conflictId: $conflictId, orphanChats: $orphanChats)';
}

/// Wraps the GitLab account-link OAuth handoff. Mirrors the structure
/// of [GitHubOAuthService] (see `core/auth/github_oauth_service.dart`)
/// but targets the new server endpoint `/auth/gitlab/link/start` and
/// returns a [LinkResult] rather than a sign-in outcome — GitLab is
/// an *attached* identity in v1, never a primary login (PRD §1.1).
class GitlabLinkService {
  const GitlabLinkService({this.authTimeout = kGitlabLinkAuthTimeout});

  /// Maximum time to wait for the OAuth dance to redirect back before
  /// converting the hang into [LinkResult.failed(reasonTimeout)]
  /// (PRD T-11). Defaults to [kGitlabLinkAuthTimeout]; overridable so
  /// tests can pin a tiny value without a real wall-clock wait.
  final Duration authTimeout;

  /// Kicks off the link flow against [serverBaseUrl] (e.g.
  /// `https://oh.jeltechsolutions.com`) using the active session's
  /// [jwt] as proof of identity, and resolves to the parsed
  /// [LinkResult]. Never throws — every failure mode (user
  /// cancellation, io error, malformed callback, timeout, server
  /// `failed` reasons) is mapped onto a [LinkResult.failed] for the UI
  /// layer.
  Future<LinkResult> link({
    required String serverBaseUrl,
    required String jwt,
  }) async {
    final loginUrl = buildLinkStartUrl(serverBaseUrl: serverBaseUrl, jwt: jwt);
    final String resultUrl;
    try {
      resultUrl = await FlutterWebAuth2.authenticate(
        url: loginUrl,
        callbackUrlScheme: kOAuthCallbackScheme,
      ).timeout(authTimeout);
    } on TimeoutException {
      // PRD T-11: the GitLab callback authorised on gitlab.com but never
      // 302'd back to oh://auth/linked, so the in-app browser would spin
      // forever. Surface it as a retryable failure instead of hanging.
      // (Listed before `on Exception` because TimeoutException implements
      // Exception — the more specific clause must win.)
      return const LinkResult.failed(LinkResult.reasonTimeout);
    } on Exception catch (e) {
      // `flutter_web_auth_2` throws `PlatformException(CANCELED, ...)`
      // when the user dismisses the session. Mirror the GitHub-flow
      // heuristic (`github_oauth_service.dart`) — any exception whose
      // message mentions "cancel" is treated as user-cancellation;
      // everything else collapses to a generic io error so the UI
      // can show a retryable banner.
      final lowered = e.toString().toLowerCase();
      if (lowered.contains('cancel')) {
        return const LinkResult.failed(LinkResult.reasonCancelled);
      }
      return const LinkResult.failed(LinkResult.reasonIoError);
    }
    return parseCallback(resultUrl);
  }

  /// Builds the server-side link-start URL. Exposed at library level
  /// so unit tests can pin the encoded `redirect` + `jwt` query
  /// parameters without spinning up `flutter_web_auth_2`.
  ///
  /// Strips a trailing slash from [serverBaseUrl] and URL-encodes
  /// both the redirect deep-link and the JWT so a `+` / `=` / `/`
  /// inside the token (a JWT is base64url so `+` is rare but `=` and
  /// `/` are not — base64url uses `-` and `_` instead of `+` and `/`,
  /// but standard-base64 JWTs exist in the wild) survives the round
  /// trip intact.
  static String buildLinkStartUrl({
    required String serverBaseUrl,
    required String jwt,
  }) {
    final base = serverBaseUrl.endsWith('/')
        ? serverBaseUrl.substring(0, serverBaseUrl.length - 1)
        : serverBaseUrl;
    final encodedRedirect = Uri.encodeQueryComponent(kGitlabLinkCallbackUrl);
    final encodedJwt = Uri.encodeQueryComponent(jwt);
    return '$base/auth/gitlab/link/start'
        '?redirect=$encodedRedirect'
        '&jwt=$encodedJwt';
  }

  /// Visible for testing — pure callback-URL parser. Accepts the
  /// `String` `flutter_web_auth_2` hands back after the server 302s
  /// to `oh://auth/linked?provider=gitlab&link=ok|failed&...` and
  /// produces a [LinkResult]. Tolerant of missing or unexpected
  /// query shapes — anything we can't classify becomes
  /// `LinkResult.failed(reasonMalformedCallback)`.
  static LinkResult parseCallback(String resultUrl) {
    final uri = Uri.tryParse(resultUrl);
    if (uri == null) {
      return const LinkResult.failed(LinkResult.reasonMalformedCallback);
    }
    final link = uri.queryParameters['link'];
    if (link == 'ok') {
      // Per PRD §2.2 step 9 the server emits `?username=<u>` on the
      // happy path. Defensive: tolerate omission by surfacing an
      // empty string rather than failing.
      final username = uri.queryParameters['username'] ?? '';
      return LinkResult.ok(username);
    }
    if (link == 'conflict') {
      // PRD §0 Scenario C / §1.2 row 6: the GitLab id already owns its
      // own PocketHands account. `conflict_id` is the orphan's
      // `<provider>:<numeric-id>` identity (passed verbatim into the
      // merge body); `orphan_chats` is an optional chat count for the
      // dialog copy. Without a `conflict_id` we can't drive the merge,
      // so surface it as malformed rather than swallowing the signal.
      final conflictId = uri.queryParameters['conflict_id'];
      if (conflictId == null || conflictId.isEmpty) {
        return const LinkResult.failed(LinkResult.reasonMalformedCallback);
      }
      final orphanChats =
          int.tryParse(uri.queryParameters['orphan_chats'] ?? '');
      return LinkResult.conflict(conflictId, orphanChats);
    }
    if (link == 'failed') {
      final reason = uri.queryParameters['reason'];
      if (reason != null && reason.isNotEmpty) {
        return LinkResult.failed(reason);
      }
      // Server said failed but didn't tell us why — surface it as
      // its own bucket so the UI doesn't lie about the root cause.
      return const LinkResult.failed(LinkResult.reasonMalformedCallback);
    }
    if (link == null) {
      return const LinkResult.failed(LinkResult.reasonMalformedCallback);
    }
    return const LinkResult.failed(LinkResult.reasonUnknownLinkState);
  }
}

/// Riverpod-injectable singleton. Tests override this provider with a
/// stub that returns canned [LinkResult]s so the controller-level
/// test (T-GL-F10) can run without touching `flutter_web_auth_2`.
final gitlabLinkServiceProvider =
    Provider<GitlabLinkService>((ref) => const GitlabLinkService());
