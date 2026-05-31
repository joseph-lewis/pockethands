// Widget tests for QuestionCard — the inline `pockethands.question.v1`
// answer card (PRD §4, Phase 2 "Tests: ... Flutter widget test for single +
// multi + Other").
//
// QuestionCard is pure UI: it builds an [AnswerRound] from the user's taps and
// hands it (plus a human-readable summary) to `onSubmit`. These tests drive the
// three answer shapes the PRD calls out and assert the assembled wire payload:
//   - single-select  → exactly one option id,
//   - multi-select   → several option ids,
//   - "Other"        → free text in `otherText`, no option ids.
// They also cover the always-present "Other" row, the disabled-until-answered
// Submit button, and the "Answer sent" locked state after a successful submit.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/conversations/question_card.dart';
import 'package:pockethands/services/structured_questions.dart';

QuestionRound _round({
  required String roundId,
  required bool multiSelect,
  int optionCount = 2,
}) {
  return QuestionRound(
    roundId: roundId,
    origin: QuestionOrigin.agentClarify,
    conversationId: 'conv-1',
    questions: <Question>[
      Question(
        id: 'q1',
        header: 'Storage',
        prompt: 'Where should drafts persist?',
        multiSelect: multiSelect,
        options: <QuestionOption>[
          for (var i = 1; i <= optionCount; i++)
            QuestionOption(id: 'o$i', label: 'Option $i'),
        ],
      ),
    ],
  );
}

/// Mutable holder the card's `onSubmit` writes into; the test reads it AFTER
/// the taps (a record/tuple would snapshot the still-null value at return).
class _SubmitCapture {
  AnswerRound? answer;
  String? summary;
}

