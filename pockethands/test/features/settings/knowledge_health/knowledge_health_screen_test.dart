// Widget tests for the Knowledge Store Health screen chip-color matrix
// + info dialog (T-KH-F2; PRD §5.B, §5.C).
//
// The screen is pumped with a faked [KnowledgeHealthService] so the real
// controller → render path runs without a network call. Reports are
// built through [KnowledgeHealthService.parseReportForTest] so the tests
// describe the wire shape (and exercise the v1/v2 parser too).
//
//   T-KH-F1  obsidian local_only            → green "local-only" chip
//   T-KH-F2  a v1-shape response            → renders without crashing
//   T-KH-F3  mempalace schema 'unknown'     → yellow chip + how-to-fix tip
//   T-KH-F4  tap the info icon              → 2-paragraph dialog opens
//   T-NV-S4  pushed onto the nav stack      → AppBar back button appears + pops

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/knowledge_health/knowledge_health_screen.dart';
import 'package:pockethands/features/settings/knowledge_health/knowledge_health_service.dart';
import 'package:pockethands/features/settings/knowledge_health/knowledge_health_strings.dart';

/// Returns a fixed result instead of hitting the network — the controller
/// reads this through the overridden provider on its auto-refresh.
class _FakeService extends KnowledgeHealthService {
  _FakeService(this._result) : super(dio: Dio());
  final KnowledgeHealthResult _result;

  @override
  Future<KnowledgeHealthResult> fetch({
    required String baseUrl,
    CancelToken? cancelToken,
    bool forceRefresh = false,
  }) async =>
      _result;
}

Future<void> _pumpScreen(
  WidgetTester tester,
  KnowledgeHealthReport report,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        knowledgeHealthServiceProvider.overrideWithValue(
          _FakeService(KnowledgeHealthOk(report)),
        ),
      ],
      child: const MaterialApp(home: KnowledgeHealthScreen()),
    ),
  );
  // Resolve the controller's auto-refresh microtask, then settle a frame
  // so the loaded cards render (no spinner is left to animate forever).
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

