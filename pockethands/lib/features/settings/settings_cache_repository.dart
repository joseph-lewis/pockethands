// Settings cache repository — the read-only-Settings vertical cache slice
// (PRD §4.2 / §5 T-C7, Issue #14). Unlike the conversations/repositories/events
// slices (each backed by a typed, schema-shaped table), the Settings surface is
// a GRAB BAG of unrelated shapes — project settings, notify settings, the global
// project-settings blob, the system prompt, the global rules text, the MCP list.
// They already round-trip through `toJson`/`fromJson`, so §4.4 deliberately
// stores them in ONE generic blob table (`cache_settings`) keyed by a structured
// [SettingsCacheKeys] string. This repository is therefore a thin, UNTYPED
// JSON-blob read/write seam — each controller decodes the blob back into its own
// model on hydrate and encodes its fresh model to a blob on a successful fetch.
//
// PATTERN (the controller owns the SWR control flow; this owns durability):
//   1. On screen build → [readBlob] the last-known value, decode it, paint it
//      instantly (the offline + perf win), then kick the existing network fetch.
//   2. On a SUCCESSFUL network fetch → [writeBlob] the fresh value for next time.
//   3. Offline / failed fetch → the cached blob stays exactly as it was.
//
// SAFETY INVARIANTS (identical to T-C4/T-C5/T-C6):
//   - PER-USER ISOLATION (AGENTS.md rule 3): every read/write is keyed by the
//     active `account_id` (the SettingsDao bakes in `WHERE account_id = ?`). A
//     null scope (signed out) is a pure no-op — NEVER an unscoped query.
//   - NEVER WIPE A GOOD CACHE: [writeBlob] ignores a null value, so a controller
//     that failed to fetch (and therefore has nothing fresh to persist) can't
//     erase a previously-cached blob by writing null.
//   - GRACEFUL DEGRADATION: every drift call is time-bounded + wrapped so a
//     wedged/unavailable SQLite cache silently degrades to "no cache" — the
//     cache is best-effort, never a hard dependency of any Settings screen.
//   - NO SECRETS (AGENTS.md rule / guardrail 2): callers must only persist
//     already-rendered, non-secret content (the Settings models never carry a
//     token/api-key value — profiles surface `api_key_set: bool`, never the key).
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cache/app_database.dart';

/// Canonical `cache_settings.key` builders (PRD §4.4). Centralised so every
/// controller writes/reads under the SAME key string — a typo here would
/// silently split a write-key from its read-key and the cache would look cold.
abstract final class SettingsCacheKeys {
  /// Per-project settings blob, e.g. `project:acme/widgets`.
  static String project(String repo) => 'project:$repo';

  /// Per-project OR global notify settings, e.g. `notify:acme/widgets` /
  /// `notify:global`.
  static String notify(String repoOrGlobal) => 'notify:$repoOrGlobal';

  /// The global project-settings blob (defaults applied to every new project).
  static const String globalProjectSettings = 'global_project_settings';

  /// The user's global system prompt.
  static const String systemPrompt = 'system_prompt';

  /// The user's global rules text.
  static const String rulesGlobal = 'rules_global';

  /// The global MCP server list.
  static const String mcpGlobal = 'mcp_global';
}

class SettingsCacheRepository {
  SettingsCacheRepository(this._db);

  final AppDatabase _db;

  SettingsDao get _dao => _db.settingsDao;

  /// Hard upper bound on any single cache operation (open + query/write). Mirror
  /// of the sibling repositories — a slow/hung SQLite open (or, in widget tests,
  /// a `path_provider` channel with no handler that never replies) must NOT
  /// block a Settings screen; it falls back to "no cache" and the live fetch
  /// proceeds normally.
  static const Duration _cacheOpTimeout = Duration(seconds: 2);

  /// Read the cached JSON blob for [key] under [scope]. Returns `null` when
  /// nobody is signed in ([scope] == null), the cache is cold, the stored blob
  /// is corrupt, or the DB is unavailable — it never throws, so a controller can
  /// `await` it on the build path without a guard.
  ///
  /// The decoded value is whatever the writer stored — a `Map<String, dynamic>`
  /// for an object model or a `List` for a collection (e.g. the MCP list). The
  /// caller passes it straight to its own model's `fromJson`.
  Future<Object?> readBlob({
    required String? scope,
    required String key,
  }) async {
    if (scope == null) return null;
    try {
      final raw = await _dao.getValue(scope, key).timeout(_cacheOpTimeout);
      if (raw == null) return null;
      return jsonDecode(raw);
    } catch (_) {
      // Cold cache, corrupt blob, or DB unavailable → behave like "no cache".
      return null;
    }
  }

  /// Persist a JSON-encodable [value] for [key] under [scope]. A `null` [value]
  /// (the controller had nothing fresh — offline/failed fetch) is a deliberate
  /// NO-OP so a transient outage can't erase a good cached blob. A `null` scope
  /// (signed out) is also a no-op. Never throws — a failed write is swallowed
  /// because the live value is already in the caller's hands.
  Future<void> writeBlob({
    required String? scope,
    required String key,
    required Object? value,
  }) async {
    if (scope == null || value == null) return;
    final String encoded;
    try {
      encoded = jsonEncode(value);
    } catch (_) {
      // Not JSON-encodable — a programming error in the caller; never crash the
      // network path over a cache write.
      return;
    }
    try {
      await _dao
          .put(CacheSettingsCompanion.insert(
            accountId: scope,
            key: key,
            rawJson: encoded,
          ))
          .timeout(_cacheOpTimeout);
    } catch (_) {
      // Cache write failed (DB unavailable) — ignore; the live value is already
      // returned to the caller.
    }
  }
}

/// Riverpod-injectable singleton, built on the process-wide [appDatabaseProvider].
final settingsCacheRepositoryProvider =
    Provider<SettingsCacheRepository>((ref) {
  return SettingsCacheRepository(ref.watch(appDatabaseProvider));
});
