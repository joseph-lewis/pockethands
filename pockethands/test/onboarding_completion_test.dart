// Unit tests for the onboarding-completion store + controller
// (M8 / PRD §7.8 — 4-step wizard's persisted "wizard finished" flag).
//
// Covers:
//   - [InMemoryOnboardingCompletionStore] default + initial:true + idempotent
//     markCompleted.
//   - [OnboardingCompletionController.markCompleted] flips the state
//     provider AND persists to the configured store.
//   - [OnboardingCompletionController.bootstrap] reads the persisted
//     flag and flips the state provider when `true`; leaves it `false`
//     when the store is fresh.
//   - The prefs-key constant is exposed for the guard test (a future
//     rename would otherwise be a silent migration).

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/onboarding/onboarding_completion_store.dart';

void main() {
  group('InMemoryOnboardingCompletionStore', () {
    test('defaults to false', () async {
      final store = InMemoryOnboardingCompletionStore();
      expect(await store.load(), isFalse);
      expect(store.completedForTest, isFalse);
    });

    test('initial:true seeds the store as completed', () async {
      final store = InMemoryOnboardingCompletionStore(initial: true);
      expect(await store.load(), isTrue);
    });

    test('markCompleted is idempotent', () async {
      final store = InMemoryOnboardingCompletionStore();
      await store.markCompleted();
      await store.markCompleted();
      expect(await store.load(), isTrue);
    });
  });

  group('OnboardingCompletionController', () {
    test('default state is false', () {
      final container = ProviderContainer(
        overrides: [
          onboardingCompletionStoreProvider
              .overrideWithValue(InMemoryOnboardingCompletionStore()),
        ],
      );
      addTearDown(container.dispose);

      expect(container.read(onboardingCompletedProvider), isFalse);
      expect(
        container.read(onboardingCompletionControllerProvider),
        isFalse,
      );
    });

    test('markCompleted flips state provider AND persists to the store',
        () async {
      final store = InMemoryOnboardingCompletionStore();
      final container = ProviderContainer(
        overrides: [
          onboardingCompletionStoreProvider.overrideWithValue(store),
        ],
      );
      addTearDown(container.dispose);

      await container
          .read(onboardingCompletionControllerProvider.notifier)
          .markCompleted();

      expect(container.read(onboardingCompletedProvider), isTrue);
      expect(
        container.read(onboardingCompletionControllerProvider),
        isTrue,
      );
      expect(await store.load(), isTrue);
    });

    test('bootstrap reads persisted true and flips the state provider',
        () async {
      final store = InMemoryOnboardingCompletionStore(initial: true);
      final container = ProviderContainer(
        overrides: [
          onboardingCompletionStoreProvider.overrideWithValue(store),
        ],
      );
      addTearDown(container.dispose);

      // Before bootstrap the synchronous default is still `false` —
      // the router redirect deliberately reads the safe default
      // until the persisted value resolves.
      expect(container.read(onboardingCompletedProvider), isFalse);

      await container
          .read(onboardingCompletionControllerProvider.notifier)
          .bootstrap();

      expect(container.read(onboardingCompletedProvider), isTrue);
    });

    test('bootstrap leaves state alone when nothing is persisted',
        () async {
      final store = InMemoryOnboardingCompletionStore();
      final container = ProviderContainer(
        overrides: [
          onboardingCompletionStoreProvider.overrideWithValue(store),
        ],
      );
      addTearDown(container.dispose);

      await container
          .read(onboardingCompletionControllerProvider.notifier)
          .bootstrap();

      expect(container.read(onboardingCompletedProvider), isFalse);
    });
  });

  group('Constants', () {
    test('prefs key has not drifted', () {
      // Guards against an accidental rename — a silent migration of
      // the key on disk would log out every returning user.
      expect(kOnboardingCompletedPrefsKey, 'onboarding_completed');
      expect(
        onboardingCompletedPrefsKeyForTest(),
        kOnboardingCompletedPrefsKey,
      );
    });
  });
}
