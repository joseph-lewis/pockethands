// T-C7b-2c — controller-level wiring test for [McpListController].
//
// Proves the global-MCP-list controller now hydrates cache-first via
// [SettingsCacheRepository] so the read-only "My MCP servers" screen paints its
// last-known list offline (the T-C7 "read-only Settings render offline" win).
// Behaviour that matters end-to-end:
//   - cold cache  → controller awaits the network, shows the fetched servers,
//                   and PERSISTS them for next launch,
//   - warm cache + OFFLINE service → controller paints the LAST-KNOWN servers
//     instead of an error (the offline win),
//   - null scope (signed out) → pure network passthrough, nothing cached,
//   - cold cache + offline → the typed load error still surfaces (no regression).
//
// Uses an in-memory drift DB (no path_provider) + a fake [McpService], and
// overrides [appDatabaseProvider] / [mcpServiceProvider] / [cacheScopeProvider]
// so the real auth + network stack is never touched.
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/core/cache/cache_scope.dart';
import 'package:pockethands/features/settings/mcp/mcp_global_screen.dart';
import 'package:pockethands/features/settings/mcp/mcp_service.dart';
import 'package:pockethands/features/settings/settings_cache_repository.dart';

const _scope = 'github:1';
const _key = 'mcp_global'; // == SettingsCacheKeys.mcpGlobal

/// Returns whatever [_responder] yields on every `getServers()` call, ignoring
/// the real network. Extends [McpService] (a dummy Dio satisfies the ctor) so it
/// is a drop-in override for [mcpServiceProvider].
class _FakeMcpService extends McpService {
  _FakeMcpService(this._responder) : super(dio: Dio());

  final GetMcpServersResult Function() _responder;
  int getCalls = 0;

  @override
  Future<GetMcpServersResult> getServers({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    getCalls++;
    return _responder();
  }
}

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
  });

  // Builds a container wired to the in-memory DB + fake service. Keeps the
  // autoDispose controller alive for the duration of the test via a listener.
  (ProviderContainer, McpListController) makeController(
    McpService service, {
    String? scope = _scope,
  }) {
    final container = ProviderContainer(overrides: [
      appDatabaseProvider.overrideWithValue(db),
      mcpServiceProvider.overrideWithValue(service),
      cacheScopeProvider.overrideWithValue(scope),
    ]);
    addTearDown(container.dispose);
    final sub = container.listen(
      mcpListControllerProvider,
      (_, _) {},
      fireImmediately: true,
    );
    addTearDown(sub.close);
    return (
      container,
      container.read(mcpListControllerProvider.notifier),
    );
  }

  GetMcpServersOk ok(List<McpServerConfig> servers) =>
      GetMcpServersOk(List<McpServerConfig>.unmodifiable(servers));

  const server = McpServerConfig(
    name: 'context7',
    command: 'npx',
    args: ['-y', '@upstash/context7-mcp'],
    env: {'TOKEN_SET': 'true'},
  );

  test('cold cache: fetches via the service, shows + persists the servers',
      () async {
    final (container, controller) = makeController(
      _FakeMcpService(() => ok(const [server])),
    );

    await controller.refresh();

    final state = container.read(mcpListControllerProvider);
    expect(state.servers.map((s) => s.name), ['context7']);
    expect(state.lastError, isNull);
    expect(state.isLoading, isFalse);
    // The fresh list was persisted for the next cold/offline launch.
    final cached = await db.settingsDao.getValue(_scope, _key);
    expect(cached, isNotNull);
    expect(cached, contains('context7'));
  });

  test('warm cache + OFFLINE service: paints the last-known servers', () async {
    // Seed the cache the same way a prior online session would have.
    final cache = SettingsCacheRepository(db);
    await cache.writeBlob(
      scope: _scope,
      key: _key,
      value: [server.toJson()],
    );

    // Relaunch OFFLINE — the service only ever returns a network error.
    final (container, controller) = makeController(
      _FakeMcpService(() => const GetMcpServersError('offline')),
    );

    await controller.refresh();

    final state = container.read(mcpListControllerProvider);
    expect(state.servers.map((s) => s.name), ['context7']); // served from cache
    expect(state.servers.single.command, 'npx'); // round-tripped losslessly
    expect(state.servers.single.args, ['-y', '@upstash/context7-mcp']);
    expect(state.lastError, isNull); // the offline error never reaches the UI
    expect(state.isLoading, isFalse);
  });

  test('null scope (signed out): pure passthrough, nothing cached', () async {
    final (container, controller) = makeController(
      _FakeMcpService(() => ok(const [server])),
      scope: null,
    );

    await controller.refresh();

    final state = container.read(mcpListControllerProvider);
    expect(state.servers.map((s) => s.name), ['context7']);
    // A signed-out session must NEVER write to the account-scoped cache.
    expect(await db.settingsDao.getValue(_scope, _key), isNull);
  });

  test(
      'cold cache + offline: the typed load error still surfaces (no regression)',
      () async {
    final (container, controller) = makeController(
      _FakeMcpService(() => const GetMcpServersError('offline')),
    );

    await controller.refresh();

    final state = container.read(mcpListControllerProvider);
    expect(state.lastError, 'offline');
    expect(state.servers, isEmpty); // nothing cached to fall back to
    expect(state.isLoading, isFalse);
  });
}
