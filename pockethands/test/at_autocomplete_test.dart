// Tests for the @ autocomplete controller (tracker line
// "@ autocomplete with pagination + ignore patterns + cache
// invalidation").
//
// All tests run synchronously against an injected `_FakeSandboxFsService`
// (Riverpod override) — they never touch the network. Mirrors the
// fake-service pattern used by iter-15 image-picker, iter-17 file
// picker, and iter-18 clipboard tests.

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/server/server_config.dart';
import 'package:pockethands/features/conversations/at_autocomplete_controller.dart';
import 'package:pockethands/features/conversations/sandbox_fs_service.dart';

class _FakeSandboxFsService implements SandboxFsService {
  _FakeSandboxFsService();

  /// Programmable response queue per directory. Each call to
  /// `list(directory: X)` shifts the head off `responses[X]`. When
  /// the queue is empty for a directory, returns an empty Ok.
  final Map<String, List<SandboxFsListResult>> responses = {};
  final List<({String dir, int offset, int limit})> calls = [];

  void enqueue(String dir, SandboxFsListResult result) {
    responses.putIfAbsent(dir, () => []).add(result);
  }

  @override
  Future<SandboxFsListResult> list({
    required String baseUrl,
    required String conversationId,
    required String directory,
    int limit = 50,
    int offset = 0,
    CancelToken? cancelToken,
  }) async {
    calls.add((dir: directory, offset: offset, limit: limit));
    final queue = responses[directory];
    if (queue == null || queue.isEmpty) {
      return const SandboxFsListOk(
        entries: <SandboxFsEntry>[],
        hasMore: false,
      );
    }
    return queue.removeAt(0);
  }

