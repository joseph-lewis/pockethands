// Offline cache database (PRD §4.1 — Issue #14, Offline Cache / Local-First).
//
// T-C1 laid the foundation: a single `cache_meta` key/value table proving the
// native sqlite3 dependency builds on iOS + Android. T-C3 fans out the real
// per-account cache tables (PRD §4.4) plus account-scoped DAOs.
//
// CARDINAL RULE — PER-USER ISOLATION (AGENTS.md rule 3 / PRD §2 hard constraints).
// Every content table carries `account_id TEXT NOT NULL` (= `github:<id>`, the
// canonical `Account.userId`). Every DAO read/delete is keyed `WHERE account_id = ?`
// so two accounts on one device can NEVER see each other's cached data. A
// red-on-leak unit test (test/core/cache/account_isolation_test.dart) guards this.
//
// IMPORTANT (AGENTS.md rule 2 / PRD §3 / R6): this database holds ONLY
// already-rendered content the signed-in user is authorised to see. NO secrets
// (JWTs, OAuth tokens, API keys) ever go here — those stay in
// `flutter_secure_storage`. The cache tables store rendered list/chat/settings
// content keyed by account, never credentials.
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

part 'app_database.g.dart';

/// The single process-wide [AppDatabase] handle (T-C4). `keepAlive` (NOT
/// autoDispose) so the SQLite connection survives across screen pops — opening
/// it is lazy (see [AppDatabase._openConnection]) so this is cheap until the
/// first query. Tests override this with an in-memory executor; the cache
/// repositories degrade gracefully to network-only if the DB can't open at all.
final appDatabaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(db.close);
  return db;
});

/// Generic key/value scratch table (shipped in T-C1 as the build-gate smoke
/// table). Kept as a process-wide diagnostic/meta store. Per-account sync
/// bookkeeping (PRD §4.4 `cache_meta.last_full_sync_at`) is recorded here under
/// a namespaced key (`sync:<account_id>:<scope>`) so we don't break T-C1's
/// schema/test; all account-scoped *content* lives in the tables below.
///
/// `updatedAt` lets eviction logic (T-C10 TTL/LRU) reason about freshness.
class CacheMeta extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();
  DateTimeColumn get updatedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {key};
}

/// PRD §4.4 `cache_conversations`. Indexed columns are denormalised out of
/// [rawJson] for query/sort; `raw_json` holds the full `AppConversation.toJson()`
/// so forward-compat server fields survive without a migration.
class CacheConversations extends Table {
  TextColumn get accountId => text()();
  TextColumn get id => text()();
  TextColumn get selectedRepository => text().nullable()();
  TextColumn get title => text().nullable()();
  TextColumn get status => text().nullable()();
  TextColumn get sandboxId => text().nullable()();
  DateTimeColumn get lastUpdatedAt => dateTime().nullable()();
  TextColumn get rawJson => text()();
  DateTimeColumn get cachedAt => dateTime().clientDefault(DateTime.now)();

  @override
  Set<Column> get primaryKey => {accountId, id};
}

/// PRD §4.4 `cache_repositories`. Cross-provider identity is
/// `(account_id, git_provider, full_name)` — matches the pagination de-dup fix.
class CacheRepositories extends Table {
  TextColumn get accountId => text()();
  TextColumn get gitProvider => text()();
  TextColumn get fullName => text()();
  BoolColumn get isPrivate => boolean().nullable()();
  TextColumn get description => text().nullable()();
  TextColumn get rawJson => text()();
  DateTimeColumn get cachedAt => dateTime().clientDefault(DateTime.now)();

  @override
  Set<Column> get primaryKey => {accountId, gitProvider, fullName};
}

/// PRD §4.4 `cache_events`. The chat transcript (prompts + responses) for
/// offline read, ordered by `seq` within a conversation.
class CacheEvents extends Table {
  TextColumn get accountId => text()();
  TextColumn get conversationId => text()();
  TextColumn get eventId => text()();
  IntColumn get seq => integer()();
  TextColumn get rawJson => text()();
  DateTimeColumn get cachedAt => dateTime().clientDefault(DateTime.now)();

  @override
  Set<Column> get primaryKey => {accountId, conversationId, eventId};
}

/// PRD §4.4 `cache_profiles` — LLM profiles keyed by name per account.
class CacheProfiles extends Table {
  TextColumn get accountId => text()();
  TextColumn get name => text()();
  TextColumn get rawJson => text()();
  DateTimeColumn get cachedAt => dateTime().clientDefault(DateTime.now)();

  @override
  Set<Column> get primaryKey => {accountId, name};
}

/// PRD §4.4 `cache_active_profile` — one row per account naming the active
/// profile.
class CacheActiveProfile extends Table {
  TextColumn get accountId => text()();
  TextColumn get name => text()();

  @override
  Set<Column> get primaryKey => {accountId};
}

/// PRD §4.4 `cache_settings` — generic blob store keyed by a structured `key`
/// (`project:<repo>`, `notify:<repo|global>`, `global_project_settings`,
/// `system_prompt`, `rules_global`, `mcp_global`). Settings models already
/// round-trip, so this stays a generic blob store.
class CacheSettings extends Table {
  TextColumn get accountId => text()();
  TextColumn get key => text()();
  TextColumn get rawJson => text()();
  DateTimeColumn get cachedAt => dateTime().clientDefault(DateTime.now)();

  @override
  Set<Column> get primaryKey => {accountId, key};
}

/// PRD §4.4 / §4.6 `outbox_prompts` — the offline prompt queue. Drained
/// oldest-first by the OutboxFlusher (T-C9). `id` is an autoincrement surrogate
/// so the queue keeps strict FIFO order independent of timestamps.
class OutboxPrompts extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get accountId => text()();
  TextColumn get conversationId => text()();
  TextColumn get body => text()();
  TextColumn get attachmentsJson => text().nullable()();
  DateTimeColumn get createdAt => dateTime().clientDefault(DateTime.now)();
  IntColumn get attempts => integer().withDefault(const Constant(0))();
  TextColumn get lastError => text().nullable()();
}