/// Pumps a tiny launcher screen with a button that `Navigator.push`es the
/// [KnowledgeHealthScreen] onto the stack — so the pushed AppBar gets the
/// framework's implicit back arrow (T-NV-S4). Bare `Navigator.push` (no
/// GoRouter) keeps the harness hang-free; the fake service means the
/// controller's auto-refresh never touches the network.
Future<void> _pumpPushedScreen(
  WidgetTester tester,
  KnowledgeHealthReport report,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        knowledgeHealthServiceProvider.overrideWithValue(
          _FakeService(KnowledgeHealthOk(report)),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                key: const ValueKey('open-knowledge-health'),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const KnowledgeHealthScreen(),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Minimal v2 report — enough for the screen to leave its loading state.
KnowledgeHealthReport _minimalReport() =>
    KnowledgeHealthService.parseReportForTest(<String, dynamic>{
      'schema_version': 2,
      'checked_iso': '2026-05-27T09:00:00Z',
      'obsidian': {
        'mode': 'local_only',
        'reachable': true,
        'summary': 'Obsidian vault lives on your Mac.',
      },
      'mempalace': {
        'schema_detected': 'chroma',
        'drawer_count': 5,
        'age_hours': 2.0,
      },
    });

BoxDecoration _chipDecoration(WidgetTester tester, Key chipKey) {
  final container = tester.widget<Container>(
    find.descendant(of: find.byKey(chipKey), matching: find.byType(Container)),
  );
  return container.decoration! as BoxDecoration;
}

void main() {
  const obsidianChipKey = ValueKey('knowledge-health-obsidian-chip');
  const mempalaceChipKey = ValueKey('knowledge-health-mempalace-chip');

  testWidgets('T-KH-F1: obsidian local_only renders a green "local-only" chip',
      (tester) async {
    final report = KnowledgeHealthService.parseReportForTest(<String, dynamic>{
      'schema_version': 2,
      'checked_iso': '2026-05-27T09:00:00Z',
      'obsidian': {
        'mode': 'local_only',
        'reachable': true,
        'summary':
            'Obsidian vault lives on your Mac (not on the OpenHands server).',
        'vault_path': null,
        'vault_size_mb': null,
        'last_write_iso': null,
        'obsidian_app_reachable': null,
        'backup_count': null,
        'newest_backup_iso': null,
      },
      'mempalace': {
        'schema_detected': 'chroma',
        'db_size_mb': 22.3,
        'drawer_count': 1457,
        'wing_count': 4,
        'last_added_iso': '2026-05-27T03:00:00Z',
        'age_hours': 6.0,
        'warning': null,
      },
    });

    await _pumpScreen(tester, report);

    expect(find.text('local-only'), findsOneWidget);
    expect(_chipDecoration(tester, obsidianChipKey).color,
        Colors.green.shade100);
    // The server-provided summary is the card's primary line.
    expect(find.textContaining('lives on your Mac'), findsOneWidget);
  });

  testWidgets('T-KH-F2: a v1-shape response renders the screen without crashing',
      (tester) async {
    // Exactly the shape image v20 emits — no schema_version, no mode,
    // no schema_detected; v1 mempalace key names.
    final report = KnowledgeHealthService.parseReportForTest(<String, dynamic>{
      'checked_iso': '2026-05-27T09:00:00Z',
      'obsidian': {
        'vault_path': '/mnt/c/Users/MVRAdmin/Documents/Obsidian/JoeDefault',
        'vault_size_mb': 0.0,
        'obsidian_app_reachable': false,
        'last_write_iso': null,
        'backup_count': 0,
        'newest_backup_iso': null,
      },
      'mempalace': {
        'palace_path': '/home/claude/openhands-mcp/mempalace-data',
        'db_size_mb': 0.0,
        'total_drawers': 0,
        'last_drawer_added_iso': null,
        'last_mine_age_hours': null,
        'mining_warning': 'very stale: mempalace DB unreadable',
      },
    });

    await _pumpScreen(tester, report);

    expect(tester.takeException(), isNull);
    expect(find.text('Obsidian'), findsOneWidget);
    expect(find.text('MemPalace'), findsOneWidget);
    // v1 obsidian (mode absent) falls into the reachability-label branch.
    expect(find.text('unreachable'), findsOneWidget);
  });

  testWidgets(
      'T-KH-F3: mempalace unknown schema → yellow chip + how-to-fix tooltip',
      (tester) async {
    final report = KnowledgeHealthService.parseReportForTest(<String, dynamic>{
      'schema_version': 2,
      'checked_iso': '2026-05-27T09:00:00Z',
      'obsidian': {
        'mode': 'local_only',
        'reachable': true,
        'summary': 'Obsidian vault lives on your Mac.',
      },
      'mempalace': {
        'schema_detected': 'unknown',
        'db_size_mb': 0.0,
        'drawer_count': 0,
        'warning': 'no MemPalace DB found at '
            '/home/claude/openhands-mcp/mempalace-data. Tried: '
            'chroma.sqlite3, knowledge_graph.sqlite3, mempalace.db.',
      },
    });

    await _pumpScreen(tester, report);

    expect(find.text('needs attention'), findsOneWidget);
    expect(_chipDecoration(tester, mempalaceChipKey).color,
        Colors.amber.shade100);
    // The documented "how to fix" tooltip is attached.
    expect(find.byTooltip(KnowledgeHealthStrings.mempalaceHowToFix),
        findsOneWidget);
    // The server warning is shown verbatim.
    expect(find.textContaining('no MemPalace DB found'), findsOneWidget);
  });

  testWidgets('T-KH-F4: tapping the obsidian info icon opens the dialog',
      (tester) async {
    final report = KnowledgeHealthService.parseReportForTest(<String, dynamic>{
      'schema_version': 2,
      'checked_iso': '2026-05-27T09:00:00Z',
      'obsidian': {
        'mode': 'local_only',
        'reachable': true,
        'summary': 'Obsidian vault lives on your Mac.',
      },
      'mempalace': {
        'schema_detected': 'chroma',
        'drawer_count': 5,
        'age_hours': 2.0,
      },
    });

    await _pumpScreen(tester, report);

    // Dialog copy is absent until the icon is tapped.
    expect(find.text(KnowledgeHealthStrings.obsidianInfoParagraph1),
        findsNothing);

    await tester
        .tap(find.byKey(const ValueKey('knowledge-health-obsidian-info')));
    await tester.pumpAndSettle();

    expect(find.text(KnowledgeHealthStrings.obsidianInfoTitle), findsOneWidget);
    expect(find.text(KnowledgeHealthStrings.obsidianInfoParagraph1),
        findsOneWidget);
    expect(find.text(KnowledgeHealthStrings.obsidianInfoParagraph2),
        findsOneWidget);
  });

  testWidgets(
      'T-NV-S4: pushed KnowledgeHealthScreen shows an AppBar back button '
      'that pops back to the caller', (tester) async {
    await _pumpPushedScreen(tester, _minimalReport());

    // At the launcher root there is no AppBar and therefore no back button.
    expect(find.byType(BackButton), findsNothing);
    expect(find.text('Knowledge Store Health'), findsNothing);

    // Push the screen onto the stack.
    await tester.tap(find.byKey(const ValueKey('open-knowledge-health')));
    await tester.pumpAndSettle();

    // The pushed AppBar renders the framework's implicit back arrow
    // (automaticallyImplyLeading defaults true; no override forces it off).
    expect(find.text('Knowledge Store Health'), findsOneWidget);
    expect(find.byType(BackButton), findsOneWidget);

    // Tapping the back button pops back to the launcher.
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Knowledge Store Health'), findsNothing);
    expect(find.byKey(const ValueKey('open-knowledge-health')), findsOneWidget);
  });
}
