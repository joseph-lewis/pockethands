// Tests for the non-portable MCP block dialog (T6 / PRD §4.2 + §6.1).
//
// Covers:
//   - mcpTransportHint maps each McpTransport to its §6.2 string.
//   - mcpRequestPrefillFor builds the §6.1 pre-fill (name, transport_hint,
//     raw_entry_json) from a rejected entry + its classification.
//   - The dialog renders the §4.2 standard copy, the classifier reason, and the
//     "Request this MCP" CTA.
//   - Tapping the CTA pops the pre-filled McpRequestPrefill; "Not now" pops null.

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/mcp/mcp_block_dialog.dart';
import 'package:pockethands/features/settings/mcp/mcp_classify.dart';

void main() {
  group('mcpTransportHint', () {
    test('maps each transport to its §6.2 string', () {
      expect(mcpTransportHint(McpTransport.remote), 'remote');
      expect(mcpTransportHint(McpTransport.stdio), 'stdio');
      expect(mcpTransportHint(McpTransport.unknown), 'unknown');
    });
  });

  group('mcpRequestPrefillFor', () {
    test('pre-fills from the rejected entry + classification', () {
      final entry = <String, Object?>{
        'command': 'marionette_mcp',
        'args': <Object?>['--port', '8080'],
        'env': <String, Object?>{},
      };
      final classification = classifyMcpEntry(entry);
      expect(classification.portable, isFalse);

      final prefill = mcpRequestPrefillFor(
        name: 'marionette',
        entry: entry,
        classification: classification,
      );
      expect(prefill.mcpName, 'marionette');
      expect(prefill.transportHint, 'stdio');
      expect(prefill.reason, classification.reason);
      // raw_entry_json round-trips back to the same entry.
      expect(jsonDecode(prefill.rawEntryJson), entry);
    });
  });

  group('McpNonPortableBlockDialog', () {
    // A blocked stdio entry + its classification, reused across the cases.
    final blockedEntry = <String, Object?>{
      'command': 'marionette_mcp',
      'args': <Object?>[],
      'env': <String, Object?>{},
    };
    final blockedClassification = classifyMcpEntry(blockedEntry);

    Widget harness(void Function(BuildContext) onTap) {
      return MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => onTap(context),
              child: const Text('open'),
            ),
          ),
        ),
      );
    }

    testWidgets('renders the §4.2 copy, the reason, and the Request CTA',
        (tester) async {
      await tester.pumpWidget(harness((context) {
        showMcpNonPortableBlockDialog(
          context,
          name: 'marionette',
          entry: blockedEntry,
          classification: blockedClassification,
        );
      }));

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // The dialog is up with the §4.2 standard copy and the specific reason.
      expect(find.byKey(const ValueKey('mcp-block-dialog')), findsOneWidget);
      expect(find.text(kMcpNonPortableBlockCopy), findsOneWidget);
      expect(find.byKey(const ValueKey('mcp-block-reason')), findsOneWidget);
      expect(find.text(blockedClassification.reason!), findsOneWidget);

      // The "Request this MCP" CTA is present.
      expect(find.byKey(const ValueKey('mcp-block-request-cta')),
          findsOneWidget);
      expect(find.text('Request this MCP'), findsOneWidget);
    });

    testWidgets('Request CTA pops the pre-filled prefill', (tester) async {
      McpRequestPrefill? result;
      await tester.pumpWidget(harness((context) async {
        result = await showMcpNonPortableBlockDialog(
          context,
          name: 'marionette',
          entry: blockedEntry,
          classification: blockedClassification,
        );
      }));

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('mcp-block-request-cta')));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.mcpName, 'marionette');
      expect(result!.transportHint, 'stdio');
      expect(jsonDecode(result!.rawEntryJson), blockedEntry);
    });

    testWidgets('"Not now" dismisses with a null result', (tester) async {
      McpRequestPrefill? result;
      var resolved = false;
      await tester.pumpWidget(harness((context) async {
        result = await showMcpNonPortableBlockDialog(
          context,
          name: 'marionette',
          entry: blockedEntry,
          classification: blockedClassification,
        );
        resolved = true;
      }));

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('mcp-block-dismiss')));
      await tester.pumpAndSettle();

      expect(resolved, isTrue);
      expect(result, isNull);
    });
  });
}
