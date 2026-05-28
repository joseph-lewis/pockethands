// Value type for a single linked git provider entry returned by
// `GET /api/v1/auth/linked-providers`. Per PRD §1.2 the wire shape is
// `{kind: "github"|"gitlab", username: "...", linked_at: "..."}` —
// the GitHub entry is derived from the JWT (always present once the
// user is signed in), the GitLab entry is read from the server's
// provider_tokens.json (only present after the user completes the
// OAuth link flow). The server NEVER returns the actual access
// token over this endpoint, so this dataclass has no token field.
//
// `linkedAt` is tolerant of missing / malformed timestamps so a
// half-populated payload still parses.

import 'package:flutter/foundation.dart';

@immutable
class LinkedProvider {
  const LinkedProvider({
    required this.kind,
    required this.username,
    this.linkedAt,
  });

  /// Provider identifier, e.g. `'github'` or `'gitlab'`. Kept as a
  /// String (not an enum) so the Flutter client doesn't need a
  /// schema bump when a future server starts returning new provider
  /// kinds — the UI can render unknown kinds with a fallback label.
  final String kind;

  /// Account username on that provider (e.g. the GitHub `login`).
  final String username;

  /// When the link was established, parsed from the server's ISO-8601
  /// UTC string. Null if the server omitted it or the value was
  /// unparseable. For the GitHub entry the server may omit this
  /// (the JWT itself proves linkage); for the GitLab entry it is
  /// the timestamp the OAuth callback wrote into provider_tokens.json.
  final DateTime? linkedAt;

  static LinkedProvider fromJson(Map<dynamic, dynamic> json) {
    return LinkedProvider(
      kind: (json['kind'] as String?) ?? '',
      username: (json['username'] as String?) ?? '',
      linkedAt: _parseLinkedAt(json['linked_at']),
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'kind': kind,
      'username': username,
      if (linkedAt != null) 'linked_at': linkedAt!.toUtc().toIso8601String(),
    };
  }

  static DateTime? _parseLinkedAt(dynamic raw) {
    if (raw is String && raw.isNotEmpty) {
      return DateTime.tryParse(raw);
    }
    return null;
  }

  @override
  bool operator ==(Object other) {
    return other is LinkedProvider &&
        other.kind == kind &&
        other.username == username &&
        other.linkedAt == linkedAt;
  }

  @override
  int get hashCode => Object.hash(kind, username, linkedAt);
}
