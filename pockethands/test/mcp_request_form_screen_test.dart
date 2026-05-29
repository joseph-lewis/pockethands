// Tests for the "Request a global MCP" form (T14 / PRD §6.1).
//
// Headline acceptance criterion (tracker T14): the form submits its required
// fields. Also covers:
//   - empty required fields block submit (validation, no service call);
//   - a `McpRequestPrefill` from the block dialog pre-populates the form and
//     its `raw_entry_json` / transport are carried into the submit payload;
//   - a rate-limit (429) response surfaces its message instead of popping.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/mcp/mcp_block_dialog.dart';
import 'package:pockethands/features/settings/mcp/mcp_request_form_screen.dart';
import 'package:pockethands/features/settings/mcp/mcp_request_service.dart';

/// One recorded submit call's arguments.
typedef _SubmitCall = ({
  String mcpName,
  String sourceInfo,
  String? transportHint,
  String? reason,
  String? rawEntryJson,
});

/// Records the submit call and returns a scripted result, so the form test
/// never touches a real server.
class _FakeRequestService extends McpRequestService {
  _FakeRequestService(this._result) : super(dio: Dio());

  final SubmitMcpRequestResult _result;
  final List<_SubmitCall> calls = <_SubmitCall>[];

  @override
  Future<SubmitMcpRequestResult> submitRequest({
    required String baseUrl,
    required String mcpName,
    required String sourceInfo,
    String? transportHint,
    String? reason,
    String? rawEntryJson,
    CancelToken? cancelToken,
  }) async {
    calls.add((
      mcpName: mcpName,
      sourceInfo: sourceInfo,
      transportHint: transportHint,
      reason: reason,
      rawEntryJson: rawEntryJson,
    ));
    return _result;
  }
}

Future<void> _pump(
  WidgetTester tester, {
  required McpRequestService service,
  McpRequestPrefill? prefill,
}) async {
  tester.view.physicalSize = const Size(1200, 3000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        mcpRequestServiceProvider.overrideWithValue(service),
      ],
      child: MaterialApp(home: McpRequestFormScreen(prefill: prefill)),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('submits the required fields', (tester) async {
    final fake = _FakeRequestService(const SubmitMcpRequestOk());
    await _pump(tester, service: fake);

    await tester.enterText(
      find.byKey(const ValueKey('mcp-request-name')),
      'Linear',
    );
    await tester.enterText(
      find.byKey(const ValueKey('mcp-request-source')),
      'https://linear.app — official MCP',
    );
    await tester.tap(find.byKey(const ValueKey('mcp-request-submit')));
    await tester.pumpAndSettle();

    expect(fake.calls, hasLength(1));
    final call = fake.calls.single;
    expect(call.mcpName, 'Linear');
    expect(call.sourceInfo, 'https://linear.app — official MCP');
    // No transport selected, no prefill → both null.
    expect(call.transportHint, isNull);
    expect(call.rawEntryJson, isNull);

    // Success confirmation surfaces.
    expect(find.textContaining('your request for "Linear" was sent'),
        findsOneWidget);
  });

  testWidgets('empty required fields block submit', (tester) async {
    final fake = _FakeRequestService(const SubmitMcpRequestOk());
    await _pump(tester, service: fake);

    // Tap submit with both required fields empty.
    await tester.tap(find.byKey(const ValueKey('mcp-request-submit')));
    await tester.pumpAndSettle();

    // Validation fires, the service is never called.
    expect(fake.calls, isEmpty);
    expect(find.text('Enter the name of the tool'), findsOneWidget);
    expect(find.text('Tell us where to find it'), findsOneWidget);
  });

  testWidgets('prefill pre-populates and carries the raw entry + transport',
      (tester) async {
    final fake = _FakeRequestService(const SubmitMcpRequestOk());
    const rawJson = '{"command":"marionette_mcp","args":[]}';
    const prefill = McpRequestPrefill(
      mcpName: 'marionette',
      transportHint: 'stdio',
      rawEntryJson: rawJson,
      reason: 'Runs on your own machine',
    );
    await _pump(tester, service: fake, prefill: prefill);

    // Name + transport arrive pre-filled.
    expect(
      tester
          .widget<TextField>(
            find.descendant(
              of: find.byKey(const ValueKey('mcp-request-name')),
              matching: find.byType(TextField),
            ),
          )
          .controller!
          .text,
      'marionette',
    );
    expect(
      tester
          .widget<RadioListTile<String>>(
            find.byKey(const ValueKey('mcp-request-transport-stdio')),
          )
          // ignore: deprecated_member_use
          .groupValue,
      'stdio',
    );

    // Still need the required source field before submit.
    await tester.enterText(
      find.byKey(const ValueKey('mcp-request-source')),
      'npx marionette_mcp on my Mac',
    );
    await tester.tap(find.byKey(const ValueKey('mcp-request-submit')));
    await tester.pumpAndSettle();

    expect(fake.calls, hasLength(1));
    final call = fake.calls.single;
    expect(call.mcpName, 'marionette');
    expect(call.transportHint, 'stdio');
    expect(call.rawEntryJson, rawJson);
    expect(jsonDecode(call.rawEntryJson!),
        <String, Object?>{'command': 'marionette_mcp', 'args': <Object?>[]});
  });

  testWidgets('rate-limit response surfaces its message', (tester) async {
    final fake = _FakeRequestService(
      const SubmitMcpRequestRateLimited('Too many requests today.'),
    );
    await _pump(tester, service: fake);

    await tester.enterText(
      find.byKey(const ValueKey('mcp-request-name')),
      'Figma',
    );
    await tester.enterText(
      find.byKey(const ValueKey('mcp-request-source')),
      'https://figma.com',
    );
    await tester.tap(find.byKey(const ValueKey('mcp-request-submit')));
    await tester.pumpAndSettle();

    expect(fake.calls, hasLength(1));
    expect(find.text('Too many requests today.'), findsOneWidget);
  });
}