  // Unused private members satisfied via `noSuchMethod`.
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ProviderContainer _makeContainer(_FakeSandboxFsService fake) {
  final container = ProviderContainer(
    overrides: [
      sandboxFsServiceProvider.overrideWithValue(fake),
      serverConfigProvider.overrideWith(ServerConfigController.new),
    ],
  );
  return container;
}

/// Hold a long-lived subscription so an autoDispose provider doesn't
/// tear down between `read()` calls in the test. Caller MUST cancel
/// the returned subscription in a tearDown.
ProviderSubscription<AtAutocompleteState> _pin(
  ProviderContainer container,
  String conversationId,
) {
  return container.listen<AtAutocompleteState>(
    atAutocompleteControllerProvider(conversationId),
    (_, _) {},
    fireImmediately: true,
  );
}

SandboxFsEntry _file(String name, {String? path}) => SandboxFsEntry(
      name: name,
      path: path ?? '/workspace/project/repo/$name',
      isDirectory: false,
    );

SandboxFsEntry _dir(String name, {String? path}) => SandboxFsEntry(
      name: name,
      path: path ?? '/workspace/project/repo/$name',
      isDirectory: true,
    );

void main() {
  group('detectTrigger', () {
    test('start-of-string @ → live', () {
      final t = detectTrigger('@foo', 4);
      expect(t, isNotNull);
      expect(t!.triggerStart, 0);
      expect(t.query, 'foo');
    });

    test('@ preceded by space → live', () {
      final t = detectTrigger('hello @bar', 10);
      expect(t, isNotNull);
      expect(t!.query, 'bar');
      expect(t.triggerStart, 6);
    });

    test('@ embedded in word (email-like) → null', () {
      expect(detectTrigger('foo@bar', 7), isNull);
    });

    test('whitespace after @ dismisses', () {
      // Query "foo " contains a space → not live.
      expect(detectTrigger('@foo ', 5), isNull);
    });

    test('cursor at 0 → null', () {
      expect(detectTrigger('@foo', 0), isNull);
    });

    test('no @ in scan range → null', () {
      expect(detectTrigger('hello world', 11), isNull);
    });

    test('only the @ (empty query) → live', () {
      final t = detectTrigger('@', 1);
      expect(t, isNotNull);
      expect(t!.query, '');
    });
  });

  group('fuzzy match / score', () {
    test('subsequence match', () {
      expect(fuzzyMatchForTest('main.dart', 'mdt'), isTrue);
      expect(fuzzyMatchForTest('main.dart', 'xyz'), isFalse);
    });

    test('prefix earns the biggest bonus', () {
      final prefix = fuzzyScoreForTest('main.dart', 'mai');
      final tail = fuzzyScoreForTest('format_main.dart', 'mai');
      expect(prefix, greaterThan(tail));
    });

    test('consecutive matches outrank gapped', () {
      final consecutive = fuzzyScoreForTest('readme.md', 'read');
      final gapped = fuzzyScoreForTest('rxexaxdxmxe.md', 'read');
      expect(consecutive, greaterThan(gapped));
    });
  });

  group('applyInsertion', () {
    test('replaces @query slice with path + trailing space', () {
      final r = applyInsertion(
        text: 'see @lib/m',
        triggerStart: 4,
        cursor: 10,
        insertion: '/workspace/project/repo/lib/main.dart',
      );
      expect(r.text, 'see /workspace/project/repo/lib/main.dart ');
      expect(r.cursor, r.text.length);
    });

    test('preserves text after the cursor', () {
      final r = applyInsertion(
        text: 'before @x after',
        triggerStart: 7,
        cursor: 9,
        insertion: '/p/f.dart',
      );
      expect(r.text, 'before /p/f.dart  after');
    });
  });

  group('AtAutocompleteController', () {
    test('first @ opens overlay and triggers a fetch', () async {
      final fake = _FakeSandboxFsService();
      fake.enqueue(
        kDefaultSandboxRoot,
        SandboxFsListOk(
          entries: [
            _dir('repo'),
            _file('README.md',
                path: '$kDefaultSandboxRoot/README.md'),
          ],
          hasMore: false,
        ),
      );
      final container = _makeContainer(fake);
      addTearDown(container.dispose);
      final sub = _pin(container, 'c1');
      addTearDown(sub.close);

      final notifier = container
          .read(atAutocompleteControllerProvider('c1').notifier);
      expect(container.read(atAutocompleteControllerProvider('c1')).visible,
          isFalse);

      notifier.onTextChanged('@', 1);
      // Allow the awaited fetch to settle.
      await Future<void>.delayed(Duration.zero);

      final s = container.read(atAutocompleteControllerProvider('c1'));
      expect(s.visible, isTrue);
      expect(s.entries.map((e) => e.name), containsAll(['repo', 'README.md']));
      expect(fake.calls.single.dir, kDefaultSandboxRoot);
      expect(fake.calls.single.offset, 0);
    });

    test('fuzzy filter narrows entries on query', () async {
      final fake = _FakeSandboxFsService();
      fake.enqueue(
        kDefaultSandboxRoot,
        SandboxFsListOk(
          entries: [
            _file('main.dart'),
            _file('pubspec.yaml'),
            _file('README.md'),
          ],
          hasMore: false,
        ),
      );
      final container = _makeContainer(fake);
      addTearDown(container.dispose);
      final sub = _pin(container, 'c1');
      addTearDown(sub.close);

      final notifier = container
          .read(atAutocompleteControllerProvider('c1').notifier);
      notifier.onTextChanged('@mai', 4);
      await Future<void>.delayed(Duration.zero);

      final s = container.read(atAutocompleteControllerProvider('c1'));
      final filtered = s.filteredEntries.map((e) => e.name).toList();
      expect(filtered.first, 'main.dart');
      expect(filtered, isNot(contains('pubspec.yaml')));
    });

    test('ignore patterns hide .git / node_modules by default', () async {
      final fake = _FakeSandboxFsService();
      fake.enqueue(
        kDefaultSandboxRoot,
        SandboxFsListOk(
          entries: [
            _dir('.git'),
            _dir('node_modules'),
            _dir('lib'),
            _file('main.dart'),
          ],
          hasMore: false,
        ),
      );
      final container = _makeContainer(fake);
      addTearDown(container.dispose);
      final sub = _pin(container, 'c1');
      addTearDown(sub.close);

      final notifier = container
          .read(atAutocompleteControllerProvider('c1').notifier);
      notifier.onTextChanged('@', 1);
      await Future<void>.delayed(Duration.zero);

      final names = container
          .read(atAutocompleteControllerProvider('c1'))
          .entries
          .map((e) => e.name)
          .toList();
      expect(names, ['lib', 'main.dart']);
    });

    test('showIgnored exposes hidden entries on re-fetch', () async {
      final fake = _FakeSandboxFsService();
      fake.enqueue(
        kDefaultSandboxRoot,
        SandboxFsListOk(
          entries: [
            _dir('.git'),
            _file('main.dart'),
          ],
          hasMore: false,
        ),
      );
      fake.enqueue(
        kDefaultSandboxRoot,
        SandboxFsListOk(
          entries: [
            _dir('.git'),
            _file('main.dart'),
          ],
          hasMore: false,
        ),
      );
      final container = _makeContainer(fake);
      addTearDown(container.dispose);
      final sub = _pin(container, 'c1');
      addTearDown(sub.close);

      final notifier = container
          .read(atAutocompleteControllerProvider('c1').notifier);
      notifier.onTextChanged('@', 1);
      await Future<void>.delayed(Duration.zero);
      notifier.setShowIgnored(true);
      await Future<void>.delayed(Duration.zero);

      final names = container
          .read(atAutocompleteControllerProvider('c1'))
          .entries
          .map((e) => e.name)
          .toList();
      expect(names, containsAll(['.git', 'main.dart']));
    });

    test('descend loads the new directory and ascend goes back', () async {
      final fake = _FakeSandboxFsService();
      fake.enqueue(
        kDefaultSandboxRoot,
        SandboxFsListOk(
          entries: [_dir('lib', path: '/workspace/project/lib')],
          hasMore: false,
        ),
      );
      fake.enqueue(
        '/workspace/project/lib',
        SandboxFsListOk(
          entries: [
            _file('main.dart',
                path: '/workspace/project/lib/main.dart'),
          ],
          hasMore: false,
        ),
      );
      // ascend back to root → cache hit (no enqueue).
      final container = _makeContainer(fake);
      addTearDown(container.dispose);
      final sub = _pin(container, 'c1');
      addTearDown(sub.close);

      final notifier = container
          .read(atAutocompleteControllerProvider('c1').notifier);
      notifier.onTextChanged('@', 1);
      await Future<void>.delayed(Duration.zero);

      final libRow = container
          .read(atAutocompleteControllerProvider('c1'))
          .entries
          .firstWhere((e) => e.name == 'lib');
      notifier.descend(libRow);
      await Future<void>.delayed(Duration.zero);

      final after = container.read(atAutocompleteControllerProvider('c1'));
      expect(after.currentDirectory, '/workspace/project/lib');
      expect(after.entries.single.name, 'main.dart');

      notifier.ascend();
      await Future<void>.delayed(Duration.zero);
      final back = container.read(atAutocompleteControllerProvider('c1'));
      expect(back.currentDirectory, kDefaultSandboxRoot);
      expect(back.entries.first.name, 'lib');
      // Cache served the second visit — no extra root fetch.
      final rootCalls =
          fake.calls.where((c) => c.dir == kDefaultSandboxRoot).length;
      expect(rootCalls, 1);
    });

    test('loadMore appends the next page', () async {
      final fake = _FakeSandboxFsService();
      fake.enqueue(
        kDefaultSandboxRoot,
        SandboxFsListOk(
          entries: List.generate(
            kAtAutocompletePageSize,
            (i) => _file('f$i'),
          ),
          hasMore: true,
        ),
      );
      fake.enqueue(
        kDefaultSandboxRoot,
        SandboxFsListOk(
          entries: List.generate(5, (i) => _file('g$i')),
          hasMore: false,
        ),
      );
      final container = _makeContainer(fake);
      addTearDown(container.dispose);
      final sub = _pin(container, 'c1');
      addTearDown(sub.close);

      final notifier = container
          .read(atAutocompleteControllerProvider('c1').notifier);
      notifier.onTextChanged('@', 1);
      await Future<void>.delayed(Duration.zero);
      expect(container.read(atAutocompleteControllerProvider('c1')).hasMore,
          isTrue);

      await notifier.loadMore();
      await Future<void>.delayed(Duration.zero);
      final s = container.read(atAutocompleteControllerProvider('c1'));
      expect(s.entries.length, kAtAutocompletePageSize + 5);
      expect(s.hasMore, isFalse);

      expect(fake.calls.last.offset, kAtAutocompletePageSize);
    });

    test('select on a file returns inserted text + cursor and dismisses',
        () async {
      final fake = _FakeSandboxFsService();
      fake.enqueue(
        kDefaultSandboxRoot,
        SandboxFsListOk(
          entries: [
            _file('main.dart',
                path: '/workspace/project/repo/lib/main.dart'),
          ],
          hasMore: false,
        ),
      );
      final container = _makeContainer(fake);
      addTearDown(container.dispose);
      final sub = _pin(container, 'c1');
      addTearDown(sub.close);

      final notifier = container
          .read(atAutocompleteControllerProvider('c1').notifier);
      notifier.onTextChanged('hello @mai', 10);
      await Future<void>.delayed(Duration.zero);

      final entry = container
          .read(atAutocompleteControllerProvider('c1'))
          .entries
          .single;
      final out = notifier.select(
        entry: entry,
        composerText: 'hello @mai',
      );
      expect(out, isNotNull);
      expect(out!.text, 'hello /workspace/project/repo/lib/main.dart ');
      expect(out.cursor, out.text.length);

      // Overlay dismissed.
      expect(container.read(atAutocompleteControllerProvider('c1')).visible,
          isFalse);
    });

    test('select returns null for a directory entry', () async {
      final fake = _FakeSandboxFsService();
      fake.enqueue(
        kDefaultSandboxRoot,
        SandboxFsListOk(
          entries: [_dir('lib')],
          hasMore: false,
        ),
      );
      final container = _makeContainer(fake);
      addTearDown(container.dispose);
      final sub = _pin(container, 'c1');
      addTearDown(sub.close);

      final notifier = container
          .read(atAutocompleteControllerProvider('c1').notifier);
      notifier.onTextChanged('@', 1);
      await Future<void>.delayed(Duration.zero);
      final entry = container
          .read(atAutocompleteControllerProvider('c1'))
          .entries
          .single;
      final out = notifier.select(entry: entry, composerText: '@');
      expect(out, isNull);
    });

    test('cache hit on re-open of same directory', () async {
      final fake = _FakeSandboxFsService();
      fake.enqueue(
        kDefaultSandboxRoot,
        SandboxFsListOk(
          entries: [_file('one')],
          hasMore: false,
        ),
      );
      final container = _makeContainer(fake);
      addTearDown(container.dispose);
      final sub = _pin(container, 'c1');
      addTearDown(sub.close);

      final notifier = container
          .read(atAutocompleteControllerProvider('c1').notifier);
      notifier.onTextChanged('@', 1);
      await Future<void>.delayed(Duration.zero);
      notifier.dismiss();
      notifier.onTextChanged('@', 1);
      await Future<void>.delayed(Duration.zero);
      // Only the FIRST open triggered a fetch — the second served from cache.
      expect(
          fake.calls.where((c) => c.dir == kDefaultSandboxRoot).length, 1);
    });

    test('revision bump invalidates the cache', () async {
      final fake = _FakeSandboxFsService();
      fake.enqueue(
        kDefaultSandboxRoot,
        SandboxFsListOk(
          entries: [_file('one')],
          hasMore: false,
        ),
      );
      fake.enqueue(
        kDefaultSandboxRoot,
        SandboxFsListOk(
          entries: [_file('two')],
          hasMore: false,
        ),
      );
      final container = _makeContainer(fake);
      addTearDown(container.dispose);
      final sub = _pin(container, 'c1');
      addTearDown(sub.close);

      final notifier = container
          .read(atAutocompleteControllerProvider('c1').notifier);
      notifier.onTextChanged('@', 1);
      await Future<void>.delayed(Duration.zero);
      notifier.dismiss();

      // Simulate the chat poller noticing a write_file observation.
      container
          .read(atAutocompleteRevisionProvider('c1').notifier)
          .state = 1;

      notifier.onTextChanged('@', 1);
      await Future<void>.delayed(Duration.zero);

      final names = container
          .read(atAutocompleteControllerProvider('c1'))
          .entries
          .map((e) => e.name)
          .toList();
      expect(names, ['two']);
      // Two fetches now: initial + post-bump.
      expect(
          fake.calls.where((c) => c.dir == kDefaultSandboxRoot).length, 2);
    });

    test('error surfaces a retry-friendly errorMessage', () async {
      final fake = _FakeSandboxFsService();
      fake.enqueue(
        kDefaultSandboxRoot,
        const SandboxFsListError('boom'),
      );
      final container = _makeContainer(fake);
      addTearDown(container.dispose);
      final sub = _pin(container, 'c1');
      addTearDown(sub.close);

      final notifier = container
          .read(atAutocompleteControllerProvider('c1').notifier);
      notifier.onTextChanged('@', 1);
      await Future<void>.delayed(Duration.zero);
      final s = container.read(atAutocompleteControllerProvider('c1'));
      expect(s.errorMessage, contains('boom'));
      expect(s.entries, isEmpty);
    });

    test('whitespace after @ dismisses overlay', () async {
      final fake = _FakeSandboxFsService();
      fake.enqueue(
        kDefaultSandboxRoot,
        SandboxFsListOk(
          entries: [_file('a')],
          hasMore: false,
        ),
      );
      final container = _makeContainer(fake);
      addTearDown(container.dispose);
      final sub = _pin(container, 'c1');
      addTearDown(sub.close);

      final notifier = container
          .read(atAutocompleteControllerProvider('c1').notifier);
      notifier.onTextChanged('@a', 2);
      await Future<void>.delayed(Duration.zero);
      expect(container.read(atAutocompleteControllerProvider('c1')).visible,
          isTrue);
      // Type a space after the chip → trigger dies.
      notifier.onTextChanged('@a ', 3);
      expect(container.read(atAutocompleteControllerProvider('c1')).visible,
          isFalse);
    });
  });
}
