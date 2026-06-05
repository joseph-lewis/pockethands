// Hybrid Local-EDIT PRD §4.4 / T-H3 — the hunk diff engine (diff_hunks.dart):
// before→after is split into ordered hunks, and accepting an arbitrary SUBSET of
// hunks reconstructs exactly the intended text. Round-trip is exact (all hunks →
// after; no hunks → before), including trailing-newline state.

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/local_edit/diff_hunks.dart';

void main() {
  test('identical text yields zero hunks', () {
    final d = FileDiff('a\nb\nc\n', 'a\nb\nc\n');
    expect(d.hunks, isEmpty);
    expect(d.applyAccepted({}), 'a\nb\nc\n');
  });

  test('a single middle-line edit is one hunk', () {
    final d = FileDiff('a\nb\nc\n', 'a\nB\nc\n');
    expect(d.hunks, hasLength(1));
    final h = d.hunks.single;
    expect(h.removed, ['b']);
    expect(h.added, ['B']);
    expect(h.isInsertion, isFalse);
    expect(h.isDeletion, isFalse);
  });

  test('full round-trip: all accepted == after, none accepted == before', () {
    const before = 'line1\nline2\nline3\nline4\n';
    const after = 'line1\nCHANGED\nline3\nADDED\nline4\n';
    final d = FileDiff(before, after);
    expect(d.applyAccepted({for (final h in d.hunks) h.index}), after);
    expect(d.applyAccepted(const <int>{}), before);
  });

  test('two separate edits are two independent hunks; accept just one', () {
    const before = 'a\nb\nc\nd\ne\n';
    const after = 'a\nB\nc\nD\ne\n';
    final d = FileDiff(before, after);
    expect(d.hunks, hasLength(2));
    // Accept only the first hunk (b→B), reject the second (d→D).
    final onlyFirst = d.applyAccepted({d.hunks.first.index});
    expect(onlyFirst, 'a\nB\nc\nd\ne\n');
    // Accept only the second.
    final onlySecond = d.applyAccepted({d.hunks.last.index});
    expect(onlySecond, 'a\nb\nc\nD\ne\n');
  });

  test('pure insertion and pure deletion are classified', () {
    final ins = FileDiff('a\nc\n', 'a\nb\nc\n');
    expect(ins.hunks.single.isInsertion, isTrue);
    expect(ins.hunks.single.added, ['b']);

    final del = FileDiff('a\nb\nc\n', 'a\nc\n');
    expect(del.hunks.single.isDeletion, isTrue);
    expect(del.hunks.single.removed, ['b']);
  });

  test('trailing-newline state is preserved exactly', () {
    // before has trailing \n, after does not.
    final d = FileDiff('x\ny\n', 'x\nY');
    expect(d.applyAccepted({for (final h in d.hunks) h.index}), 'x\nY');
    expect(d.applyAccepted(const <int>{}), 'x\ny\n');
  });
}
