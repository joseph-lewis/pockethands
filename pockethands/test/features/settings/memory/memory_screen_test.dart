// Widget tests for the Memory toggle screen — T-8 (Issue #9b).
//
// Acceptance covered:
//   - Defaults ON: a server reporting no value (memory_enabled defaults true)
//     renders the switch on.
//   - Reflects an explicit OFF from the server.
//   - Toggling calls settingsService.updateField('memory_enabled', <bool>).
//   - A failed save reverts the switch (it never lies about stored state).
//
// Strategy mirrors default_ralph_runner_profile_tile_test: override
// [settingsServiceProvider] with a thin fake subclassing the concrete service
// (a throwaway Dio) so no real network/auth is touched. The default
// ServerConfig base URL is fine — the fake ignores it.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/memory/memory_screen.dart';
import 'package:pockethands/features/settings/system_prompt/settings_service.dart';

class _FakeSettingsService extends SettingsService {
  _FakeSettingsService({this.initialMemoryEnabled = true}) : super(dio: Dio());

  /// Value `GET /settings` reports for `memory_enabled`.
  final bool initialMemoryEnabled;

  /// Records every updateField call so tests can assert the write.
  final List<({String field, Object? value})> updates =
      <({String field, Object? value})>[];

  /// Result the next updateField returns (default: success).
  SaveSettingsResult updateResult = const SaveSettingsOk();

  @override
  Future<GetSettingsResult> getSettings({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    return GetSettingsOk(
      UserSettings(memoryEnabled: initialMemoryEnabled),
    );
  }

  @override
  Future<SaveSettingsResult> updateField(
    String field,
    Object? value, {
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    updates.add((field: field, value: value));
    return updateResult;
  }
}

Widget _harness(SettingsService settings) {
  return ProviderScope(
    overrides: [
      settingsServiceProvider.overrideWithValue(settings),
    ],
    child: const MaterialApp(home: MemoryScreen()),
  );
}

void main() {
  testWidgets('defaults ON when the server reports no explicit value',
      (tester) async {
    final fake = _FakeSettingsService(initialMemoryEnabled: true);
    await tester.pumpWidget(_harness(fake));
    await tester.pumpAndSettle();

    final sw = tester.widget<SwitchListTile>(
      find.byKey(const Key('memoryEnabledSwitch')),
    );
    expect(sw.value, isTrue);
    expect(find.textContaining('private memory'), findsWidgets);
  });

  testWidgets('reflects an explicit OFF from the server', (tester) async {
    final fake = _FakeSettingsService(initialMemoryEnabled: false);
    await tester.pumpWidget(_harness(fake));
    await tester.pumpAndSettle();

    final sw = tester.widget<SwitchListTile>(
      find.byKey(const Key('memoryEnabledSwitch')),
    );
    expect(sw.value, isFalse);
    expect(find.textContaining('Memory is off'), findsOneWidget);
  });

  testWidgets('toggling OFF writes memory_enabled=false', (tester) async {
    final fake = _FakeSettingsService(initialMemoryEnabled: true);
    await tester.pumpWidget(_harness(fake));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('memoryEnabledSwitch')));
    await tester.pumpAndSettle();

    expect(fake.updates, hasLength(1));
    expect(fake.updates.single.field, 'memory_enabled');
    expect(fake.updates.single.value, isFalse);

    final sw = tester.widget<SwitchListTile>(
      find.byKey(const Key('memoryEnabledSwitch')),
    );
    expect(sw.value, isFalse);
  });

  testWidgets('a failed save reverts the switch', (tester) async {
    final fake = _FakeSettingsService(initialMemoryEnabled: true)
      ..updateResult = const SaveSettingsError('boom');
    await tester.pumpWidget(_harness(fake));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('memoryEnabledSwitch')));
    await tester.pumpAndSettle();

    // Write was attempted...
    expect(fake.updates.single.value, isFalse);
    // ...but the switch reverted to its stored (ON) value.
    final sw = tester.widget<SwitchListTile>(
      find.byKey(const Key('memoryEnabledSwitch')),
    );
    expect(sw.value, isTrue);
    expect(find.textContaining('boom'), findsOneWidget);
  });
}
