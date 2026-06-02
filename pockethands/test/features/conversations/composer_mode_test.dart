// Unit tests for the per-conversation composer mode state + persistence
// layer (PRD Phase 1, tracker T01). Covers the enum, the key builder, the
// in-memory store, and the family controller (default agent, switch, persist,
// per-conversation isolation, bootstrap from a persisted value).

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/composer_mode.dart';

void main() {
  group('ComposerMode enum', () {
    test('has exactly agent and ralph, in that order', () {
      expect(ComposerMode.values, [ComposerMode.agent, ComposerMode.ralph]);
    });

    test('storageValue is the enum name', () {
      expect(ComposerMode.agent.storageValue, 'agent');
      expect(ComposerMode.ralph.storageValue, 'ralph');
    });

    test('fromStorageValue round-trips known values', () {
      expect(ComposerMode.fromStorageValue('agent'), ComposerMode.agent);
      expect(ComposerMode.fromStorageValue('ralph'), ComposerMode.ralph);
    });

    test('fromStorageValue falls back to agent for unknown/null', () {
      expect(ComposerMode.fromStorageValue(null), ComposerMode.agent);
      expect(ComposerMode.fromStorageValue(''), ComposerMode.agent);
      expect(ComposerMode.fromStorageValue('legacy'), ComposerMode.agent);
    });
  });

  group('composerModeKeyForConversation', () {
    test('builds the mode:<id> logical key and trims', () {
      expect(composerModeKeyForConversation('abc'), 'mode:abc');
      expect(composerModeKeyForConversation('  abc  '), 'mode:abc');
    });

    test('key prefix constant is stable', () {
      expect(composerModeKeyPrefixForTest(), 'composer_mode.');
    });
  });

  group('InMemoryComposerModeStore', () {
    test('absent key loads as agent (the default)', () async {
      final store = InMemoryComposerModeStore();
      expect(await store.load('mode:x'), ComposerMode.agent);
    });

    test('saving ralph persists; saving agent deletes the key', () async {
      final store = InMemoryComposerModeStore();
      await store.save('mode:x', ComposerMode.ralph);
      expect(store.peek('mode:x'), ComposerMode.ralph);
      expect(await store.load('mode:x'), ComposerMode.ralph);

      await store.save('mode:x', ComposerMode.agent);
      expect(store.peek('mode:x'), isNull);
      expect(await store.load('mode:x'), ComposerMode.agent);
    });
  });

  group('composerModeControllerProvider', () {
    ProviderContainer makeContainer(InMemoryComposerModeStore store) {
      return ProviderContainer(
        overrides: [composerModeStoreProvider.overrideWithValue(store)],
      );
    }

    test('defaults to agent for a fresh conversation', () async {
      final container = makeContainer(InMemoryComposerModeStore());
      addTearDown(container.dispose);
      expect(
        container.read(composerModeControllerProvider('conv-1')),
        ComposerMode.agent,
      );
    });

    test('setMode flips state and persists to the store', () async {
      final store = InMemoryComposerModeStore();
      final container = makeContainer(store);
      addTearDown(container.dispose);

      await container
          .read(composerModeControllerProvider('conv-1').notifier)
          .setMode(ComposerMode.ralph);

      expect(
        container.read(composerModeControllerProvider('conv-1')),
        ComposerMode.ralph,
      );
      expect(store.peek('mode:conv-1'), ComposerMode.ralph);
    });

    test('toggle alternates between agent and ralph', () async {
      final store = InMemoryComposerModeStore();
      final container = makeContainer(store);
      addTearDown(container.dispose);

      final notifier =
          container.read(composerModeControllerProvider('conv-1').notifier);
      await notifier.toggle();
      expect(
        container.read(composerModeControllerProvider('conv-1')),
        ComposerMode.ralph,
      );
      await notifier.toggle();
      expect(
        container.read(composerModeControllerProvider('conv-1')),
        ComposerMode.agent,
      );
    });

    test('mode is isolated per conversation', () async {
      final store = InMemoryComposerModeStore();
      final container = makeContainer(store);
      addTearDown(container.dispose);

      await container
          .read(composerModeControllerProvider('conv-1').notifier)
          .setMode(ComposerMode.ralph);

      expect(
        container.read(composerModeControllerProvider('conv-1')),
        ComposerMode.ralph,
      );
      expect(
        container.read(composerModeControllerProvider('conv-2')),
        ComposerMode.agent,
      );
    });

    test('bootstraps from a persisted ralph value on next tick', () async {
      final store = InMemoryComposerModeStore({'mode:conv-9': ComposerMode.ralph});
      final container = makeContainer(store);
      addTearDown(container.dispose);

      // Keep a listener so the AutoDispose provider isn't torn down across the
      // await (which would rebuild a fresh agent-default controller).
      final sub =
          container.listen(composerModeControllerProvider('conv-9'), (_, _) {});
      addTearDown(sub.close);

      // First read returns the safe default synchronously...
      expect(sub.read(), ComposerMode.agent);
      // ...then the async bootstrap reconciles with the persisted value.
      await Future<void>.delayed(Duration.zero);
      expect(sub.read(), ComposerMode.ralph);
    });

    test('explicit switch to agent before bootstrap resolves is not '
        'resurrected to the persisted ralph value', () async {
      final store = InMemoryComposerModeStore({'mode:conv-9': ComposerMode.ralph});
      final container = makeContainer(store);
      addTearDown(container.dispose);

      final sub =
          container.listen(composerModeControllerProvider('conv-9'), (_, _) {});
      addTearDown(sub.close);

      // User explicitly picks agent on the first frame, before the async load
      // of the persisted `ralph` value completes.
      await container
          .read(composerModeControllerProvider('conv-9').notifier)
          .setMode(ComposerMode.agent);

      // Let the in-flight bootstrap resolve; it must NOT clobber the explicit
      // choice back to the stale persisted ralph.
      await Future<void>.delayed(Duration.zero);
      expect(sub.read(), ComposerMode.agent);
      expect(store.peek('mode:conv-9'), isNull);
    });

    test('a pre-warmed ralph seeds the controller on its FIRST sync read '
        '(frame 0, no bootstrap tick needed)', () {
      // F-A1: the navigation/startup layer pre-warmed this conversation's
      // persisted mode. The controller must seed frame-0 state from it — the
      // very first synchronous read (no awaits, no timers) is already ralph,
      // unlike the bootstrap path above where the first read is the agent
      // default. This is the no-flicker guarantee.
      addTearDown(resetPrewarmedComposerModesForTest);
      prewarmComposerMode('conv-pw', ComposerMode.ralph);
      final container = makeContainer(InMemoryComposerModeStore());
      addTearDown(container.dispose);
      expect(
        container.read(composerModeControllerProvider('conv-pw')),
        ComposerMode.ralph,
      );
    });

    test('the pre-warm cache is consumed once — a second controller for the '
        'same conversation falls back to the default', () {
      addTearDown(resetPrewarmedComposerModesForTest);
      prewarmComposerMode('conv-pw', ComposerMode.ralph);

      final c1 = makeContainer(InMemoryComposerModeStore());
      addTearDown(c1.dispose);
      expect(
        c1.read(composerModeControllerProvider('conv-pw')),
        ComposerMode.ralph,
      );

      // Fresh container = fresh controller; the cache entry was cleared on
      // first consumption, so it can't leak into an unrelated controller.
      final c2 = makeContainer(InMemoryComposerModeStore());
      addTearDown(c2.dispose);
      expect(
        c2.read(composerModeControllerProvider('conv-pw')),
        ComposerMode.agent,
      );
    });

    test('prewarmAllComposerModes warms ralph entries (and skips agent) so '
        'frame-0 reads match the persisted store', () async {
      addTearDown(resetPrewarmedComposerModesForTest);
      final store = InMemoryComposerModeStore({
        composerModeKeyForConversation('ralphy'): ComposerMode.ralph,
      });
      await prewarmAllComposerModes(store);

      final container = makeContainer(store);
      addTearDown(container.dispose);
      // Pre-warmed → frame-0 ralph.
      expect(
        container.read(composerModeControllerProvider('ralphy')),
        ComposerMode.ralph,
      );
      // Never persisted / never warmed → frame-0 agent default.
      expect(
        container.read(composerModeControllerProvider('agenty')),
        ComposerMode.agent,
      );
    });

    test('prewarmAllComposerModes swallows a store failure and leaves the '
        'cache empty', () async {
      addTearDown(resetPrewarmedComposerModesForTest);
      await prewarmAllComposerModes(_ThrowingComposerModeStore());
      final container = makeContainer(InMemoryComposerModeStore());
      addTearDown(container.dispose);
      expect(
        container.read(composerModeControllerProvider('conv-1')),
        ComposerMode.agent,
      );
    });

    test('bootstrap swallows a store load failure and keeps the default',
        () async {
      final container = ProviderContainer(
        overrides: [
          composerModeStoreProvider
              .overrideWithValue(_ThrowingComposerModeStore()),
        ],
      );
      addTearDown(container.dispose);

      final sub =
          container.listen(composerModeControllerProvider('conv-x'), (_, _) {});
      addTearDown(sub.close);

      expect(sub.read(), ComposerMode.agent);
      // No unhandled async error should escape; state stays at the default.
      await Future<void>.delayed(Duration.zero);
      expect(sub.read(), ComposerMode.agent);
    });
  });
}

/// Store whose [load] always throws, to exercise the bootstrap error path.
class _ThrowingComposerModeStore implements ComposerModeStore {
  @override
  Future<ComposerMode> load(String key) async =>
      throw StateError('prefs unavailable');

  @override
  Future<void> save(String key, ComposerMode mode) async {}

  @override
  Future<Map<String, ComposerMode>> loadAll() async =>
      throw StateError('prefs unavailable');
}
