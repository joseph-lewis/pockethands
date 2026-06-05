// Offline-Ask T-L7c (c1) — widget tests for the per-project "Make available
// offline" toggle.
//
// These test the WIDGET's wiring + states in isolation: a synchronous
// [StateProvider] stands in for the persisted offline row and a fake
// controller stands in for [OfflineFilesService]. That deliberately keeps drift
// OUT of the widget pump loop — drift's async DB writes don't flush under
// `tester.pump`, and its keep-alive timer would trip `!timersPending`. The REAL
// drift evict/materialize pipeline is covered by offline_files_integration_test
// + the T-L7b service/DAO tests; here we only assert the tile renders the right
// state and drives the right control path.
//
// Covers:
//   - OFF: no row ⇒ switch off + "offline ask" subtitle.
//   - AVAILABLE: a row ⇒ switch on + "Available offline • N files • …".
//   - TOGGLE-OFF: tapping an on switch calls disable ⇒ row clears ⇒ switch off.
//   - ENABLE (SHIM): tapping off with no production source shows "coming soon"
//     and does NOT flip on.
//   - SIGNED OUT: no active account ⇒ the tile renders nothing.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/core/cache/cache_scope.dart';
import 'package:pockethands/features/local_models/offline_project_controller.dart';
import 'package:pockethands/features/local_models/offline_toggle_tile.dart';

const _account = 'github:42';
const _fullName = 'octocat/Hello-World';

/// Synchronous stand-in for the persisted offline row the tile reflects.
final _rowProvider = StateProvider<OfflineProject?>((ref) => null);

/// Fake controller: `disable` clears [_rowProvider] synchronously; `canDownload`
/// is configurable so the "coming soon" path is exercised.
class _FakeController implements OfflineProjectController {
  _FakeController(this._ref);
  final Ref _ref;
  // SHIM source not wired (T-L7c2) ⇒ the download path is unavailable.
  @override
  bool get canDownload => false;
  @override
  Future<void> disable({required String repoKey}) async {
    _ref.read(_rowProvider.notifier).state = null;
  }
}

OfflineProject _row({int fileCount = 3, int bytes = 2 << 20}) => OfflineProject(
      accountId: _account,
      repoKey: repoKeyForProject(gitProvider: 'github', fullName: _fullName),
      rootPath: '/tmp/offline/$_account',
      fileCount: fileCount,
      bytes: bytes,
      syncedAt: DateTime.utc(2026, 6, 5),
      status: 'ready',
    );

void main() {
  final repoKey =
      repoKeyForProject(gitProvider: 'github', fullName: _fullName);

  Widget harness({String? accountId = _account, OfflineProject? row}) =>
      ProviderScope(
        overrides: [
          activeAccountIdProvider.overrideWithValue(accountId),
          _rowProvider.overrideWith((ref) => row),
          // Row read mirrors the synchronous StateProvider (recomputes when it
          // changes, so disable → null flows straight to the UI).
          offlineProjectRowProvider(repoKey)
              .overrideWith((ref) async => ref.watch(_rowProvider)),
          offlineProjectControllerProvider
              .overrideWith((ref) => _FakeController(ref)),
        ],
        child: const MaterialApp(
          home: Scaffold(body: OfflineToggleTile(fullName: _fullName)),
        ),
      );

  // Bounded frames (never pumpAndSettle) to resolve the FutureProvider + the
  // post-tap rebuild without depending on any animation settling.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  testWidgets('OFF state when the project has no offline row', (tester) async {
    await tester.pumpWidget(harness());
    await settle(tester);

    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse);
    expect(find.textContaining('offline ask'), findsOneWidget);
  });

  testWidgets('AVAILABLE state reflects the row + file summary',
      (tester) async {
    await tester.pumpWidget(harness(row: _row(fileCount: 12, bytes: 3 << 20)));
    await settle(tester);

    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isTrue);
    expect(find.textContaining('Available offline'), findsOneWidget);
    expect(find.textContaining('12 files'), findsOneWidget);
  });

  testWidgets('toggling OFF clears the row and returns the switch to off',
      (tester) async {
    await tester.pumpWidget(harness(row: _row()));
    await settle(tester);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isTrue);

    await tester.tap(find.byType(SwitchListTile));
    await settle(tester);

    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse);
    expect(
        find.text('Removed offline files for this project.'), findsOneWidget);
  });

  testWidgets('enabling with no production source shows "coming soon"',
      (tester) async {
    await tester.pumpWidget(harness());
    await settle(tester);

    await tester.tap(find.byType(SwitchListTile));
    await settle(tester);

    expect(find.text('Offline download is coming soon.'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse);
  });

  testWidgets('renders nothing when signed out', (tester) async {
    await tester.pumpWidget(harness(accountId: null));
    await settle(tester);
    expect(find.byType(SwitchListTile), findsNothing);
  });
}
