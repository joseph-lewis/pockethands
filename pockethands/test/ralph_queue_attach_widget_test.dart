// Widget + parser tests for T-RP-K3.5 —
// `lib/widgets/ralph_queue_attach_widget.dart`.
//
// Covers the task's exit criteria — "widget test picks a valid PRD →
// preview renders; picks an invalid one (no H1) → shows error":
//   - RalphPrdPreview.parse / fromMarkdown extracts the FIRST H1,
//     ignores H2+, skips fenced code blocks, and counts the
//     `- [ ]` / `- [x]` task checkboxes.
//   - Picking a valid PRD renders the markdown preview with its
//     title + task count, and confirming hands back a
//     SlashCommandAttachment.
//   - Picking a PRD with no H1 shows the error card (no confirm).
//   - Picking a PRD with an H1 but no task checkboxes shows the
//     error card.
//   - A non-UTF-8 file shows the error card.
//   - Cancelling the picker leaves the widget in its initial state.
//   - Re-picking from the error state recovers to a valid preview.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/services/file_attachment_service.dart';
import 'package:pockethands/services/slash_command_handler.dart'
    show SlashCommandAttachment;
import 'package:pockethands/widgets/ralph_queue_attach_widget.dart';

// ─── Fixtures ───────────────────────────────────────────────────────

const String _validPrd = '''
# Auth Refactor PRD

Some intro prose.

## Tasks

- [ ] T1 — first task
- [ ] T2 — second task
- [x] T3 — already done
''';

const String _noHeadingPrd = '''
Just some prose with no level-1 heading.

- [ ] T1 — a task
''';

const String _noCheckboxPrd = '''
# A PRD With No Tasks

Lots of prose but the author forgot the task list entirely.
''';

PickedFile _file(String name, String text) =>
    PickedFile(bytes: Uint8List.fromList(utf8.encode(text)), name: name);

// ─── Fake picker (mutable so re-pick tests can swap the result) ─────

class _FakeFilePicker implements FileAttachmentService {
  PickedFile? file;
  bool throwError = false;
  int calls = 0;

  @override
  Future<PickedFile?> pickFile() async {
    calls++;
    if (throwError) {
      throw FileAttachmentException('picker exploded');
    }
    return file;
  }
}

// ─── Pump helper ────────────────────────────────────────────────────

