// Tests for the phone-side "Paste MCP JSON" import screen (T7 / PRD §7.2).
//
// The headline acceptance criterion (tracker T7): a mixed paste — one portable
// entry + one non-portable entry — renders BOTH states in the per-entry
// preview (✅ "Will import" / ⛔ "Blocked" + reason). Also covers:
//   - the import-commit button is gated on there being ≥1 portable entry;
//   - portable entries flow to the validated add path on Import;
//   - malformed JSON renders the parse-error banner (parser graceful-fail path).

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/mcp/mcp_paste_import_screen.dart';
import 'package:pockethands/features/settings/mcp/mcp_paste_import_service.dart';

/// Records the import call and returns a scripted result, so the import-path
/// test never touches a real server.
class _FakeImportService extends McpPasteImportService {
  _FakeImportService(this._result) : super(dio: Dio());

  final ImportMcpResult _result;
  final List<List<PortableMcpEntry>> calls = <List<PortableMcpEntry>>[];

  @override
  Future<ImportMcpResult> importPortableEntries({
    required String baseUrl,
    required List<PortableMcpEntry> entries,
  }) async {
    calls.add(entries);
    return _result;
  }
}

Future<void> _pump(
  WidgetTester tester, {
  McpPasteImportService? service,
}) async {
  // Tall viewport so the lazily-built ListView materialises the commit button
  // (it sits below the fold of the default 800px test surface).
  tester.view.physicalSize = const Size(1200, 3000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        if (service != null)
          mcpPasteImportServiceProvider.overrideWithValue(service),
      ],
      child: const MaterialApp(home: McpPasteImportScreen()),
    ),
  );
  await tester.pumpAndSettle();
}

// A mixed blob: one portable remote (url) + one non-portable stdio
// (marionette_mcp is on the §4.2 local-only denylist).
const String _mixedJson = '''
{
  "mcpServers": {
    "my-remote": { "url": "https://mcp.example.com/shttp" },
    "marionette": { "command": "marionette_mcp", "args": [] }
  }
}
''';

void main() {
  testWidgets('mixed paste renders both portable and blocked states',
      (tester) async {
    await _pump(tester);

    await tester.enterText(
      find.byKey(const ValueKey('mcp-paste-import-field')),
      _mixedJson,
    );
    await tester.tap(find.byKey(const ValueKey('mcp-paste-import-preview')));
    await tester.pumpAndSettle();

    // Both rows are present.
    expect(find.byKey(const ValueKey('mcp-paste-import-row-my-remote')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('mcp-paste-import-row-marionette')),
        findsOneWidget);

    // Portable entry: "Will import", no reason, no Request CTA.
    expect(
      find.byKey(const ValueKey('mcp-paste-import-status-my-remote')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Text>(
              find.byKey(const ValueKey('mcp-paste-import-status-my-remote')))
          .data,
      'Will import',
    );
    expect(find.byKey(const ValueKey('mcp-paste-import-reason-my-remote')),
        findsNothing);
    expect(find.byKey(const ValueKey('mcp-paste-import-request-my-remote')),
        findsNothing);

    // Blocked entry: "Blocked", a reason, and a Request CTA.
    expect(
      tester
          .widget<Text>(
              find.byKey(const ValueKey('mcp-paste-import-status-marionette')))
          .data,
      'Blocked',
    );
    expect(find.byKey(const ValueKey('mcp-paste-import-reason-marionette')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('mcp-paste-import-request-marionette')),
        findsOneWidget);

    // The commit button offers to import the single portable server.
    expect(find.text('Import 1 server'), findsOneWidget);
  });

  testWidgets('import button is disabled when no portable entries',
      (tester) async {
    await _pump(tester);
    await tester.enterText(
      find.byKey(const ValueKey('mcp-paste-import-field')),
      '{"mcpServers": {"marionette": {"command": "marionette_mcp"}}}',
    );
    await tester.tap(find.byKey(const ValueKey('mcp-paste-import-preview')));
    await tester.pumpAndSettle();

    expect(find.text('Nothing to import'), findsOneWidget);
    final button = tester.widget<FilledButton>(
      find.byKey(const ValueKey('mcp-paste-import-commit')),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('Import sends only the portable entries to the add path',
      (tester) async {
    final fake = _FakeImportService(
      const ImportMcpOk(imported: 1, skippedBlocked: 0),
    );
    await _pump(tester, service: fake);

    await tester.enterText(
      find.byKey(const ValueKey('mcp-paste-import-field')),
      _mixedJson,
    );
    await tester.tap(find.byKey(const ValueKey('mcp-paste-import-preview')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('mcp-paste-import-commit')));
    await tester.pumpAndSettle();

    // Exactly one call, carrying only the portable "my-remote" entry.
    expect(fake.calls, hasLength(1));
    expect(fake.calls.single, hasLength(1));
    expect(fake.calls.single.single.name, 'my-remote');
    expect(fake.calls.single.single.entry['url'],
        'https://mcp.example.com/shttp');

    // Success summary surfaces.
    expect(find.text('Imported 1 server.'), findsOneWidget);
  });

  testWidgets('malformed JSON renders the parse-error banner', (tester) async {
    await _pump(tester);
    await tester.enterText(
      find.byKey(const ValueKey('mcp-paste-import-field')),
      '{ this is not json',
    );
    await tester.tap(find.byKey(const ValueKey('mcp-paste-import-preview')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('mcp-paste-import-error')), findsOneWidget);
    expect(find.byKey(const ValueKey('mcp-paste-import-commit')), findsNothing);
  });
}
