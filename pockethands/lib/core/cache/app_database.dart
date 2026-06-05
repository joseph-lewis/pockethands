// Offline cache database (PRD §4.1 — Issue #14, Offline Cache / Local-First).
//
// T-C1 lays the foundation ONLY: a single `cache_meta` key/value table so we can
// prove the native sqlite3 dependency builds on iOS + Android before any feature
// tables (conversations, repositories, events, profiles, settings, outbox — added
// in T-C3 per PRD §4.4) land. Nothing in the app reads or writes this yet.
//
// IMPORTANT (AGENTS.md rule 2 / PRD §3): this database holds ONLY already-rendered
// content the signed-in user is authorised to see. NO secrets (JWTs, OAuth tokens,
// API keys) ever go here — those stay in `flutter_secure_storage`.
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path_provider/path_provider.dart';

part 'app_database.g.dart';

/// Generic key/value scratch table. T-C1 ships this alone as the build-gate
/// smoke table; later tasks add the real per-account cache tables (PRD §4.4).
///
/// `updatedAt` lets future eviction logic (T-C10 TTL/LRU) reason about freshness.
class CacheMeta extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();
  DateTimeColumn get updatedAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {key};
}

@DriftDatabase(tables: [CacheMeta])
class AppDatabase extends _$AppDatabase {
  /// Production constructor opens the on-disk SQLite file under the app-support
  /// directory. Tests pass an in-memory executor (`NativeDatabase.memory()`).
  AppDatabase([QueryExecutor? executor])
      : super(executor ?? _openConnection());

  @override
  int get schemaVersion => 1;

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