Future<_FakeFilePicker> _pump(
  WidgetTester tester, {
  required _FakeFilePicker picker,
  required ValueChanged<SlashCommandAttachment> onAttach,
  String confirmLabel = 'Attach PRD',
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        fileAttachmentServiceProvider.overrideWithValue(picker),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: RalphQueueAttachWidget(
              onAttach: onAttach,
              confirmLabel: confirmLabel,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return picker;
}

void main() {
  // ─── Parser ───────────────────────────────────────────────────────

  group('RalphPrdPreview.fromMarkdown', () {
    test('extracts the first H1, ignores H2 and later H1s', () {
      final p = RalphPrdPreview.fromMarkdown('prd.md', _validPrd);
      expect(p.title, 'Auth Refactor PRD');
    });

    test('counts unchecked + checked task checkboxes', () {
      final p = RalphPrdPreview.fromMarkdown('prd.md', _validPrd);
      expect(p.uncheckedCount, 2);
      expect(p.checkedCount, 1);
      expect(p.checkboxCount, 3);
      expect(p.isValid, isTrue);
    });

    test('does not pick up headings or checkboxes inside a code fence', () {
      const fenced = '''
# Real Title

```
# Not a heading
- [ ] not a task
```

- [ ] T1 — the only real task
''';
      final p = RalphPrdPreview.fromMarkdown('prd.md', fenced);
      expect(p.title, 'Real Title');
      expect(p.checkboxCount, 1);
    });

    test('strips closed-ATX trailing hashes from the title', () {
      final p = RalphPrdPreview.fromMarkdown('prd.md', '# Title Here #\n- [ ] x');
      expect(p.title, 'Title Here');
    });

    test('flags a PRD with no H1 as invalid', () {
      final p = RalphPrdPreview.fromMarkdown('prd.md', _noHeadingPrd);
      expect(p.title, isNull);
      expect(p.isValid, isFalse);
      expect(p.error, contains('# Title'));
    });

    test('flags a PRD with no task checkboxes as invalid', () {
      final p = RalphPrdPreview.fromMarkdown('prd.md', _noCheckboxPrd);
      expect(p.title, 'A PRD With No Tasks');
      expect(p.isValid, isFalse);
      expect(p.error, contains('- [ ]'));
    });

    test('flags an empty file as invalid', () {
      final p = RalphPrdPreview.fromMarkdown('prd.md', '   \n\n');
      expect(p.isValid, isFalse);
      expect(p.error, contains('empty'));
    });

    test('parse() flags a non-UTF-8 file as invalid', () {
      // 0xFF 0xFE is not valid UTF-8.
      final p = RalphPrdPreview.parse(
        'prd.md',
        Uint8List.fromList(<int>[0xFF, 0xFE, 0xFF]),
      );
      expect(p.isValid, isFalse);
      expect(p.error, contains('UTF-8'));
    });
  });

  // ─── Widget ───────────────────────────────────────────────────────

  testWidgets('initial render shows the pick button, no preview', (t) async {
    await _pump(t, picker: _FakeFilePicker(), onAttach: (_) {});
    expect(find.byKey(const Key('ralph-attach-pick-btn')), findsOneWidget);
    expect(find.byKey(const Key('ralph-attach-preview')), findsNothing);
    expect(find.byKey(const Key('ralph-attach-error')), findsNothing);
  });

  testWidgets('picking a valid PRD renders the markdown preview', (t) async {
    final picker = _FakeFilePicker()..file = _file('auth-prd.md', _validPrd);
    await _pump(t, picker: picker, onAttach: (_) {});

    await t.tap(find.byKey(const Key('ralph-attach-pick-btn')));
    await t.pumpAndSettle();

    expect(find.byKey(const Key('ralph-attach-preview')), findsOneWidget);
    expect(find.byKey(const Key('ralph-attach-markdown')), findsOneWidget);
    expect(find.text('Auth Refactor PRD'), findsWidgets);
    // 3 total checkboxes, 1 done.
    expect(find.textContaining('3 tasks'), findsWidgets);
    expect(find.byKey(const Key('ralph-attach-confirm-btn')), findsOneWidget);
    expect(find.byKey(const Key('ralph-attach-error')), findsNothing);
  });

  testWidgets('confirming a valid PRD fires onAttach with the attachment',
      (t) async {
    final picker = _FakeFilePicker()..file = _file('auth-prd.md', _validPrd);
    SlashCommandAttachment? captured;
    await _pump(
      t,
      picker: picker,
      onAttach: (a) => captured = a,
      confirmLabel: 'Start loop',
    );

    await t.tap(find.byKey(const Key('ralph-attach-pick-btn')));
    await t.pumpAndSettle();
    expect(find.text('Start loop'), findsOneWidget);

    await t.tap(find.byKey(const Key('ralph-attach-confirm-btn')));
    await t.pumpAndSettle();

    expect(captured, isNotNull);
    expect(captured!.filename, 'auth-prd.md');
    expect(captured!.prdMarkdown, _validPrd);
  });

  testWidgets('picking a PRD with no H1 shows the error card', (t) async {
    final picker = _FakeFilePicker()..file = _file('bad.md', _noHeadingPrd);
    SlashCommandAttachment? captured;
    await _pump(t, picker: picker, onAttach: (a) => captured = a);

    await t.tap(find.byKey(const Key('ralph-attach-pick-btn')));
    await t.pumpAndSettle();

    expect(find.byKey(const Key('ralph-attach-error')), findsOneWidget);
    expect(find.byKey(const Key('ralph-attach-preview')), findsNothing);
    expect(find.byKey(const Key('ralph-attach-confirm-btn')), findsNothing);
    expect(find.textContaining('# Title'), findsOneWidget);
    expect(captured, isNull);
  });

  testWidgets('picking a PRD with no checkboxes shows the error card',
      (t) async {
    final picker = _FakeFilePicker()..file = _file('bad.md', _noCheckboxPrd);
    await _pump(t, picker: picker, onAttach: (_) {});

    await t.tap(find.byKey(const Key('ralph-attach-pick-btn')));
    await t.pumpAndSettle();

    expect(find.byKey(const Key('ralph-attach-error')), findsOneWidget);
    expect(find.textContaining('- [ ]'), findsOneWidget);
  });

  testWidgets('picking a non-UTF-8 file shows the error card', (t) async {
    final picker = _FakeFilePicker()
      ..file = PickedFile(
        bytes: Uint8List.fromList(<int>[0xFF, 0xFE, 0x00]),
        name: 'binary.bin',
      );
    await _pump(t, picker: picker, onAttach: (_) {});

    await t.tap(find.byKey(const Key('ralph-attach-pick-btn')));
    await t.pumpAndSettle();

    expect(find.byKey(const Key('ralph-attach-error')), findsOneWidget);
    expect(find.textContaining('UTF-8'), findsOneWidget);
  });

  testWidgets('cancelling the picker leaves the initial state', (t) async {
    final picker = _FakeFilePicker(); // file == null ⇒ cancelled
    await _pump(t, picker: picker, onAttach: (_) {});

    await t.tap(find.byKey(const Key('ralph-attach-pick-btn')));
    await t.pumpAndSettle();

    expect(picker.calls, 1);
    expect(find.byKey(const Key('ralph-attach-pick-btn')), findsOneWidget);
    expect(find.byKey(const Key('ralph-attach-preview')), findsNothing);
    expect(find.byKey(const Key('ralph-attach-error')), findsNothing);
  });

  testWidgets('re-picking from the error state recovers to a valid preview',
      (t) async {
    final picker = _FakeFilePicker()..file = _file('bad.md', _noHeadingPrd);
    await _pump(t, picker: picker, onAttach: (_) {});

    // First pick — invalid.
    await t.tap(find.byKey(const Key('ralph-attach-pick-btn')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('ralph-attach-error')), findsOneWidget);

    // Swap in a good PRD, re-pick from the error card.
    picker.file = _file('good.md', _validPrd);
    await t.tap(find.byKey(const Key('ralph-attach-repick-btn')));
    await t.pumpAndSettle();

    expect(find.byKey(const Key('ralph-attach-error')), findsNothing);
    expect(find.byKey(const Key('ralph-attach-preview')), findsOneWidget);
    expect(picker.calls, 2);
  });

  testWidgets('a picker error surfaces as an error card', (t) async {
    final picker = _FakeFilePicker()..throwError = true;
    await _pump(t, picker: picker, onAttach: (_) {});

    await t.tap(find.byKey(const Key('ralph-attach-pick-btn')));
    await t.pumpAndSettle();

    expect(find.byKey(const Key('ralph-attach-error')), findsOneWidget);
    expect(find.textContaining('picker exploded'), findsOneWidget);
  });
}
