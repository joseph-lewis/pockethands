// Widget tests for SubmissionCard. Per PRD §3.3 + §8.1 the card must
// render cleanly at a 360px wide viewport with no horizontal overflow.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/mcp_community/models/community_submission.dart';
import 'package:pockethands/features/settings/mcp_community/models/submission_status.dart';
import 'package:pockethands/features/settings/mcp_community/widgets/submission_card.dart';

const _sub = CommunitySubmission(
  id: 'sub-1',
  name: 'my-cool-mcp',
  status: SubmissionStatus.pending,
  yamlBody: 'name: my-cool-mcp\n',
  submittedAt: '2026-05-25T17:00:00Z',
  description: 'A nifty MCP.',
);

Future<void> _pumpAt(WidgetTester tester, Widget child, double width) async {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(home: Scaffold(body: child)),
  );
}

void main() {
  testWidgets('renders title, badge, and chevron', (tester) async {
    await _pumpAt(
      tester,
      SubmissionCard(submission: _sub, onTap: () {}),
      360,
    );
    expect(find.text('my-cool-mcp'), findsOneWidget);
    expect(find.text('pending'), findsOneWidget); // badge label
    expect(find.byIcon(Icons.chevron_right), findsOneWidget);
  });

  testWidgets('tap invokes onTap', (tester) async {
    var taps = 0;
    await _pumpAt(
      tester,
      SubmissionCard(submission: _sub, onTap: () => taps++),
      360,
    );
    await tester.tap(find.byType(InkWell));
    await tester.pump();
    expect(taps, 1);
  });

  testWidgets('shows review-notes subtitle when present', (tester) async {
    const withNotes = CommunitySubmission(
      id: 'sub-2',
      name: 'rejected-mcp',
      status: SubmissionStatus.rejected,
      yamlBody: '',
      submittedAt: '2026-05-25T17:00:00Z',
      description: 'short desc',
      reviewNotes: 'rejected because of policy violations',
    );
    await _pumpAt(
      tester,
      SubmissionCard(submission: withNotes, onTap: () {}),
      360,
    );
    expect(
      find.text('rejected because of policy violations'),
      findsOneWidget,
    );
  });

  testWidgets('admin view shows submitter line when showSubmitter=true', (
    tester,
  ) async {
    const admin = CommunitySubmission(
      id: 'sub-3',
      name: 'admin-view',
      status: SubmissionStatus.pending,
      yamlBody: '',
      submittedAt: '2026-05-25T17:00:00Z',
      submitterUserSafeId: 'someone-else',
    );
    await _pumpAt(
      tester,
      SubmissionCard(
        submission: admin,
        onTap: () {},
        showSubmitter: true,
      ),
      360,
    );
    expect(find.text('by someone-else'), findsOneWidget);
  });

  testWidgets('renders without overflow at a 320px-wide viewport',
      (tester) async {
    const long = CommunitySubmission(
      id: 'sub-4',
      name: 'absolutely-extremely-long-mcp-name-that-must-truncate',
      status: SubmissionStatus.approved,
      yamlBody: '',
      submittedAt: '2026-05-25T17:00:00Z',
      description: 'a description that goes on and on and on and on and on',
    );
    final overflows = <FlutterErrorDetails>[];
    final prev = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      overflows.add(details);
    };
    await _pumpAt(
      tester,
      SubmissionCard(submission: long, onTap: () {}),
      320,
    );
    await tester.pump();
    FlutterError.onError = prev;
    final overflowErrors = overflows
        .where((d) => d.exceptionAsString().contains('overflowed'))
        .toList();
    expect(
      overflowErrors,
      isEmpty,
      reason: 'card overflowed at 320px: $overflowErrors',
    );
  });
}