/// Offline-Ask PRD §5 T-L2 `local_models` — the registry of downloaded
/// on-device GGUF models. **Device-global, NOT account-scoped:** a model file
/// is not user data (PRD §2 hard constraints), so unlike every cache table this
/// one carries no `account_id`. `id` is the catalog id (e.g. `gemma-4-e2b`).
/// `status` mirrors [model registry states]: `downloaded` once the file is
/// present and sha256-verified; partial/failed rows are not persisted (the
/// service cleans partials), so a present row with `downloaded` status ⇒ the
/// model is usable. `path` is the absolute on-disk path of the verified file.
class LocalModels extends Table {
  TextColumn get id => text()();
  TextColumn get path => text()();
  IntColumn get bytes => integer()();
  TextColumn get sha256 => text()();
  TextColumn get status => text().withDefault(const Constant('downloaded'))();
  DateTimeColumn get downloadedAt => dateTime().clientDefault(DateTime.now)();

  @override
  Set<Column> get primaryKey => {id};
}

/// Offline-Ask PRD §4.6 / T-L7b `offline_projects` — the registry of repos the
/// user made "available offline". One row per (account, repo): where the file
/// mirror lives on disk (`root_path`, the account-namespaced
/// `…/offline/<account>/<repo>` built by [OfflineFilesPolicy.offlineRootPath]),
/// how much was materialized (`file_count`/`bytes`), when (`synced_at`), and a
/// `status` (`ready` once materialized). **ACCOUNT-SCOPED** — unlike the
/// device-global `local_models`, an offline repo mirror IS user data, so the PK
/// is composite `(account_id, repo_key)` and every DAO read/delete is keyed
/// `WHERE account_id = ?` so two accounts on one device never see each other's
/// offline projects (AGENTS.md rule 3 / PRD §6.4; red-on-leak DAO test guards it).
class OfflineProjects extends Table {
  TextColumn get accountId => text()();
  TextColumn get repoKey => text()();
  TextColumn get rootPath => text()();
  IntColumn get fileCount => integer().withDefault(const Constant(0))();
  IntColumn get bytes => integer().withDefault(const Constant(0))();
  DateTimeColumn get syncedAt => dateTime().clientDefault(DateTime.now)();
  TextColumn get status => text().withDefault(const Constant('ready'))();

  @override
  Set<Column> get primaryKey => {accountId, repoKey};
}

/// Hybrid Local-EDIT PRD §4.1 / T-H1 `offline_edit_repos` — the registry of repos
/// the user downloaded for offline EDIT. Unlike the read-only [OfflineProjects]
/// mirror (a flat text cache the ASK lane greps), each row here points at a REAL
/// working-copy checkout (with a `.git`) under `offline-repos/<account>/<project>/`
/// so the edit lane can diff/commit/push (T-H4+). ACCOUNT-SCOPED + per-project: PK
/// is `(account_id, repo_key)` so two users never share a working copy (PRD §6.5
/// per-user isolation). `branch`/`bytes`/`file_count` drive the "branch + size" UI;
/// `status` tracks the checkout lifecycle (`ready` once materialized).
class OfflineEditRepos extends Table {
  TextColumn get accountId => text()();
  TextColumn get repoKey => text()();
  TextColumn get rootPath => text()();
  TextColumn get branch => text().nullable()();
  IntColumn get fileCount => integer().withDefault(const Constant(0))();
  IntColumn get bytes => integer().withDefault(const Constant(0))();
  DateTimeColumn get checkedOutAt => dateTime().clientDefault(DateTime.now)();
  TextColumn get status => text().withDefault(const Constant('ready'))();

  @override
  Set<Column> get primaryKey => {accountId, repoKey};
}

/// Offline-Ask PRD §4.7 / G4 / T-L6 `local_conversations` — on-device chats that
/// **parallel** [CacheConversations] so the chat-list repository can union
/// server-cached + local conversations into one list. **ACCOUNT-SCOPED** (local
/// chats ARE user data, PRD §6.4 / G8): PK is composite `(account_id, id)` and
/// every DAO read/delete is `WHERE account_id = ?` so two accounts never see each
/// other's local chats. `id` carries a `local:` prefix (see
/// [LocalChatRepository.localIdPrefix]) so it can never collide with a server id.
/// **NEVER SYNCED** (PRD §3 N3): these rows live and die on the device — there is
/// deliberately no outbox/Dio/GitOps coupling on the local-chat path (the
/// repository depends ONLY on this drift DB).
class LocalConversations extends Table {
  TextColumn get accountId => text()();
  TextColumn get id => text()();
  TextColumn get repoKey => text().nullable()();
  TextColumn get title => text().nullable()();
  TextColumn get modelId => text().nullable()();
  DateTimeColumn get createdAt => dateTime().clientDefault(DateTime.now)();
  DateTimeColumn get updatedAt => dateTime().clientDefault(DateTime.now)();
  TextColumn get rawJson => text().nullable()();

  @override
  Set<Column> get primaryKey => {accountId, id};
}

/// Offline-Ask PRD §4.7 `local_events` — the on-device transcript (user asks +
/// model answers + tool traces), ordered by `seq` within a conversation.
/// Parallels [CacheEvents]; ACCOUNT-SCOPED with the same composite-PK +
/// `WHERE account_id = ?` isolation guarantee, and never synced.
class LocalEvents extends Table {
  TextColumn get accountId => text()();
  TextColumn get conversationId => text()();
  TextColumn get eventId => text()();
  IntColumn get seq => integer()();
  TextColumn get role => text()();
  TextColumn get content => text()();
  DateTimeColumn get createdAt => dateTime().clientDefault(DateTime.now)();

  @override
  Set<Column> get primaryKey => {accountId, conversationId, eventId};
}

/// IdeChatCache (v7 / D4.1) — account-scoped cache of IDE chat transcripts.
/// Stale-while-revalidate: the screen shows the cached transcript immediately
/// then fires a background fetch and upserts on success.
/// Per-user isolation: (id, account_id) composite PK — account A can never
/// read account B's cached IDE chats (AGENTS.md rule 3).
class IdeChatCache extends Table {
  TextColumn get id => text()();
  TextColumn get accountId => text()();
  TextColumn get title => text().nullable()();
  TextColumn get repoKey => text().nullable()();
  TextColumn get transcriptJson => text()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get cachedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id, accountId};
}

