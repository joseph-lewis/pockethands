// In-memory model for a signed-in GitHub account.
//
// Identity strategy (PRD §3.6):
//   - The OpenHands server mints a JWT whose `sub` claim equals
//     `github:<numeric_user_id>`. Numeric (not the handle) so account
//     renames on GitHub don't break us.
//   - We treat that full string (`github:<id>`) as the canonical
//     [userId] across the app — it's also the on-disk namespace the
//     server uses for storage (`~/.openhands-state/users/github:<id>/`).
//
// This file deliberately stays a plain value type: storage, JWT
// decoding, and persistence live in `account_store.dart`. Keeping the
// model dumb makes it trivially serializable and trivially testable.

import 'dart:convert';

import 'package:flutter/foundation.dart';

@immutable
class Account {
  const Account({
    required this.userId,
    required this.jwt,
    this.refreshToken,
    this.login,
  });

  /// Canonical user id — matches the JWT `sub` claim, e.g.
  /// `github:1234567`. Used as the secure-storage key suffix
  /// (`account.<userId>`) and as the active-account pointer value.
  final String userId;

  /// Raw JWT string. The auth interceptor (later tracker task) will
  /// attach this verbatim to outgoing requests as `Authorization: Bearer`.
  final String jwt;

  /// Server-minted refresh token (PRD §1.3 Fix C). Persisted in the same
  /// secure-storage row as [jwt] so the background refresh service can
  /// silently mint a fresh JWT before expiry. Optional/nullable: older
  /// server builds don't issue one, and older on-disk payloads won't have
  /// the field — both degrade to the legacy 30-day re-login flow.
  final String? refreshToken;

  /// GitHub handle for the account (e.g. `octocat`). Optional because
  /// older payloads may not include it; used for UI labels only — never
  /// for routing or scoping (the immutable [userId] does that job).
  final String? login;

  Account copyWith({
    String? userId,
    String? jwt,
    String? refreshToken,
    String? login,
  }) {
    return Account(
      userId: userId ?? this.userId,
      jwt: jwt ?? this.jwt,
      refreshToken: refreshToken ?? this.refreshToken,
      login: login ?? this.login,
    );
  }

  Map<String, Object?> toJson() => {
        'userId': userId,
        'jwt': jwt,
        if (refreshToken != null) 'refreshToken': refreshToken,
        if (login != null) 'login': login,
      };

  String encode() => jsonEncode(toJson());

  static Account? decode(String s) {
    try {
      final raw = jsonDecode(s);
      if (raw is! Map) return null;
      final userId = raw['userId'];
      final jwt = raw['jwt'];
      if (userId is! String || userId.isEmpty) return null;
      if (jwt is! String || jwt.isEmpty) return null;
      final refreshToken = raw['refreshToken'];
      final login = raw['login'];
      return Account(
        userId: userId,
        jwt: jwt,
        refreshToken:
            refreshToken is String && refreshToken.isNotEmpty ? refreshToken : null,
        login: login is String ? login : null,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is Account &&
      other.userId == userId &&
      other.jwt == jwt &&
      other.refreshToken == refreshToken &&
      other.login == login;

  @override
  int get hashCode => Object.hash(userId, jwt, refreshToken, login);
}

/// Decoder for the relevant claims of a JWT minted by the OpenHands
/// GitHub-OAuth provider (PRD §5.3). We do NOT verify the signature
/// here — the server is the source of truth and the auth interceptor
/// (later task) will catch any 401 from a stale or forged token. This
/// is purely about reading `sub` and `login` out of the unsigned
/// middle segment so we can key storage by user id.
@immutable
class JwtClaims {
  const JwtClaims({required this.sub, this.login, this.exp});

  /// `sub` claim — `github:<numeric_user_id>` per PRD §3.6.
  final String sub;

  /// Optional `login` claim (the GitHub handle at the moment the token
  /// was minted). UI only.
  final String? login;

  /// `exp` claim as a UTC [DateTime] (JWT `exp` is seconds-since-epoch per
  /// RFC 7519), or `null` when the claim is absent / unparseable. The
  /// background [RefreshService] reads this to decide when the access JWT
  /// is inside its refresh window; code that only needs `sub`/`login`
  /// ignores it.
  final DateTime? exp;

  /// Returns `null` for any JWT we can't parse. Callers must handle
  /// `null` as "this token is unusable, treat the OAuth attempt as a
  /// server error".
  static JwtClaims? tryDecode(String jwt) {
    final parts = jwt.split('.');
    if (parts.length < 2) return null;
    try {
      final payload = parts[1];
      final normalized = _base64UrlNormalize(payload);
      final bytes = base64Url.decode(normalized);
      final decoded = utf8.decode(bytes);
      final raw = jsonDecode(decoded);
      if (raw is! Map) return null;
      final sub = raw['sub'];
      if (sub is! String || sub.isEmpty) return null;
      final login = raw['login'];
      final expRaw = raw['exp'];
      return JwtClaims(
        sub: sub,
        login: login is String && login.isNotEmpty ? login : null,
        exp: expRaw is num
            ? DateTime.fromMillisecondsSinceEpoch(
                (expRaw * 1000).round(),
                isUtc: true,
              )
            : null,
      );
    } catch (_) {
      return null;
    }
  }

  static String _base64UrlNormalize(String input) {
    // `base64Url.decode` requires the string length to be a multiple of 4.
    final mod = input.length % 4;
    if (mod == 0) return input;
    return input + ('=' * (4 - mod));
  }
}
