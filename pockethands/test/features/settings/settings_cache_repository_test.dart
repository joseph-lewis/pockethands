// T-C7a unit tests for [SettingsCacheRepository] — the generic settings-blob
// store (PRD §4.4 / §5 T-C7). Uses an in-memory drift database, so it's fast and
// hermetic. Proves the untyped JSON-blob read/write seam AND the safety
// invariants: per-account isolation, never-wipe-on-null, null-scope no-op, both
// object (Map) and collection (List) blob shapes, and the structured-key
// builders in [SettingsCacheKeys].
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/settings/settings_cache_repository.dart';

const accountA = 'github:111';
const accountB = 'github:222';

void main() {
  late AppDatabase db;
  late SettingsCacheRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = SettingsCacheRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  test('write then read round-trips a Map blob', () async {
    await repo.writeBlob(
      scope: accountA,
      key: SettingsCacheKeys.systemPrompt,
      value: {'prompt': 'be concise', 'enabled': true},
    );
    final back =
        await repo.readBlob(scope: accountA, key: SettingsCacheKeys.systemPrompt);
    expect(back, {'prompt': 'be concise', 'enabled': true});
  });

  test('write then read round-trips a List blob (e.g. the MCP list)', () async {
    await repo.writeBlob(
      scope: accountA,
      key: SettingsCacheKeys.mcpGlobal,
      value: [
        {'name': 'sentinel'},
        {'name': 'obsidian'},
      ],
    );
    final back =
        await repo.readBlob(scope: accountA, key: SettingsCacheKeys.mcpGlobal);
    expect(back, isA<List<dynamic>>());
    expect((back as List).length, 2);
    expect(back.first['name'], 'sentinel');
  });

  test('cold cache returns null (no blob written yet)', () async {
    final back = await repo.readBlob(
      scope: accountA,
      key: SettingsCacheKeys.rulesGlobal,
    );
    expect(back, isNull);
  });

  test('a null value is a no-op and never wipes a good cached blob', () async {
    await repo.writeBlob(
      scope: accountA,
      key: SettingsCacheKeys.globalProjectSettings,
      value: {'k': 'v'},
    );
    // A failed/offline fetch would pass null — must leave the cache intact.
    await repo.writeBlob(
      scope: accountA,
      key: SettingsCacheKeys.globalProjectSettings,
      value: null,
    );
    final back = await repo.readBlob(
      scope: accountA,
      key: SettingsCacheKeys.globalProjectSettings,
    );
    expect(back, {'k': 'v'});
  });

  test('overwriting an existing key replaces the blob', () async {
    final key = SettingsCacheKeys.project('acme/widgets');
    await repo.writeBlob(scope: accountA, key: key, value: {'v': 1});
    await repo.writeBlob(scope: accountA, key: key, value: {'v': 2});
    final back = await repo.readBlob(scope: accountA, key: key);
    expect(back, {'v': 2});
  });

  test('per-account isolation: account B never reads account A blobs', () async {
    await repo.writeBlob(
      scope: accountA,
      key: SettingsCacheKeys.systemPrompt,
      value: {'who': 'A'},
    );
    await repo.writeBlob(
      scope: accountB,
      key: SettingsCacheKeys.systemPrompt,
      value: {'who': 'B'},
    );

    final a =
        await repo.readBlob(scope: accountA, key: SettingsCacheKeys.systemPrompt);
    final b =
        await repo.readBlob(scope: accountB, key: SettingsCacheKeys.systemPrompt);
    expect(a, {'who': 'A'});
    expect(b, {'who': 'B'});
  });

  test('null scope is a pure no-op for both read and write', () async {
    await repo.writeBlob(
      scope: null,
      key: SettingsCacheKeys.systemPrompt,
      value: {'who': 'nobody'},
    );
    // Nothing was written under any account.
    final rows = await db.settingsDao.getForAccount(accountA);
    expect(rows, isEmpty);

    final back =
        await repo.readBlob(scope: null, key: SettingsCacheKeys.systemPrompt);
    expect(back, isNull);
  });

  test('per-key isolation: different structured keys do not collide', () async {
    await repo.writeBlob(
      scope: accountA,
      key: SettingsCacheKeys.notify('acme/widgets'),
      value: {'scope': 'project'},
    );
    await repo.writeBlob(
      scope: accountA,
      key: SettingsCacheKeys.notify('global'),
      value: {'scope': 'global'},
    );

    final project = await repo.readBlob(
      scope: accountA,
      key: SettingsCacheKeys.notify('acme/widgets'),
    );
    final global = await repo.readBlob(
      scope: accountA,
      key: SettingsCacheKeys.notify('global'),
    );
    expect(project, {'scope': 'project'});
    expect(global, {'scope': 'global'});
  });

  test('SettingsCacheKeys builds the documented §4.4 key strings', () {
    expect(SettingsCacheKeys.project('acme/widgets'), 'project:acme/widgets');
    expect(SettingsCacheKeys.notify('global'), 'notify:global');
    expect(SettingsCacheKeys.globalProjectSettings, 'global_project_settings');
    expect(SettingsCacheKeys.systemPrompt, 'system_prompt');
    expect(SettingsCacheKeys.rulesGlobal, 'rules_global');
    expect(SettingsCacheKeys.mcpGlobal, 'mcp_global');
  });
}