/// Install/Deploy Overhaul PRD §2.A1 `installed_targets` — on-device cache of
/// web/APK deploy/install state so Open/Install buttons show instantly on revisit.
/// ACCOUNT-SCOPED: PK is composite `(account_id, repo_full_name, target)` so two
/// users never see each other's deploy state (AGENTS.md rule 3). `target` is
/// 'web' or 'apk' — a user can have both for the same repo. `status` tracks
/// the deployment lifecycle: `live` (deployed and accessible), `expired`
/// (deploy no longer exists, e.g., server-side teardown), or `building`
/// (in-flight). `last_deployed_at` records the successful deploy timestamp;
/// `expires_at` can be set for time-limited deployments. `slug` (web) and
/// `url` (public URL) enable instant "Open" button rendering. `package_id`
/// (apk) holds the server-assigned package identifier.
class InstalledTargets extends Table {
  TextColumn get accountId => text()();
  TextColumn get repoFullName => text()();
  TextColumn get target => text()();
  TextColumn get slug => text().nullable()();
  TextColumn get url => text().nullable()();
  TextColumn get packageId => text().nullable()();
  DateTimeColumn get lastDeployedAt => dateTime().nullable()();
  DateTimeColumn get expiresAt => dateTime().nullable()();
  TextColumn get status =>
      text().withDefault(const Constant('live'))(); // 'live' | 'expired' | 'building'

  @override
  Set<Column> get primaryKey => {accountId, repoFullName, target};
}

/// Background build jobs (PRD §3.B1) — persisted jobs that run after
/// dismissing the build sheet. Account-scoped so users can't see each other's jobs.
class BackgroundJobs extends Table {
  TextColumn get accountId => text()();
  TextColumn get jobId => text()(); // deploy_id or build_id
  TextColumn get kind => text()(); // 'web_deploy' or 'apk_build'
  TextColumn get repoFullName => text()();
  TextColumn get gitProvider => text()();
  TextColumn get ref => text().nullable()();
  TextColumn get moduleDir => text().nullable()();
  DateTimeColumn get startedAt => dateTime()();
  TextColumn get status =>
      text().withDefault(const Constant('running'))(); // 'running' | 'completed' | 'failed'
  TextColumn get url => text().nullable()(); // Final URL on success
  TextColumn get errorReason => text().nullable()(); // Error reason on failure
  DateTimeColumn get completedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {accountId, jobId};
}

@DriftDatabase(
  tables: [
    CacheMeta,
    CacheConversations,
    CacheRepositories,
    CacheEvents,
    CacheProfiles,
    CacheActiveProfile,
    CacheSettings,
    OutboxPrompts,
    LocalModels,
    OfflineProjects,
    OfflineEditRepos,
    LocalConversations,
    LocalEvents,
    IdeChatCache,
    InstalledTargets,
    BackgroundJobs,
  ],
  daos: [
    ConversationsDao,
    RepositoriesDao,
    EventsDao,
    ProfilesDao,
    SettingsDao,
    OutboxDao,
    LocalModelsDao,
    OfflineProjectsDao,
    OfflineEditReposDao,
    LocalConversationsDao,
    LocalEventsDao,
    InstalledTargetsDao,
    BackgroundJobsDao,
  ],
)
class AppDatabase extends _$AppDatabase {
  /// Production constructor opens the on-disk SQLite file under the app-support
  /// directory. Tests pass an in-memory executor (`NativeDatabase.memory()`).
  AppDatabase([QueryExecutor? executor])
      : super(executor ?? _openConnection());

  // Manual DAO getters — drift code generation is blocked by Dart 3.8 analyzer
  // incompatibility (see iter-028/iter-030 notes). These getters provide the
  // same API drift would generate. Remove once drift regeneration works.
  late final ConversationsDao conversationsDao = ConversationsDao(this);
  late final RepositoriesDao repositoriesDao = RepositoriesDao(this);
  late final EventsDao eventsDao = EventsDao(this);
  late final ProfilesDao profilesDao = ProfilesDao(this);
  late final SettingsDao settingsDao = SettingsDao(this);
  late final OutboxDao outboxDao = OutboxDao(this);
  late final LocalModelsDao localModelsDao = LocalModelsDao(this);
  late final OfflineProjectsDao offlineProjectsDao = OfflineProjectsDao(this);
  late final OfflineEditReposDao offlineEditReposDao = OfflineEditReposDao(this);
  late final LocalConversationsDao localConversationsDao = LocalConversationsDao(this);
  late final LocalEventsDao localEventsDao = LocalEventsDao(this);
  late final IdeChatCacheDao ideChatCacheDao = IdeChatCacheDao(this);

