// Unit tests for the last-used-model default (tracker T13a).
//
// The required test per the PRD: the "persisted id still valid → use it;
// invalid → fallback to default" resolver. Also covers the in-memory store
// round-trip and that the model badge seeds its label from the persisted
// value on construction.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/conversations/last_used_model_store.dart';
import 'package:pockethands/features/conversations/model_badge.dart';

void main() {
  group('resolveDefaultProfile (T13a resolver)', () {
    const available = ['opus', 'haiku', 'sonnet'];

    test('persisted id still valid → use it', () {
      expect(
        resolveDefaultProfile(
          persisted: 'haiku',
          available: available,
          serverDefault: 'opus',
        ),
        'haiku',
      );
    });

    test('persisted id invalid (not in list) → fallback to server default', () {
      expect(
        resolveDefaultProfile(
          persisted: 'gpt-legacy',
          available: available,
          serverDefault: 'opus',
        ),
        'opus',
      );
    });

    test('persisted null → fallback to server default', () {
      expect(
        resolveDefaultProfile(
          persisted: null,
          available: available,
          serverDefault: 'opus',
        ),
        'opus',
      );
    });

    test('persisted blank/whitespace → fallback to server default', () {
      expect(
        resolveDefaultProfile(
          persisted: '   ',
          available: available,
          serverDefault: 'opus',
        ),
        'opus',
      );
    });

    test('persisted trimmed before matching', () {
      expect(
        resolveDefaultProfile(
          persisted: '  haiku  ',
          available: available,
          serverDefault: 'opus',
        ),
        'haiku',
      );
    });

    test('valid persisted wins even when server default is null', () {
      expect(
        resolveDefaultProfile(
          persisted: 'sonnet',
          available: available,
          serverDefault: null,
        ),
        'sonnet',
      );
    });

    test('invalid persisted AND null server default → null (server chooses)',
        () {
      expect(
        resolveDefaultProfile(
          persisted: 'ghost',
          available: available,
          serverDefault: null,
        ),
        isNull,
      );
    });

    test('empty profile list → never returns the persisted value', () {
      expect(
        resolveDefaultProfile(
          persisted: 'opus',
          available: const <String>[],
          serverDefault: 'fallback',
        ),
        'fallback',
      );
    });
  });

  group('InMemoryLastUsedModelStore', () {
    test('write then read round-trips', () async {
      final store = InMemoryLastUsedModelStore();
      expect(await store.read(), isNull);
      await store.write('opus');
      expect(await store.read(), 'opus');
      expect(store.peek(), 'opus');
    });

    test('write trims; blank write clears the value', () async {
      final store = InMemoryLastUsedModelStore('haiku');
      expect(await store.read(), 'haiku');
      await store.write('  sonnet  ');
      expect(await store.read(), 'sonnet');
      await store.write('   ');
      expect(await store.read(), isNull);
    });

    test('initial value is trimmed', () async {
      final store = InMemoryLastUsedModelStore('  opus ');
      expect(await store.read(), 'opus');
    });
  });

  group('ModelBadgeController seeds from persisted default', () {
    test('badge label adopts the persisted last-used profile on construct',
        () async {
      final container = ProviderContainer(
        overrides: [
          lastUsedModelStoreProvider.overrideWithValue(
            InMemoryLastUsedModelStore('haiku'),
          ),
        ],
      );
      addTearDown(container.dispose);

      // Keep the autoDispose controller alive for the duration of the test.
      // Listening also constructs the controller, which kicks off the async
      // persisted-default load in its constructor.
      container.listen(
        modelBadgeControllerProvider('conv-1'),
        (_, _) {},
        fireImmediately: true,
      );
      // Let the fire-and-forget read complete.
      await Future<void>.delayed(Duration.zero);

      expect(
        container.read(modelBadgeControllerProvider('conv-1')).currentProfileName,
        'haiku',
      );
    });

    test('no persisted value → badge stays unseeded (shows generic label)',
        () async {
      final container = ProviderContainer(
        overrides: [
          lastUsedModelStoreProvider.overrideWithValue(
            InMemoryLastUsedModelStore(),
          ),
        ],
      );
      addTearDown(container.dispose);

      container.listen(
        modelBadgeControllerProvider('conv-2'),
        (_, _) {},
        fireImmediately: true,
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        container.read(modelBadgeControllerProvider('conv-2')).currentProfileName,
        isNull,
      );
    });
  });
}
