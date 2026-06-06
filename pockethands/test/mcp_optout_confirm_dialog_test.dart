// Tests for T-AP2-FL4 — per-MCP opt-out confirmation dialog
// (PRD §6.5).
//
// Covers:
//   - The [kMcpOptOutCopy] table is the fixed 6-entry set, in step
//     with `kGlobalMcpCatalog`, and splits the catalog into the three
//     archive-style MCPs (a 7-day restore window) and the three
//     immediate MCPs (no restore window).
//   - showMcpOptOutConfirmDialog renders the §6.5 wording for each of
//     the six catalog entries — title, body and confirm-button label.
//   - Confirm resolves the future to `true`; cancel and barrier-dismiss
//     resolve it to `false`.
//   - An unknown catalog entry falls back to a safe generic message
//     instead of crashing.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/global_mcps_screen.dart';
import 'package:pockethands/features/settings/mcp_optout_confirm_dialog.dart';

// ─── Independent expectation table ───────────────────────────────────
//
// Hardcoded here — NOT derived from `kMcpOptOutCopy` — so the test is a
// genuine check that the production table carries the §6.5 wording
// (vault/palace → archive 7 days; DB/browser/emulator → immediate).
const Map<String, ({String titleNeedle, String bodyNeedle, bool isArchive})>
    _expected = {
  'sentinel': (
    titleNeedle: 'Sentinel',
    bodyNeedle: 'archive your Sentinel review history',
    isArchive: true,
  ),
  'obsidian': (
    titleNeedle: 'Obsidian',
    bodyNeedle: 'archive your Obsidian notes vault',
    isArchive: true,
  ),
  'mempalace': (
    titleNeedle: 'MemPalace',
    bodyNeedle: 'archive your MemPalace memory',
    isArchive: true,
  ),
  'dbmcp': (
    titleNeedle: 'DBMCP',
    bodyNeedle: 'deletes their saved credentials',
    isArchive: false,
  ),
  'playwright': (
    titleNeedle: 'Playwright',
    bodyNeedle: 'tears down your Playwright browser',
    isArchive: false,
  ),
  'marionette': (
    titleNeedle: 'Marionette',
    bodyNeedle: 'tears down your Marionette emulator',
    isArchive: false,
  ),
  // T-DW1 — Dynamic Workflows: a transport-first stdio bridge client, so
  // opt-out just disconnects the tool with no archive / restore window.
  'claude-workflows': (
    titleNeedle: 'Dynamic Workflows',
    bodyNeedle: 'disconnects the fan-out workflow tool',
    isArchive: false,
  ),
};

GlobalMcpCatalogEntry _entry(String name) =>
    kGlobalMcpCatalog.firstWhere((e) => e.name == name);

/// Pump a one-button app whose button opens the opt-out dialog for
/// [entry]; the dialog's result is captured into [resultHolder].
Widget _harness(GlobalMcpCatalogEntry entry, List<bool> resultHolder) {
  return MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: ElevatedButton(
            key: const ValueKey('open-dialog'),
            onPressed: () async {
              final r = await showMcpOptOutConfirmDialog(
                context,
                entry: entry,
              );
              resultHolder.add(r);
            },
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
}

Future<void> _openDialog(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('open-dialog')));
  await tester.pumpAndSettle();
}

void main() {
  group('kMcpOptOutCopy table', () {
    test('has exactly the six catalog entries', () {
      expect(
        kMcpOptOutCopy.keys.toSet(),
        kGlobalMcpCatalog.map((e) => e.name).toSet(),
      );
    });

    test('archive MCPs promise a 7-day restore window', () {
      for (final name in const ['sentinel', 'obsidian', 'mempalace']) {
        final copy = kMcpOptOutCopy[name]!;
        expect(copy.isArchive, isTrue, reason: name);
        expect(copy.body, contains('within 7 days'), reason: name);
        expect(copy.body, contains('permanently deleted'), reason: name);
        expect(copy.confirmLabel, 'Archive & turn off', reason: name);
      }
    });

    test('immediate MCPs warn there is no restore window', () {
      for (final name in const ['dbmcp', 'playwright', 'marionette']) {
        final copy = kMcpOptOutCopy[name]!;
        expect(copy.isArchive, isFalse, reason: name);
        expect(copy.body, contains('no restore window'), reason: name);
        expect(copy.body, contains('immediately'), reason: name);
      }
    });
  });

  group('showMcpOptOutConfirmDialog wording', () {
    // One parametrised test per the six catalog entries — the FL4 exit
    // criterion ("dialog text matches the table for each of 6 MCPs").
    for (final entry in kGlobalMcpCatalog) {
      testWidgets('renders the §6.5 wording for ${entry.name}',
          (tester) async {
        final results = <bool>[];
        await tester.pumpWidget(_harness(entry, results));
        await _openDialog(tester);

        final copy = kMcpOptOutCopy[entry.name]!;
        final exp = _expected[entry.name]!;

        // The dialog itself, keyed per MCP.
        expect(
          find.byKey(ValueKey('mcp-optout-dialog-${entry.name}')),
          findsOneWidget,
        );
        // Title — full production text and the independent needle.
        expect(find.text(copy.title), findsOneWidget);
        expect(copy.title, contains(exp.titleNeedle));
        // Body — full production text and the independent needle.
        expect(find.text(copy.body), findsOneWidget);
        expect(copy.body, contains(exp.bodyNeedle));
        // Confirm + cancel buttons.
        expect(
          find.byKey(ValueKey('mcp-optout-confirm-${entry.name}')),
          findsOneWidget,
        );
        expect(find.text(copy.confirmLabel), findsWidgets);
        expect(find.text(kMcpOptOutCancelLabel), findsOneWidget);
        // Archive vs immediate classification matches the catalog.
        expect(copy.isArchive, exp.isArchive, reason: entry.name);
      });
    }
  });

  group('showMcpOptOutConfirmDialog result', () {
    testWidgets('confirm resolves to true', (tester) async {
      final results = <bool>[];
      final entry = _entry('obsidian');
      await tester.pumpWidget(_harness(entry, results));
      await _openDialog(tester);

      await tester.tap(
        find.byKey(const ValueKey('mcp-optout-confirm-obsidian')),
      );
      await tester.pumpAndSettle();
      expect(results, [true]);
    });

    testWidgets('cancel resolves to false', (tester) async {
      final results = <bool>[];
      final entry = _entry('obsidian');
      await tester.pumpWidget(_harness(entry, results));
      await _openDialog(tester);

      await tester.tap(
        find.byKey(const ValueKey('mcp-optout-cancel-obsidian')),
      );
      await tester.pumpAndSettle();
      expect(results, [false]);
    });

    testWidgets('barrier dismiss resolves to false', (tester) async {
      final results = <bool>[];
      final entry = _entry('dbmcp');
      await tester.pumpWidget(_harness(entry, results));
      await _openDialog(tester);

      // Tap the scrim outside the dialog.
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(results, [false]);
    });
  });

  group('mcpOptOutCopyFor fallback', () {
    test('an off-catalog entry gets a safe generic message', () {
      const orphan = GlobalMcpCatalogEntry(
        name: 'future-mcp',
        displayName: 'Future MCP',
        icon: Icons.help_outline,
        description: 'x',
        stores: 'x',
        serverResource: 'x',
      );
      final copy = mcpOptOutCopyFor(orphan);
      expect(copy.title, 'Turn off Future MCP?');
      expect(copy.isArchive, isFalse);
      expect(copy.body, contains('Future MCP'));
    });
  });
}