  @override
  int get schemaVersion => 9;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          await m.createAll();
          await _createIndexes();
        },
        onUpgrade: (m, from, to) async {
          // v1 (T-C1) shipped `cache_meta` only. v2 (T-C3) adds the §4.4
          // content tables. No release shipped v1, but migrate cleanly anyway.
          if (from < 2) {
            await m.createTable(cacheConversations);
            await m.createTable(cacheRepositories);
            await m.createTable(cacheEvents);
            await m.createTable(cacheProfiles);
            await m.createTable(cacheActiveProfile);
            await m.createTable(cacheSettings);
            await m.createTable(outboxPrompts);
            await _createIndexes();
          }
          // v3 (Offline-Ask T-L2) adds the device-global `local_models`
          // registry. No account-scoped data, no index needed (PK lookup only).
          if (from < 3) {
            await m.createTable(localModels);
          }
          // v4 (Offline-Ask T-L7b) adds the account-scoped `offline_projects`
          // registry. Account-scoped reads ⇒ an `account_id` index (idempotent).
          if (from < 4) {
            await m.createTable(offlineProjects);
            await customStatement(
              'CREATE INDEX IF NOT EXISTS idx_offline_projects_account '
              'ON offline_projects (account_id)',
            );
          }
          // v5 (Offline-Ask T-L6 / PRD §4.7) adds the account-scoped local-chat
          // persistence tables (`local_conversations` + `local_events`).
          // Account-scoped reads ⇒ `account_id`(+conv/seq) indexes (idempotent).
          if (from < 5) {
            await m.createTable(localConversations);
            await m.createTable(localEvents);
            await customStatement(
              'CREATE INDEX IF NOT EXISTS idx_local_conv_account_updated '
              'ON local_conversations (account_id, updated_at DESC)',
            );
            await customStatement(
              'CREATE INDEX IF NOT EXISTS idx_local_events_account_conv_seq '
              'ON local_events (account_id, conversation_id, seq)',
            );
          }
          // v6 (Hybrid Local-EDIT T-H1) adds the account-scoped
          // `offline_edit_repos` working-copy registry. Account-scoped reads ⇒
          // an `account_id` index (idempotent).
          if (from < 6) {
            await m.createTable(offlineEditRepos);
            await customStatement(
              'CREATE INDEX IF NOT EXISTS idx_offline_edit_repos_account '
              'ON offline_edit_repos (account_id)',
            );
          }
          // v7 (D4.1) adds the account-scoped `ide_chat_cache` transcript cache.
          // Account-scoped reads (AGENTS.md rule 3) ⇒ an `account_id` index.
          if (from < 7) {
            await m.createTable(ideChatCache);
            await customStatement(
              'CREATE INDEX IF NOT EXISTS idx_ide_chat_cache_account '
              'ON ide_chat_cache (account_id)',
            );
          }
          // v8 (Install/Deploy Overhaul PRD §2.A1) adds the account-scoped
          // `installed_targets` deploy/install-state cache. Account-scoped reads
          // ⇒ an `account_id` index (idempotent).
          // NOTE: this PRD originally shipped this table as v7; renumbered to v8
          // at merge time because v7 was already taken by `ide_chat_cache`
          // (D4.1 local-llm-offline merge). Distinct version branches keep both
          // upgrade paths correct for existing installs.
          if (from < 8) {
            await m.createTable(installedTargets);
            await customStatement(
              'CREATE INDEX IF NOT EXISTS idx_installed_targets_account '
              'ON installed_targets (account_id)',
            );
          }
          // v9 (Install/Deploy Overhaul PRD §3.B1) adds the account-scoped
          // `background_jobs` table — persisted build/deploy jobs that keep
          // running after the sheet is dismissed. Account-scoped reads ⇒ an
          // `account_id` index (idempotent). Renumbered from v8 at merge time
          // (see installed_targets note above).
          if (from < 9) {
            await m.createTable(backgroundJobs);
            await customStatement(
              'CREATE INDEX IF NOT EXISTS idx_background_jobs_account '
              'ON background_jobs (account_id)',
            );
          }
        },
      );

  /// PRD §4.4 indexes. Created with `IF NOT EXISTS` so onCreate/onUpgrade are
  /// both idempotent.
  Future<void> _createIndexes() async {
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_conv_account_updated '
      'ON cache_conversations (account_id, last_updated_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_conv_account_repo '
      'ON cache_conversations (account_id, selected_repository)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_repo_account '
      'ON cache_repositories (account_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_events_account_conv_seq '
      'ON cache_events (account_id, conversation_id, seq)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_outbox_account_created '
      'ON outbox_prompts (account_id, created_at)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_offline_projects_account '
      'ON offline_projects (account_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_offline_edit_repos_account '
      'ON offline_edit_repos (account_id)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_conv_account_updated '
      'ON local_conversations (account_id, updated_at DESC)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_local_events_account_conv_seq '
      'ON local_events (account_id, conversation_id, seq)',
    );
    await customStatement(
      'CREATE INDEX IF NOT EXISTS idx_installed_targets_account '
      'ON installed_targets (account_id)',
    );
  }

  /// Opens the cache DB lazily on a `path_provider` app-support path. Using
  /// app-support (not documents/temp) keeps the cache out of iCloud/user-visible
  /// storage and lets the OS reclaim it under pressure.
  static QueryExecutor _openConnection() {
    return LazyDatabase(() async {
      final dir = await getApplicationSupportDirectory();
      // iOS + Android (the only platforms we ship) are both POSIX, so a literal
      // '/' join avoids pulling in the `path` package as a direct dependency.
      final file = File('${dir.path}/pockethands_cache.sqlite');
      return NativeDatabase.createInBackground(file);
    });
  }
}

/// Conversations cache DAO. Every read/delete is `WHERE account_id = ?`
/// (AGENTS.md rule 3). Repositories (T-C5) write through [upsert] and watch via
/// [watchForAccount].
@DriftAccessor(tables: [CacheConversations])
class ConversationsDao extends DatabaseAccessor<AppDatabase>
    with _$ConversationsDaoMixin {
  ConversationsDao(super.db);

  Future<void> upsert(CacheConversationsCompanion row) =>
      into(cacheConversations).insertOnConflictUpdate(row);

  Future<void> upsertAll(Iterable<CacheConversationsCompanion> rows) =>
      batch((b) => b.insertAllOnConflictUpdate(cacheConversations, rows.toList()));

  /// Most-recent-first, scoped to [accountId].
  Future<List<CacheConversation>> getForAccount(String accountId) =>
      (select(cacheConversations)
            ..where((t) => t.accountId.equals(accountId))
            ..orderBy([
              (t) => OrderingTerm(
                    expression: t.lastUpdatedAt,
                    mode: OrderingMode.desc,
                  ),
            ]))
          .get();

  /// Reactive variant for SWR widgets (T-C5).
  Stream<List<CacheConversation>> watchForAccount(String accountId) =>
      (select(cacheConversations)
            ..where((t) => t.accountId.equals(accountId))
            ..orderBy([
              (t) => OrderingTerm(
                    expression: t.lastUpdatedAt,
                    mode: OrderingMode.desc,
                  ),
            ]))
          .watch();

  Future<List<CacheConversation>> getForRepository(
    String accountId,
    String selectedRepository,
  ) =>
      (select(cacheConversations)
            ..where((t) =>
                t.accountId.equals(accountId) &
                t.selectedRepository.equals(selectedRepository))
            ..orderBy([
              (t) => OrderingTerm(
                    expression: t.lastUpdatedAt,
                    mode: OrderingMode.desc,
                  ),
            ]))
          .get();

  Future<int> deleteForAccount(String accountId) =>
      (delete(cacheConversations)..where((t) => t.accountId.equals(accountId)))
          .go();
}

