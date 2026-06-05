// Plain value type for a GitHub repository row returned by
// `GET /api/v1/git/repositories/search?provider=github` (PRD §4.6).
//
// We deliberately keep this minimal — only the fields the
// ProjectListScreen renders today plus the canonical identifier
// (`fullName`, e.g. `octocat/Hello-World`) that downstream screens
// (ProjectDetailScreen, NewChatScreen) will need to pass as
// `selected_repository` when filtering chats or starting a new one
// (PRD §7.3, §4.2).
//
// Future fields (stars, default branch, language, etc.) can be added
// without breaking [decode] — unknown JSON keys are ignored.

import 'package:flutter/foundation.dart';

@immutable
class Repository {
  const Repository({
    required this.fullName,
    this.gitProvider = 'github',
    this.isPrivate = false,
    this.description,
    this.raw,
  });

  /// Canonical identifier in the OpenHands API — `owner/repo`. This is
  /// what `POST /app-conversations` accepts as `selected_repository`
  /// (PRD §4.2) and what `/app-conversations/search?selected_repository=...`
  /// filters by (PRD §7.3).
  final String fullName;

  /// Provider name — always `'github'` for now. The OpenHands API
  /// returns this verbatim so we round-trip it.
  final String gitProvider;

  /// Whether the repo is private. Drives the lock icon in the list.
  final bool isPrivate;

  /// Optional short description, rendered as the row subtitle.
  final String? description;

  /// The verbatim JSON map this row was decoded from (`null` when built
  /// directly via the constructor). [toJson] echoes it unchanged so
  /// unknown/forward-compat server fields survive a cache round-trip
  /// losslessly (offline-cache PRD T-C2). Excluded from `==`/`hashCode`.
  final Map<String, dynamic>? raw;

  /// `owner` portion of `owner/repo`, or the whole string if there's
  /// no slash (defensive — the server always sends `owner/repo`).
  String get owner {
    final i = fullName.indexOf('/');
    return i <= 0 ? fullName : fullName.substring(0, i);
  }

  /// `repo` portion of `owner/repo`.
  String get name {
    final i = fullName.indexOf('/');
    return i < 0 || i == fullName.length - 1
        ? fullName
        : fullName.substring(i + 1);
  }

  /// Decode a single repository row. Returns `null` if the row is
  /// missing the canonical identifier — we'd rather drop a malformed
  /// row than crash the whole list.
  static Repository? fromJson(Object? raw) {
    if (raw is! Map) return null;
    // OpenHands returns `full_name` (snake_case). Accept `fullName`
    // too in case a future client-side serialization round-trips it.
    final fullName = raw['full_name'] ?? raw['fullName'];
    if (fullName is! String || fullName.isEmpty) return null;
    final provider = raw['git_provider'] ?? raw['gitProvider'];
    // OpenHands V1 returns `is_public` (Repository model in
    // openhands/app_server/integrations/service_types.py). We also accept
    // the legacy `is_private` / `isPrivate` shapes for backward compat —
    // some older code paths and tests pre-date the V1 migration.
    final isPrivateRaw = raw['is_private'] ?? raw['isPrivate'];
    final isPublicRaw = raw['is_public'] ?? raw['isPublic'];
    final bool isPrivate;
    if (isPrivateRaw is bool) {
      isPrivate = isPrivateRaw;
    } else if (isPublicRaw is bool) {
      isPrivate = !isPublicRaw;
    } else {
      isPrivate = false;
    }
    final description = raw['description'];
    return Repository(
      fullName: fullName,
      gitProvider: provider is String && provider.isNotEmpty
          ? provider
          : 'github',
      isPrivate: isPrivate,
      description:
          description is String && description.isNotEmpty ? description : null,
      raw: Map<String, dynamic>.from(raw),
    );
  }

  /// Serialize back to a JSON map. Lossless + forward-compatible
  /// (offline-cache PRD T-C2): rows that carry their original decoded
  /// [raw] echo it verbatim so unmodeled server fields survive the cache
  /// round-trip; constructor-built rows synthesize a canonical map that
  /// [fromJson] decodes back to an equal instance.
  Map<String, dynamic> toJson() {
    if (raw != null) return Map<String, dynamic>.from(raw!);
    return <String, dynamic>{
      'full_name': fullName,
      'git_provider': gitProvider,
      'is_private': isPrivate,
      'description': description,
    };
  }

  /// Decode a list of repository rows from either:
  ///   - a bare JSON array (what `/git/repositories/search` returns
  ///     in current OpenHands builds), or
  ///   - a paginated `{ "items": [...] }` envelope (forwards-compat).
  /// Drops rows that fail [fromJson]; never throws.
  static List<Repository> listFromJson(Object? raw) {
    final List<dynamic> rows;
    if (raw is List) {
      rows = raw;
    } else if (raw is Map && raw['items'] is List) {
      rows = raw['items'] as List<dynamic>;
    } else {
      return const <Repository>[];
    }
    final out = <Repository>[];
    for (final row in rows) {
      final r = Repository.fromJson(row);
      if (r != null) out.add(r);
    }
    return out;
  }

  /// Decode a single `RepositoryPage` envelope: the rows plus the opaque
  /// `next_page_id` cursor (or `null` when there are no more pages).
  ///
  /// The OpenHands `/git/repositories/search` endpoint returns
  /// `{ "items": [...], "next_page_id": "<opaque>" | null }`. When the
  /// page id is present the caller must re-request with `?page_id=<id>`
  /// to fetch the next page; the server caps each page at `limit ≤ 100`.
  /// Older builds returned a bare array (no pagination) — in that case
  /// [nextPageId] is `null` and a single page is all there is.
  static RepositoryPage pageFromJson(Object? raw) {
    final items = listFromJson(raw);
    String? next;
    if (raw is Map) {
      final n = raw['next_page_id'] ?? raw['nextPageId'];
      if (n is String && n.isNotEmpty) next = n;
    }
    return RepositoryPage(items: items, nextPageId: next);
  }

  @override
  bool operator ==(Object other) =>
      other is Repository &&
      other.fullName == fullName &&
      other.gitProvider == gitProvider &&
      other.isPrivate == isPrivate &&
      other.description == description;

  @override
  int get hashCode =>
      Object.hash(fullName, gitProvider, isPrivate, description);

  @override
  String toString() => 'Repository($fullName)';
}

/// One page of a `/git/repositories/search` response: the decoded rows
/// plus the opaque `next_page_id` cursor (`null` = last page). Used by
/// [GitRepositoriesService] to walk every page so the Projects list and
/// the home "N projects" count reflect ALL the user's repos, not just
/// the server's first page (the cause of the "stuck at ~60" count).
@immutable
class RepositoryPage {
  const RepositoryPage({required this.items, this.nextPageId});

  final List<Repository> items;

  /// Opaque cursor to pass back as `?page_id=` for the next page, or
  /// `null` when this is the final page.
  final String? nextPageId;
}