/// Mounts the card and returns a holder updated when `onSubmit` fires.
Future<_SubmitCapture> _pumpCard(
  WidgetTester tester,
  QuestionRound round, {
  bool submitSucceeds = true,
}) async {
  final capture = _SubmitCapture();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: QuestionCard(
            round: round,
            onSubmit: (answer, summary) async {
              capture.answer = answer;
              capture.summary = summary;
              return submitSucceeds;
            },
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return capture;
}

Finder _submitFinder(String roundId) =>
    find.byKey(ValueKey('question-card-submit-$roundId'));

void main() {
  testWidgets('single-select: tapping one option yields exactly that id',
      (tester) async {
    final round = _round(roundId: 'qr_single', multiSelect: false);
    final capture = await _pumpCard(tester, round);

    // Submit is disabled until something is chosen.
    final submit = tester.widget<FilledButton>(_submitFinder('qr_single'));
    expect(submit.onPressed, isNull);

    await tester.tap(find.byKey(const ValueKey('option-q1-o2')));
    await tester.pumpAndSettle();
    await tester.tap(_submitFinder('qr_single'));
    await tester.pumpAndSettle();

    final answer = capture.answer;
    expect(answer, isNotNull);
    expect(answer!.roundId, 'qr_single');
    expect(answer.answers, hasLength(1));
    expect(answer.answers.first.questionId, 'q1');
    expect(answer.answers.first.selectedOptionIds, <String>['o2']);
    expect(answer.answers.first.otherText, isNull);
    // The card locks itself once the answer is sent.
    expect(find.text('Answer sent'), findsOneWidget);
  });

  testWidgets('single-select: a second tap replaces the first selection',
      (tester) async {
    final round = _round(roundId: 'qr_single2', multiSelect: false);
    final capture = await _pumpCard(tester, round);

    await tester.tap(find.byKey(const ValueKey('option-q1-o1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('option-q1-o2')));
    await tester.pumpAndSettle();
    await tester.tap(_submitFinder('qr_single2'));
    await tester.pumpAndSettle();

    expect(capture.answer!.answers.first.selectedOptionIds, <String>['o2']);
  });

  testWidgets('multi-select: several options are all captured', (tester) async {
    final round =
        _round(roundId: 'qr_multi', multiSelect: true, optionCount: 3);
    final capture = await _pumpCard(tester, round);

    await tester.tap(find.byKey(const ValueKey('option-q1-o1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('option-q1-o3')));
    await tester.pumpAndSettle();
    await tester.tap(_submitFinder('qr_multi'));
    await tester.pumpAndSettle();

    final ids = capture.answer!.answers.first.selectedOptionIds;
    expect(ids, containsAll(<String>['o1', 'o3']));
    expect(ids, isNot(contains('o2')));
    expect(capture.answer!.answers.first.otherText, isNull);
  });

  testWidgets('Other: free text is captured and no option id is set',
      (tester) async {
    final round = _round(roundId: 'qr_other', multiSelect: false);
    final capture = await _pumpCard(tester, round);

    // The "Other" row is always present even though the round did not opt in.
    final otherRow = find.byKey(const ValueKey('option-q1-other'));
    expect(otherRow, findsOneWidget);
    await tester.tap(otherRow);
    await tester.pumpAndSettle();

    // The free-text field appears once "Other" is chosen.
    final field = find.byKey(const ValueKey('question-q1-other-text'));
    expect(field, findsOneWidget);
    await tester.enterText(field, 'A custom approach');
    await tester.pumpAndSettle();

    await tester.tap(_submitFinder('qr_other'));
    await tester.pumpAndSettle();

    final answer = capture.answer!.answers.first;
    expect(answer.questionId, 'q1');
    expect(answer.selectedOptionIds, isEmpty);
    expect(answer.otherText, 'A custom approach');
    expect(capture.summary, contains('A custom approach'));
  });

  testWidgets('Other chosen but left blank does not enable submit',
      (tester) async {
    final round = _round(roundId: 'qr_blank', multiSelect: false);
    await _pumpCard(tester, round);

    await tester.tap(find.byKey(const ValueKey('option-q1-other')));
    await tester.pumpAndSettle();

    // No text typed → still nothing to answer → submit stays disabled.
    final submit = tester.widget<FilledButton>(_submitFinder('qr_blank'));
    expect(submit.onPressed, isNull);
  });

  testWidgets(
      'ralph_inloop: an in-loop escalation round renders + submits like Phase 2',
      (tester) async {
    // Phase 5: a below-threshold in-loop oracle question arrives as a
    // `ralph_inloop` round (with a ralph_project_id). The ONE shared card
    // must render and post the answer identically to an agent_clarify round —
    // origin/ralphProjectId are carried for routing, not for presentation.
    final round = QuestionRound(
      roundId: 'qr_inloop',
      origin: QuestionOrigin.ralphInloop,
      conversationId: 'conv-1',
      ralphProjectId: 'conv-1',
      questions: const <Question>[
        Question(
          id: 'q1',
          header: 'Approach',
          prompt: 'Which migration strategy?',
          options: <QuestionOption>[
            QuestionOption(id: 'o1', label: 'In-place'),
            QuestionOption(id: 'o2', label: 'Blue/green'),
          ],
        ),
      ],
    );
    final capture = await _pumpCard(tester, round);

    await tester.tap(find.byKey(const ValueKey('option-q1-o2')));
    await tester.pumpAndSettle();
    await tester.tap(_submitFinder('qr_inloop'));
    await tester.pumpAndSettle();

    // Answer round posts back correlated by the same round id.
    expect(capture.answer, isNotNull);
    expect(capture.answer!.roundId, 'qr_inloop');
    expect(capture.answer!.answers.single.selectedOptionIds, <String>['o2']);
    // The summary backs the confirmation bubble echoed into the transcript.
    expect(capture.summary, contains('Blue/green'));
    // The card locks itself once answered (the "answer sent" confirmation).
    expect(find.text('Answer sent'), findsOneWidget);
  });

  testWidgets('failed submit keeps the card editable with an error',
      (tester) async {
    final round = _round(roundId: 'qr_fail', multiSelect: false);
    await _pumpCard(tester, round, submitSucceeds: false);

    await tester.tap(find.byKey(const ValueKey('option-q1-o1')));
    await tester.pumpAndSettle();
    await tester.tap(_submitFinder('qr_fail'));
    await tester.pumpAndSettle();

    // Not locked — the user can retry.
    expect(find.text('Answer sent'), findsNothing);
    expect(_submitFinder('qr_fail'), findsOneWidget);
  });
}