/// Repositories cache DAO — `WHERE account_id = ?` baked in.
@DriftAccessor(tables: [CacheRepositories])
class RepositoriesDao extends DatabaseAccessor<AppDatabase>
    with _$RepositoriesDaoMixin {
  RepositoriesDao(super.db);

  Future<void> upsert(CacheRepositoriesCompanion row) =>
      into(cacheRepositories).insertOnConflictUpdate(row);

  Future<void> upsertAll(Iterable<CacheRepositoriesCompanion> rows) =>
      batch((b) => b.insertAllOnConflictUpdate(cacheRepositories, rows.toList()));

  Future<List<CacheRepository>> getForAccount(String accountId) =>
      (select(cacheRepositories)..where((t) => t.accountId.equals(accountId)))
          .get();

  Stream<List<CacheRepository>> watchForAccount(String accountId) =>
      (select(cacheRepositories)..where((t) => t.accountId.equals(accountId)))
          .watch();

  Future<int> deleteForAccount(String accountId) =>
      (delete(cacheRepositories)..where((t) => t.accountId.equals(accountId)))
          .go();
}

/// Events (transcript) cache DAO — `WHERE account_id = ?` baked in.
@DriftAccessor(tables: [CacheEvents])
class EventsDao extends DatabaseAccessor<AppDatabase> with _$EventsDaoMixin {
  EventsDao(super.db);

  Future<void> upsert(CacheEventsCompanion row) =>
      into(cacheEvents).insertOnConflictUpdate(row);

  Future<void> upsertAll(Iterable<CacheEventsCompanion> rows) =>
      batch((b) => b.insertAllOnConflictUpdate(cacheEvents, rows.toList()));

  /// Transcript for one conversation, ordered by `seq`, scoped to [accountId].
  Future<List<CacheEvent>> getForConversation(
    String accountId,
    String conversationId,
  ) =>
      (select(cacheEvents)
            ..where((t) =>
                t.accountId.equals(accountId) &
                t.conversationId.equals(conversationId))
            ..orderBy([(t) => OrderingTerm(expression: t.seq)]))
          .get();

  Stream<List<CacheEvent>> watchForConversation(
    String accountId,
    String conversationId,
  ) =>
      (select(cacheEvents)
            ..where((t) =>
                t.accountId.equals(accountId) &
                t.conversationId.equals(conversationId))
            ..orderBy([(t) => OrderingTerm(expression: t.seq)]))
          .watch();

  Future<int> deleteForAccount(String accountId) =>
      (delete(cacheEvents)..where((t) => t.accountId.equals(accountId))).go();
}

/// Profiles + active-profile cache DAO — `WHERE account_id = ?` baked in.
@DriftAccessor(tables: [CacheProfiles, CacheActiveProfile])
class ProfilesDao extends DatabaseAccessor<AppDatabase>
    with _$ProfilesDaoMixin {
  ProfilesDao(super.db);

  Future<void> upsert(CacheProfilesCompanion row) =>
      into(cacheProfiles).insertOnConflictUpdate(row);

  Future<void> upsertAll(Iterable<CacheProfilesCompanion> rows) =>
      batch((b) => b.insertAllOnConflictUpdate(cacheProfiles, rows.toList()));

  Future<List<CacheProfile>> getForAccount(String accountId) =>
      (select(cacheProfiles)..where((t) => t.accountId.equals(accountId))).get();

  Future<void> setActiveProfile(String accountId, String name) =>
      into(cacheActiveProfile).insertOnConflictUpdate(
        CacheActiveProfileCompanion(
          accountId: Value(accountId),
          name: Value(name),
        ),
      );

  Future<String?> getActiveProfile(String accountId) async {
    final row = await (select(cacheActiveProfile)
          ..where((t) => t.accountId.equals(accountId)))
        .getSingleOrNull();
    return row?.name;
  }

  Future<int> deleteForAccount(String accountId) async {
    final n = await (delete(cacheProfiles)
          ..where((t) => t.accountId.equals(accountId)))
        .go();
    await (delete(cacheActiveProfile)
          ..where((t) => t.accountId.equals(accountId)))
        .go();
    return n;
  }
}

/// Settings blob cache DAO — `WHERE account_id = ?` baked in.
@DriftAccessor(tables: [CacheSettings])
class SettingsDao extends DatabaseAccessor<AppDatabase>
    with _$SettingsDaoMixin {
  SettingsDao(super.db);

  Future<void> put(CacheSettingsCompanion row) =>
      into(cacheSettings).insertOnConflictUpdate(row);

  Future<String?> getValue(String accountId, String key) async {
    final row = await (select(cacheSettings)
          ..where((t) => t.accountId.equals(accountId) & t.key.equals(key)))
        .getSingleOrNull();
    return row?.rawJson;
  }

  Future<List<CacheSetting>> getForAccount(String accountId) =>
      (select(cacheSettings)..where((t) => t.accountId.equals(accountId))).get();

  Future<int> deleteForAccount(String accountId) =>
      (delete(cacheSettings)..where((t) => t.accountId.equals(accountId))).go();
}

/// Offline outbox DAO — `WHERE account_id = ?` baked in; drains oldest-first.
@DriftAccessor(tables: [OutboxPrompts])
class OutboxDao extends DatabaseAccessor<AppDatabase> with _$OutboxDaoMixin {
  OutboxDao(super.db);

  Future<int> enqueue(OutboxPromptsCompanion row) =>
      into(outboxPrompts).insert(row);

  /// Oldest-first (FIFO) drain order, scoped to [accountId].
  Future<List<OutboxPrompt>> getForAccount(String accountId) =>
      (select(outboxPrompts)
            ..where((t) => t.accountId.equals(accountId))
            ..orderBy([(t) => OrderingTerm(expression: t.id)]))
          .get();

  Future<void> delete_(int id) =>
      (delete(outboxPrompts)..where((t) => t.id.equals(id))).go();

  /// Record a failed flush attempt (T-C9): set the absolute [attempts] count
  /// and the [error] string for diagnostics/backoff. The flusher passes
  /// `row.attempts + 1` so the count climbs by one per failed drain. The row
  /// stays queued (never deleted on failure) so a later drain retries it.
  Future<void> markFailure(int id, int attempts, String? error) =>
      (update(outboxPrompts)..where((t) => t.id.equals(id))).write(
        OutboxPromptsCompanion(
          attempts: Value(attempts),
          lastError: Value(error),
        ),
      );

  Future<int> deleteForAccount(String accountId) =>
      (delete(outboxPrompts)..where((t) => t.accountId.equals(accountId))).go();
}

