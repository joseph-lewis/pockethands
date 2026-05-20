// Persisted "onboarding wizard has been completed" flag.
//
// Tracker line (M8, PRD §7.8): "4-step first-run onboarding wizard
// replacing bare ServerConfigScreen". The PRD's verbatim spec:
//
//   "The whole flow stores progress so a partial completion can
//    resume on next launch."
//
// Concretely: we only need to know "did the user finish the wizard
// the first time around?". If yes, signed-in cold starts skip the
// wizard entirely and land on HomeScreen. If no — including the
// "user finished OAuth in a previous launch but force-killed the
// app before tapping Finish on step 4" edge case — the next launch
// puts them back on the wizard so step 4 (the default-model
// confirmation) can render.
//
// Design notes:
//
//   - The store is hidden behind a small [OnboardingCompletionStore]
//     abstraction so widget tests can inject an in-memory fake
//     instead of bootstrapping the `shared_preferences` mock
//     channel in every test file (same pattern as
//     `ThemeModeStore` in `features/settings/theme/theme_controller.dart`).
//
//   - The flag is exposed as a synchronous [bool] via
//     [onboardingCompletedProvider] so the router redirect — which
//     also runs synchronously — can consult it without juggling
//     AsyncValues. The first frame after cold start reads `false`
//     (the safe default — better to re-show the wizard for a moment
//     than to flash the HomeScreen for an unfinished install).
//     A no-op `Future` then kicks off the prefs read and flips the
//     provider to the persisted value on the next tick.
//
//   - The PRD calls this out as a router-affecting concern, hence
//     a `StateProvider<bool>` rather than a method on a Notifier:
//     `_AuthRouterListenable` in `app.dart` subscribes to it and
//     `notifyListeners()` whenever it flips, so the GoRouter's
//     `refreshListenable` re-runs `redirect()` and routes the
//     just-finished user from `/onboarding` to `/`.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persistence key under which the completion flag is stored.
/// Exposed so tests can pre-seed the prefs mock with a specific
/// starting state if they go that route (most tests use the
/// in-memory fake instead).
const String kOnboardingCompletedPrefsKey = 'onboarding_completed';

/// Minimal persistence surface so tests can swap the
/// `shared_preferences`-backed implementation for an in-memory fake.
abstract class OnboardingCompletionStore {
  /// Read the persisted flag. Returns `false` if nothing has been
  /// stored yet (the first-run path).
  Future<bool> load();

  /// Persist `true`. Idempotent — calling twice has no extra effect.
  Future<void> markCompleted();
}

/// Production [OnboardingCompletionStore] backed by `shared_preferences`.
class PrefsOnboardingCompletionStore implements OnboardingCompletionStore {
  const PrefsOnboardingCompletionStore();

  @override
  Future<bool> load() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(kOnboardingCompletedPrefsKey) ?? false;
  }

  @override
  Future<void> markCompleted() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(kOnboardingCompletedPrefsKey, true);
  }
}

/// In-memory [OnboardingCompletionStore] for widget/unit tests so
/// they don't have to bootstrap the `shared_preferences` mock channel.
/// Construct with `initial: true` to simulate a returning user who
/// has already finished the wizard at least once.
class InMemoryOnboardingCompletionStore implements OnboardingCompletionStore {
  InMemoryOnboardingCompletionStore({bool initial = false})
      : _completed = initial;

  bool _completed;

  /// Synchronous accessor for tests that want to assert on the
  /// persisted state without awaiting [load].
  bool get completedForTest => _completed;

  @override
  Future<bool> load() async => _completed;

  @override
  Future<void> markCompleted() async {
    _completed = true;
  }
}

/// Provider for the [OnboardingCompletionStore] implementation.
/// Tests override with `onboardingCompletionStoreProvider
///   .overrideWithValue(InMemoryOnboardingCompletionStore(initial: true))`
/// to simulate post-first-run cold starts.
final onboardingCompletionStoreProvider =
    Provider<OnboardingCompletionStore>(
  (ref) => const PrefsOnboardingCompletionStore(),
);

/// Synchronous mirror of the persisted flag. The router redirect
/// reads this on every navigation; the [OnboardingController]'s
/// `finish()` method flips it to `true` after persisting.
///
/// Initial value is `false` — the safe default. On cold start with
/// `shared_preferences` available, [bootstrapOnboardingCompletion]
/// (mounted in `PocketHandsApp.initState`) reads the persisted value
/// and flips this provider on the next tick if it was already `true`
/// from a prior session.
final onboardingCompletedProvider = StateProvider<bool>((ref) => false);

/// Notifier that drives [onboardingCompletedProvider] through the
/// completion-store. Tests call `markCompleted()` directly via this
/// notifier; production code does the same via the
/// [OnboardingController].
class OnboardingCompletionController extends Notifier<bool> {
  @override
  bool build() => ref.watch(onboardingCompletedProvider);

  /// Persist `true` to the configured store AND flip the in-memory
  /// state provider that the router subscribes to. Idempotent.
  Future<void> markCompleted() async {
    final store = ref.read(onboardingCompletionStoreProvider);
    await store.markCompleted();
    ref.read(onboardingCompletedProvider.notifier).state = true;
  }

  /// Read the persisted flag from the store and reflect it in the
  /// state provider. Called once at app startup so a returning user
  /// (who finished onboarding on a previous launch) skips the wizard
  /// even though the in-memory default is `false`.
  Future<void> bootstrap() async {
    final store = ref.read(onboardingCompletionStoreProvider);
    final persisted = await store.load();
    if (persisted) {
      ref.read(onboardingCompletedProvider.notifier).state = true;
    }
  }
}

/// Public-facing controller. Use this instead of poking
/// [onboardingCompletedProvider] directly so the side-effect of
/// persisting to the store happens transactionally.
final onboardingCompletionControllerProvider =
    NotifierProvider<OnboardingCompletionController, bool>(
  OnboardingCompletionController.new,
);

/// Test helper: assert that the constants haven't drifted. Kept as a
/// `@visibleForTesting` no-op pure-Dart guard so a future rename of
/// the prefs key produces a green-to-red signal in the unit suite.
@visibleForTesting
String onboardingCompletedPrefsKeyForTest() =>
    kOnboardingCompletedPrefsKey;
