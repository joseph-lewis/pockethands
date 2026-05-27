// Widget tests for the "Submit New" community-MCP form (PRD §5 T-MP-17,
// AC-SUB-5). These lock in the four behaviours the form promises:
//   1. invalid input keeps the Submit button disabled and never calls the
//      service (AC-SUB-1 validators gate AC-SUB-2 submission),
//   2. valid input calls `mcpCommunityServiceProvider.create()` exactly once,
//   3. a 409 conflict surfaces an inline error on the name field (T-MP-14),
//   4. a 201 success clears the form + shows the "View" SnackBar (T-MP-15).
//
// The service is faked by overriding `mcpCommunityServiceProvider` with a
// canned `create()` result, so nothing touches the network and the test is
// deterministic + hang-free. The four user-editable text fields are, in form
// order: name (0), description (1), image (2), port (3); the category is a
// `DropdownButtonFormField` defaulting to 'C', so a freshly-filled form is
// valid without touching the dropdown.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/mcp_community/mcp_community_service.dart';
import 'package:pockethands/features/settings/mcp_community/models/community_submission.dart';
import 'package:pockethands/features/settings/mcp_community/screens/submit_new_screen.dart';

/// Fake [McpCommunityService] whose `create()` records how many times it was
/// called (and the YAML it received) and returns a canned result. Built with a
/// throwaway [Dio] — the real transport is never exercised because every call
/// short-circuits through this override.
class _FakeCommunityService extends McpCommunityService {
  _FakeCommunityService(this.result) : super(dio: Dio());

  final CreateSubmissionResult result;
  int createCalls = 0;
  String? lastYamlBody;

  @override
  Future<CreateSubmissionResult> create({
    required String baseUrl,
    required String yamlBody,
    CancelToken? cancelToken,
  }) async {
    createCalls++;
    lastYamlBody = yamlBody;
    return result;
  }
}

void main() {
  /// A success result carrying a minimally-populated submission (all fields
  /// default via `fromJson` of an empty map).
  CreateSubmissionResult okResult() =>
      CreateSubmissionOk(CommunitySubmission.fromJson(const <String, dynamic>{}));

  Widget harness(_FakeCommunityService fake) => ProviderScope(
        overrides: [
          mcpCommunityServiceProvider.overrideWithValue(fake),
        ],
        child: const MaterialApp(
          home: Scaffold(body: SubmitNewScreen()),
        ),
      );

  /// Pump the form on a tall surface so the whole scrollable (fields + YAML
  /// preview + the Submit button at the bottom) lays out at once. The form is
  /// a lazy `ListView`; on the default 800×600 surface the Submit button sits
  /// below the fold and is never built, so it can't be found or tapped.
  Future<void> pumpForm(WidgetTester tester, _FakeCommunityService fake) async {
    await tester.binding.setSurfaceSize(const Size(1000, 3000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(harness(fake));
    await tester.pumpAndSettle();
  }

  /// The lone Submit [FilledButton] at the bottom of the form.
  FilledButton submitButton(WidgetTester tester) =>
      tester.widget<FilledButton>(find.byType(FilledButton));

  /// Enter a fully-valid set of values into the four text fields.
  Future<void> fillValid(WidgetTester tester, {String name = 'good-mcp'}) async {
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), name);
    await tester.enterText(fields.at(1), 'A community MCP for testing.');
    await tester.enterText(fields.at(2), 'built-locally');
    await tester.enterText(fields.at(3), '8080');
    await tester.pump();
  }

  group('Submit New form (T-MP-17 / AC-SUB-5)', () {
    testWidgets('invalid input keeps Submit disabled and never calls create()',
        (tester) async {
      final fake = _FakeCommunityService(okResult());
      await pumpForm(tester, fake);

      // Pristine, empty form → Submit disabled.
      expect(submitButton(tester).onPressed, isNull,
          reason: 'an empty form is invalid → Submit must be disabled');

      // Everything valid EXCEPT the port (80 is below the 1024 floor).
      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'good-mcp');
      await tester.enterText(fields.at(1), 'A community MCP for testing.');
      await tester.enterText(fields.at(2), 'built-locally');
      await tester.enterText(fields.at(3), '80');
      await tester.pump();
      expect(submitButton(tester).onPressed, isNull,
          reason: 'port 80 < 1024 → form invalid → Submit stays disabled');

      // Fix the port → the form becomes valid → the button enables.
      await tester.enterText(fields.at(3), '8080');
      await tester.pump();
      expect(submitButton(tester).onPressed, isNotNull,
          reason: 'a fully-valid form must enable Submit');

      expect(fake.createCalls, 0,
          reason: 'create() must never fire while the form was invalid');
    });

    testWidgets('valid input calls create() exactly once', (tester) async {
      final fake = _FakeCommunityService(okResult());
      await pumpForm(tester, fake);

      await fillValid(tester);
      expect(submitButton(tester).onPressed, isNotNull);

      await tester.ensureVisible(find.byType(FilledButton));
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();

      expect(fake.createCalls, 1,
          reason: 'a single Submit tap must POST exactly one create()');
      expect(fake.lastYamlBody, contains('name: good-mcp'),
          reason: 'the submitted YAML body must reflect the form state');
    });

    testWidgets('a 409 conflict surfaces an inline name-field error',
        (tester) async {
      final fake =
          _FakeCommunityService(const CreateSubmissionNameConflict('good-mcp'));
      await pumpForm(tester, fake);

      await fillValid(tester);
      await tester.ensureVisible(find.byType(FilledButton));
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();

      expect(fake.createCalls, 1);
      expect(find.text('An MCP with this name already exists.'), findsOneWidget,
          reason: 'a 409 must show the duplicate-name error inline, not as a '
              'SnackBar');
    });

    testWidgets('a 201 success clears the form and shows the View SnackBar',
        (tester) async {
      final fake = _FakeCommunityService(okResult());
      await pumpForm(tester, fake);

      await fillValid(tester);
      // The typed name is present (in the name field) before submitting.
      expect(find.text('good-mcp'), findsOneWidget);

      await tester.ensureVisible(find.byType(FilledButton));
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();

      expect(fake.createCalls, 1);
      // Form cleared: the typed name is gone from the field.
      expect(find.text('good-mcp'), findsNothing,
          reason: 'a 201 success must reset the form to a blank slate');
      // Confirmation SnackBar with a "View" action (AC-SUB-3).
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, 'View'), findsOneWidget,
          reason: "the success SnackBar must expose a 'View' action");
    });
  });
}