/// On-device model registry DAO (Offline-Ask T-L2). **Device-global** — there
/// is deliberately NO `account_id` filter here (a downloaded model file is not
/// user data; PRD §2). A row exists only for a fully-downloaded, sha256-verified
/// model, so [count]/[all] answer "what can run offline". The Model Manager
/// writes through [upsert] on verified completion and removes via [remove] on
/// delete-to-reclaim.
@DriftAccessor(tables: [LocalModels])
class LocalModelsDao extends DatabaseAccessor<AppDatabase>
    with _$LocalModelsDaoMixin {
  LocalModelsDao(super.db);

  Future<void> upsert(LocalModelsCompanion row) =>
      into(localModels).insertOnConflictUpdate(row);

  Future<List<LocalModel>> all() => select(localModels).get();

  /// Reactive variant so the Model Manager / "offline ask available" flag react
  /// to download completion + deletion without manual refresh.
  Stream<List<LocalModel>> watchAll() => select(localModels).watch();

  Future<LocalModel?> getById(String id) =>
      (select(localModels)..where((t) => t.id.equals(id))).getSingleOrNull();

  /// True once ≥1 model is downloaded ⇒ the offline-ask lane is available
  /// (tracker box #1's "≥1 model downloaded ⇒ offline ask available").
  Future<int> count() async {
    final rows = await select(localModels).get();
    return rows.length;
  }

  Future<int> remove(String id) =>
      (delete(localModels)..where((t) => t.id.equals(id))).go();
}

/// Per-project offline-files registry DAO (Offline-Ask T-L7b). ACCOUNT-SCOPED:
/// every read/delete is `WHERE account_id = ?` (AGENTS.md rule 3) so account A
/// never sees account B's offline projects. The Model/Offline file service
/// writes through [upsert] after materializing the mirror and clears rows via
/// [remove] on toggle-off / eviction.
@DriftAccessor(tables: [OfflineProjects])
class OfflineProjectsDao extends DatabaseAccessor<AppDatabase>
    with _$OfflineProjectsDaoMixin {
  OfflineProjectsDao(super.db);

  Future<void> upsert(OfflineProjectsCompanion row) =>
      into(offlineProjects).insertOnConflictUpdate(row);

  /// All offline projects for [accountId] (the "what's available offline" list).
  Future<List<OfflineProject>> getForAccount(String accountId) =>
      (select(offlineProjects)..where((t) => t.accountId.equals(accountId)))
          .get();

  /// Reactive variant so the Project screen toggle reflects sync completion /
  /// eviction without a manual refresh (T-L7c builds on this).
  Stream<List<OfflineProject>> watchForAccount(String accountId) =>
      (select(offlineProjects)..where((t) => t.accountId.equals(accountId)))
          .watch();

  /// One project's row, account-fenced. `null` if [repoKey] isn't offline for
  /// [accountId].
  Future<OfflineProject?> getByKey(String accountId, String repoKey) =>
      (select(offlineProjects)
            ..where((t) =>
                t.accountId.equals(accountId) & t.repoKey.equals(repoKey)))
          .getSingleOrNull();

  /// Remove a single project's row, account-fenced (toggle-off / eviction).
  Future<int> remove(String accountId, String repoKey) =>
      (delete(offlineProjects)
            ..where((t) =>
                t.accountId.equals(accountId) & t.repoKey.equals(repoKey)))
          .go();

  Future<int> deleteForAccount(String accountId) =>
      (delete(offlineProjects)..where((t) => t.accountId.equals(accountId)))
          .go();
}

/// Offline-EDIT working-copy registry DAO (Hybrid Local-EDIT T-H1). ACCOUNT-SCOPED:
/// every read/delete is `WHERE account_id = ?` (AGENTS.md rule 3 / PRD §6.5) so
/// account A never sees account B's downloaded-for-edit repo. [EditRepoService]
/// writes through [upsert] after a checkout and clears rows via [remove] on
/// "Remove offline copy".
@DriftAccessor(tables: [OfflineEditRepos])
class OfflineEditReposDao extends DatabaseAccessor<AppDatabase>
    with _$OfflineEditReposDaoMixin {
  OfflineEditReposDao(super.db);

  Future<void> upsert(OfflineEditReposCompanion row) =>
      into(offlineEditRepos).insertOnConflictUpdate(row);

  /// All downloaded-for-edit repos for [accountId] (the "available offline to
  /// edit" list).
  Future<List<OfflineEditRepo>> getForAccount(String accountId) =>
      (select(offlineEditRepos)..where((t) => t.accountId.equals(accountId)))
          .get();

  /// Reactive variant so the project surface reflects checkout completion /
  /// removal without a manual refresh (later tasks build on this).
  Stream<List<OfflineEditRepo>> watchForAccount(String accountId) =>
      (select(offlineEditRepos)..where((t) => t.accountId.equals(accountId)))
          .watch();

  /// One repo's row, account-fenced. `null` if [repoKey] isn't downloaded for
  /// edit under [accountId].
  Future<OfflineEditRepo?> getByKey(String accountId, String repoKey) =>
      (select(offlineEditRepos)
            ..where((t) =>
                t.accountId.equals(accountId) & t.repoKey.equals(repoKey)))
          .getSingleOrNull();

  /// Remove a single repo's row, account-fenced ("Remove offline copy").
  Future<int> remove(String accountId, String repoKey) =>
      (delete(offlineEditRepos)
            ..where((t) =>
                t.accountId.equals(accountId) & t.repoKey.equals(repoKey)))
          .go();

  Future<int> deleteForAccount(String accountId) =>
      (delete(offlineEditRepos)..where((t) => t.accountId.equals(accountId)))
          .go();
}

