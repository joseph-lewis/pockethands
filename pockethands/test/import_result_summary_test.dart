// Tests for the import-results summary UI (T9 / PRD §7.4).
//
// Covers:
//   - ImportResult.fromJson parses the server `to_dict()` shape and is tolerant
//     of missing / wrong-typed nodes.
//   - ImportResultSummary renders the §7.4 counts: synced headline (zero terms
//     dropped, correct pluralisation), skipped-duplicate line, the non-portable
//     callout, and the warnings/errors detail lists.
//   - The non-portable CTAs render only when their callback is supplied and
//     fire it on tap.
//   - An empty result renders the "Nothing to import." placeholder.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/import/import_result_summary.dart';

Widget _host(Widget child) => MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: child),
      ),
    );

void main() {
  group('ImportResult.fromJson', () {
    test('parses the server to_dict() shape', () {
      final r = ImportResult.fromJson(const {
        'synced': {'rules': 7, 'skills': 1, 'mcp_servers': 3},
        'skipped': {'duplicate': 2, 'non_portable': 3},
        'errors': ['boom'],
        'portability_warnings': ['heads up', '  ', 42],
        'timestamp': '2026-05-30T00:00:00Z',
      });
      expect(r.syncedRules, 7);
      expect(r.syncedSkills, 1);
      expect(r.syncedMcpServers, 3);
      expect(r.skippedDuplicate, 2);
      expect(r.skippedNonPortable, 3);
      expect(r.totalSynced, 11);
      expect(r.totalSkipped, 5);
      expect(r.errors, ['boom']);
      // Blank + non-string entries are dropped.
      expect(r.warnings, ['heads up']);
      expect(r.timestampIso, '2026-05-30T00:00:00Z');
    });

    test('is tolerant of missing / wrong-typed nodes', () {
      final r = ImportResult.fromJson(const {
        'synced': 'not-a-map',
        'errors': 'not-a-list',
      });
      expect(r.totalSynced, 0);
      expect(r.totalSkipped, 0);
      expect(r.warnings, isEmpty);
      expect(r.errors, isEmpty);
      expect(r.timestampIso, isNull);
      expect(r.isEmpty, isTrue);
    });
  });

  group('ImportResultSummary', () {
    testWidgets('renders the §7.4 counts', (tester) async {
      await tester.pumpWidget(_host(
        const ImportResultSummary(
          result: ImportResult(
            syncedRules: 7,
            syncedMcpServers: 3,
            skippedDuplicate: 2,
            skippedNonPortable: 3,
            warnings: ['portability warning'],
            errors: ['some error'],
          ),
        ),
      ));

      // Synced headline drops the zero `skills` term, pluralises correctly.
      final synced = tester.widget<Text>(
        find.byKey(const ValueKey('import-summary-synced')),
      );
      expect(synced.data, 'Imported 7 rules, 3 MCP servers.');

      // Skipped-duplicate line.
      expect(
        tester.widget<Text>(
          find.byKey(const ValueKey('import-summary-skipped-duplicate')),
        ).data,
        'Skipped 2 (already present).',
      );

      // Non-portable callout text.
      expect(
        tester.widget<Text>(
          find.byKey(const ValueKey('import-summary-non-portable-text')),
        ).data,
        "3 local tools can't run on the server.",
      );

      // Warnings + errors detail lists present.
      expect(find.byKey(const ValueKey('import-summary-warnings')), findsOneWidget);
      expect(find.byKey(const ValueKey('import-summary-errors')), findsOneWidget);
    });

    testWidgets('singular pluralisation for one of each', (tester) async {
      await tester.pumpWidget(_host(
        const ImportResultSummary(
          result: ImportResult(syncedRules: 1, syncedMcpServers: 1),
        ),
      ));
      expect(
        tester.widget<Text>(
          find.byKey(const ValueKey('import-summary-synced')),
        ).data,
        'Imported 1 rule, 1 MCP server.',
      );
    });

    testWidgets('non-portable CTAs render only when wired and fire on tap',
        (tester) async {
      var enabled = 0;
      var requested = 0;
      await tester.pumpWidget(_host(
        ImportResultSummary(
          result: const ImportResult(skippedNonPortable: 2),
          onEnableRecommended: () => enabled++,
          onRequest: () => requested++,
        ),
      ));

      final enableBtn =
          find.byKey(const ValueKey('import-summary-enable-recommended'));
      final requestBtn =
          find.byKey(const ValueKey('import-summary-request'));
      expect(enableBtn, findsOneWidget);
      expect(requestBtn, findsOneWidget);

      await tester.tap(enableBtn);
      await tester.tap(requestBtn);
      expect(enabled, 1);
      expect(requested, 1);
    });

    testWidgets('omits CTAs when no callbacks supplied', (tester) async {
      await tester.pumpWidget(_host(
        const ImportResultSummary(
          result: ImportResult(skippedNonPortable: 2),
        ),
      ));
      // The callout text still renders, but no CTA buttons.
      expect(
        find.byKey(const ValueKey('import-summary-non-portable-text')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('import-summary-enable-recommended')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('import-summary-request')),
        findsNothing,
      );
    });

    testWidgets('empty result renders the placeholder', (tester) async {
      await tester.pumpWidget(_host(
        const ImportResultSummary(result: ImportResult()),
      ));
      expect(find.byKey(const ValueKey('import-summary-empty')), findsOneWidget);
      expect(find.text('Nothing to import.'), findsOneWidget);
    });
  });
}