/// Local-chat conversations DAO (Offline-Ask T-L6 / PRD §4.7). ACCOUNT-SCOPED:
/// every read/delete is `WHERE account_id = ?` (AGENTS.md rule 3 / G8) so account
/// A never sees account B's local chats. Writes through [upsert]; the chat-list
/// repository reads via [getForAccount]/[watchForAccount] (most-recent-first) to
/// union local chats into the list. Deliberately holds NO sync/outbox path — a
/// local conversation lives only here, never in [CacheConversations] (PRD N3).
@DriftAccessor(tables: [LocalConversations])
class LocalConversationsDao extends DatabaseAccessor<AppDatabase>
    with _$LocalConversationsDaoMixin {
  LocalConversationsDao(super.db);

  Future<void> upsert(LocalConversationsCompanion row) =>
      into(localConversations).insertOnConflictUpdate(row);

  /// Most-recently-updated-first, scoped to [accountId].
  Future<List<LocalConversation>> getForAccount(String accountId) =>
      (select(localConversations)
            ..where((t) => t.accountId.equals(accountId))
            ..orderBy([
              (t) => OrderingTerm(
                    expression: t.updatedAt,
                    mode: OrderingMode.desc,
                  ),
            ]))
          .get();

  /// Reactive variant so the chat list reflects new/updated local chats without
  /// a manual refresh (parallels [ConversationsDao.watchForAccount]).
  Stream<List<LocalConversation>> watchForAccount(String accountId) =>
      (select(localConversations)
            ..where((t) => t.accountId.equals(accountId))
            ..orderBy([
              (t) => OrderingTerm(
                    expression: t.updatedAt,
                    mode: OrderingMode.desc,
                  ),
            ]))
          .watch();

  /// One conversation, account-fenced. `null` if [id] isn't [accountId]'s.
  Future<LocalConversation?> getById(String accountId, String id) =>
      (select(localConversations)
            ..where((t) => t.accountId.equals(accountId) & t.id.equals(id)))
          .getSingleOrNull();

  /// Remove one conversation row, account-fenced. (Its events are removed via
  /// [LocalEventsDao.deleteForConversation].)
  Future<int> remove(String accountId, String id) =>
      (delete(localConversations)
            ..where((t) => t.accountId.equals(accountId) & t.id.equals(id)))
          .go();

  Future<int> deleteForAccount(String accountId) =>
      (delete(localConversations)..where((t) => t.accountId.equals(accountId)))
          .go();
}

/// Local-chat transcript DAO (Offline-Ask T-L6 / PRD §4.7). ACCOUNT-SCOPED;
/// transcript reads are ordered by `seq` within a conversation. Parallels
/// [EventsDao] but over the never-synced [LocalEvents] table.
@DriftAccessor(tables: [LocalEvents])
class LocalEventsDao extends DatabaseAccessor<AppDatabase>
    with _$LocalEventsDaoMixin {
  LocalEventsDao(super.db);

  Future<void> upsert(LocalEventsCompanion row) =>
      into(localEvents).insertOnConflictUpdate(row);

  Future<void> upsertAll(Iterable<LocalEventsCompanion> rows) =>
      batch((b) => b.insertAllOnConflictUpdate(localEvents, rows.toList()));

  /// Transcript for one local conversation, ordered by `seq`, scoped to
  /// [accountId] (hydrate-on-reopen reads this).
  Future<List<LocalEvent>> getForConversation(
    String accountId,
    String conversationId,
  ) =>
      (select(localEvents)
            ..where((t) =>
                t.accountId.equals(accountId) &
                t.conversationId.equals(conversationId))
            ..orderBy([(t) => OrderingTerm(expression: t.seq)]))
          .get();

  Stream<List<LocalEvent>> watchForConversation(
    String accountId,
    String conversationId,
  ) =>
      (select(localEvents)
            ..where((t) =>
                t.accountId.equals(accountId) &
                t.conversationId.equals(conversationId))
            ..orderBy([(t) => OrderingTerm(expression: t.seq)]))
          .watch();

  Future<int> deleteForConversation(
    String accountId,
    String conversationId,
  ) =>
      (delete(localEvents)
            ..where((t) =>
                t.accountId.equals(accountId) &
                t.conversationId.equals(conversationId)))
          .go();

  Future<int> deleteForAccount(String accountId) =>
      (delete(localEvents)..where((t) => t.accountId.equals(accountId))).go();
}

/// Install/Deploy-state cache DAO (Install/Deploy Overhaul PRD §2.A1).
/// ACCOUNT-SCOPED: every read/delete is `WHERE account_id = ?` (AGENTS.md rule 3)
/// so account A never sees account B's deploy/install state. The install/deploy
/// surface writes through [upsert] on a successful deploy/build and reads via
/// [getForRepo]/[watchForRepo] to render the Open/Install button INSTANTLY on
/// revisit, then silently revalidates. [getLive] returns only non-expired rows
/// so an [expire]d deploy never renders a live Open button.
@DriftAccessor(tables: [InstalledTargets])
class InstalledTargetsDao extends DatabaseAccessor<AppDatabase>
    with _$InstalledTargetsDaoMixin {
  InstalledTargetsDao(super.db);

  Future<void> upsert(InstalledTargetsCompanion row) =>
      into(installedTargets).insertOnConflictUpdate(row);

  /// All install/deploy rows for [accountId] (account-fenced).
  Future<List<InstalledTarget>> getForAccount(String accountId) =>
      (select(installedTargets)..where((t) => t.accountId.equals(accountId)))
          .get();

  /// All install/deploy rows for one repo, account-fenced (web + apk).
  Future<List<InstalledTarget>> getForRepo(
    String accountId,
    String repoFullName,
  ) =>
      (select(installedTargets)
            ..where((t) =>
                t.accountId.equals(accountId) &
                t.repoFullName.equals(repoFullName)))
          .get();

  /// Reactive variant so the install/deploy button reflects deploy completion /
  /// expiry without a manual refresh (A2 hydrates from this).
  Stream<List<InstalledTarget>> watchForRepo(
    String accountId,
    String repoFullName,
  ) =>
      (select(installedTargets)
            ..where((t) =>
                t.accountId.equals(accountId) &
                t.repoFullName.equals(repoFullName)))
          .watch();

  /// Reactive single live web row for one repo, account-fenced.
  Stream<InstalledTarget?> watchInstalledTarget(
    String accountId,
    String repoFullName,
  ) =>
      (select(installedTargets)
            ..where((t) =>
                t.accountId.equals(accountId) &
                t.repoFullName.equals(repoFullName) &
                t.target.equals('web') &
                t.status.equals('live')))
          .watchSingleOrNull();

  /// One (repo, target) row, account-fenced. `null` if not installed/deployed.
  Future<InstalledTarget?> getByTarget(
    String accountId,
    String repoFullName,
    String target,
  ) =>
      (select(installedTargets)
            ..where((t) =>
                t.accountId.equals(accountId) &
                t.repoFullName.equals(repoFullName) &
                t.target.equals(target)))
          .getSingleOrNull();

  /// A live (status='live' AND not past `expires_at`) row for one (repo,
  /// target), or `null`. Drives the "show Open instantly" decision — an expired
  /// or torn-down deploy must NOT render a live Open button (A2 revalidate flips
  /// it back to Install).
  Future<InstalledTarget?> getLive(
    String accountId,
    String repoFullName,
    String target, {
    DateTime? now,
  }) async {
    final row = await getByTarget(accountId, repoFullName, target);
    if (row == null) return null;
    if (row.status != 'live') return null;
    final expiry = row.expiresAt;
    if (expiry != null && !expiry.isAfter(now ?? DateTime.now())) return null;
    return row;
  }

  /// Mark one (repo, target) as expired (server teardown / revalidate miss) so a
  /// later read renders Install, not Open. Account-fenced.
  Future<int> expire(
    String accountId,
    String repoFullName,
    String target,
  ) =>
      (update(installedTargets)
            ..where((t) =>
                t.accountId.equals(accountId) &
                t.repoFullName.equals(repoFullName) &
                t.target.equals(target)))
          .write(const InstalledTargetsCompanion(status: Value('expired')));

  /// Remove one (repo, target) row, account-fenced.
  Future<int> remove(
    String accountId,
    String repoFullName,
    String target,
  ) =>
      (delete(installedTargets)
            ..where((t) =>
                t.accountId.equals(accountId) &
                t.repoFullName.equals(repoFullName) &
                t.target.equals(target)))
          .go();

  Future<int> deleteForAccount(String accountId) =>
      (delete(installedTargets)..where((t) => t.accountId.equals(accountId)))
          .go();
}

/// DAO for background build/deploy jobs (PRD §3.B1).
@DriftAccessor(tables: [BackgroundJobs])
class BackgroundJobsDao extends DatabaseAccessor<AppDatabase>
    with _$BackgroundJobsDaoMixin {
  BackgroundJobsDao(super.db);

  /// Insert or update a background job (account-fenced).
  Future<void> upsert(BackgroundJobsCompanion row) =>
      into(backgroundJobs).insertOnConflictUpdate(row);

  /// Get all running jobs for an account (B2 indicator uses this).
  Future<List<BackgroundJob>> getRunningJobs(String accountId) =>
      (select(backgroundJobs)
            ..where((j) =>
                j.accountId.equals(accountId) & j.status.equals('running')))
          .get();

  /// Watch running jobs for an account/repo (B2 app-bar indicator).
  Stream<List<BackgroundJob>> watchRunningJobsForRepo(
    String accountId,
    String repoFullName,
  ) =>
      (select(backgroundJobs)
            ..where((j) =>
                j.accountId.equals(accountId) &
                j.repoFullName.equals(repoFullName) &
                j.status.equals('running'))
            ..orderBy([(j) => OrderingTerm.desc(j.startedAt)]))
          .watch();

  /// Get a specific job by ID (for re-opening the sheet).
  Future<BackgroundJob?> getById(String accountId, String jobId) =>
      (select(backgroundJobs)
            ..where((j) =>
                j.accountId.equals(accountId) & j.jobId.equals(jobId)))
          .getSingleOrNull();

  /// Mark a job as completed with final URL.
  Future<int> markCompleted(
    String accountId,
    String jobId,
    String url,
  ) =>
      (update(backgroundJobs)
            ..where((j) =>
                j.accountId.equals(accountId) & j.jobId.equals(jobId)))
          .write(BackgroundJobsCompanion(
            status: const Value('completed'),
            url: Value(url),
            completedAt: Value(DateTime.now()),
          ));

  /// Mark a job as failed with error reason.
  Future<int> markFailed(
    String accountId,
    String jobId,
    String errorReason,
  ) =>
      (update(backgroundJobs)
            ..where((j) =>
                j.accountId.equals(accountId) & j.jobId.equals(jobId)))
          .write(BackgroundJobsCompanion(
            status: const Value('failed'),
            errorReason: Value(errorReason),
            completedAt: Value(DateTime.now()),
          ));

  /// Delete a job (after user dismisses the result dialog).
  Future<int> remove(String accountId, String jobId) =>
      (delete(backgroundJobs)
            ..where((j) =>
                j.accountId.equals(accountId) & j.jobId.equals(jobId)))
          .go();

  /// Delete all jobs for an account (logout cleanup).
  Future<int> deleteForAccount(String accountId) =>
      (delete(backgroundJobs)..where((j) => j.accountId.equals(accountId)))
          .go();
}

/// IDE-chat transcript cache DAO (D4.1). ACCOUNT-SCOPED: every read/delete is
/// `WHERE account_id = ?` (AGENTS.md rule 3) so account A can never read
/// account B's cached IDE transcripts. Powers the stale-while-revalidate
/// "Continue in GoCode loads instantly + works offline" flow: the viewer shows
/// the cached transcript immediately, then a background fetch upserts the fresh
/// copy. Composite PK `(id, account_id)` so the same external chat id under two
/// accounts is two distinct rows.
@DriftAccessor(tables: [IdeChatCache])
class IdeChatCacheDao extends DatabaseAccessor<AppDatabase>
    with _$IdeChatCacheDaoMixin {
  IdeChatCacheDao(super.db);

  /// Insert or replace a cached transcript (account-fenced).
  Future<void> upsert(IdeChatCacheCompanion row) =>
      into(ideChatCache).insertOnConflictUpdate(row);

  /// One cached transcript by external chat id, account-fenced. `null` when not
  /// cached for [accountId] (first open / evicted).
  Future<IdeChatCacheData?> getById(String accountId, String id) =>
      (select(ideChatCache)
            ..where((t) => t.accountId.equals(accountId) & t.id.equals(id)))
          .getSingleOrNull();

  /// All cached transcripts for [accountId], most-recently-updated first.
  Future<List<IdeChatCacheData>> getForAccount(String accountId) =>
      (select(ideChatCache)
            ..where((t) => t.accountId.equals(accountId))
            ..orderBy([
              (t) => OrderingTerm(
                    expression: t.updatedAt,
                    mode: OrderingMode.desc,
                  ),
            ]))
          .get();

  /// Remove one cached transcript, account-fenced ("delete my synced chats" /
  /// eviction).
  Future<int> remove(String accountId, String id) =>
      (delete(ideChatCache)
            ..where((t) => t.accountId.equals(accountId) & t.id.equals(id)))
          .go();

  /// Delete all cached transcripts for an account (logout cleanup).
  Future<int> deleteForAccount(String accountId) =>
      (delete(ideChatCache)..where((t) => t.accountId.equals(accountId))).go();
}
