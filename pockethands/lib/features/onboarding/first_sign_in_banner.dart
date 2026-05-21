// First-sign-in banner — the non-blocking "you can opt into MCPs"
// nudge a brand-new user sees at the top of the conversation list.
// T-AP2-FL6, PRD §6.1.
//
// PRD §6.1 steps 4-5 (verbatim):
//   "A non-blocking dismissable banner appears at top of conversation
//    list: 'Want to use Obsidian, Sentinel, or test apps in a browser?
//    Tap Settings → Global MCPs to opt in.'  ...  Banner disappears
//    after first dismissal OR after 3 days OR after first MCP opt-in."
//
// The banner is therefore visible only while ALL of these hold:
//   - it has never been dismissed,
//   - the user has never opted into any MCP,
//   - fewer than 3 days have elapsed since it was first shown.
//
// All three facts persist in `shared_preferences` so the decision
// survives an app restart (PRD: "persists dismissal").
//
// Design mirrors `onboarding_completion_store.dart` and
// `features/settings/theme/theme_controller.dart`: a
// [FirstSignInBannerStore] abstraction with a `shared_preferences`
// implementation plus an in-memory fake, injected via a Riverpod
// provider so widget tests never have to bootstrap the platform
// channel. The wall clock is likewise injected
// ([firstSignInBannerClockProvider]) so the 3-day decay is testable
// with a mocked clock.
//
// The "first MCP opt-in" hide-trigger is fed by
// [GlobalMcpsScreen] — its turn-ON path calls
// [FirstSignInBannerController.markMcpOptedIn] (T-AP2-FL6 wiring).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ─── Constants ───────────────────────────────────────────────────────

/// `shared_preferences` key: the banner has been manually dismissed.
const String kFirstSignInBannerDismissedPrefsKey =
    'first_sign_in_banner_dismissed';

/// `shared_preferences` key: the user has opted into ≥1 MCP, so the
/// nudge has served its purpose.
const String kFirstSignInBannerOptedInPrefsKey =
    'first_sign_in_banner_mcp_opted_in';

/// `shared_preferences` key: epoch-millis the banner was first shown.
/// Anchors the 3-day decay.
const String kFirstSignInBannerFirstSeenPrefsKey =
    'first_sign_in_banner_first_seen_ms';

/// How long the banner survives after first being shown (PRD §6.1
/// "after 3 days").
const Duration kFirstSignInBannerLifetime = Duration(days: 3);

/// The banner copy — verbatim from the PRD §6.1 mockup.
const String kFirstSignInBannerText =
    'Want to use Obsidian, Sentinel, or test apps in a browser? '
    'Tap Settings → Global MCPs to opt in.';

// ─── Persistence ─────────────────────────────────────────────────────

/// Immutable snapshot of the three persisted facts.
@immutable
class FirstSignInBannerPersisted {
  const FirstSignInBannerPersisted({
    required this.dismissed,
    required this.mcpOptedIn,
    required this.firstSeen,
  });

  final bool dismissed;
  final bool mcpOptedIn;

  /// When the banner was first shown — `null` until the banner module
  /// has run once for this install.
  final DateTime? firstSeen;
}

/// Minimal persistence surface so tests can swap the
/// `shared_preferences`-backed implementation for an in-memory fake
/// without bootstrapping the platform channel.
abstract class FirstSignInBannerStore {
  Future<FirstSignInBannerPersisted> load();
  Future<void> setDismissed();
  Future<void> setMcpOptedIn();
  Future<void> setFirstSeen(DateTime when);
}

/// Production [FirstSignInBannerStore] backed by `shared_preferences`.
class PrefsFirstSignInBannerStore implements FirstSignInBannerStore {
  const PrefsFirstSignInBannerStore();

  @override
  Future<FirstSignInBannerPersisted> load() async {
    final prefs = await SharedPreferences.getInstance();
    final ms = prefs.getInt(kFirstSignInBannerFirstSeenPrefsKey);
    return FirstSignInBannerPersisted(
      dismissed:
          prefs.getBool(kFirstSignInBannerDismissedPrefsKey) ?? false,
      mcpOptedIn:
          prefs.getBool(kFirstSignInBannerOptedInPrefsKey) ?? false,
      firstSeen:
          ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms),
    );
  }

  @override
  Future<void> setDismissed() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(kFirstSignInBannerDismissedPrefsKey, true);
  }

  @override
  Future<void> setMcpOptedIn() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(kFirstSignInBannerOptedInPrefsKey, true);
  }

  @override
  Future<void> setFirstSeen(DateTime when) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(
      kFirstSignInBannerFirstSeenPrefsKey,
      when.millisecondsSinceEpoch,
    );
  }
}

/// In-memory [FirstSignInBannerStore] for widget/unit tests. Construct
/// with explicit starting facts to simulate a returning user.
class InMemoryFirstSignInBannerStore implements FirstSignInBannerStore {
  InMemoryFirstSignInBannerStore({
    bool dismissed = false,
    bool mcpOptedIn = false,
    DateTime? firstSeen,
  })  : _dismissed = dismissed,
        _mcpOptedIn = mcpOptedIn,
        _firstSeen = firstSeen;

  bool _dismissed;
  bool _mcpOptedIn;
  DateTime? _firstSeen;

  /// Synchronous accessors for tests asserting on persisted state.
  bool get dismissedForTest => _dismissed;
  bool get mcpOptedInForTest => _mcpOptedIn;
  DateTime? get firstSeenForTest => _firstSeen;

  @override
  Future<FirstSignInBannerPersisted> load() async =>
      FirstSignInBannerPersisted(
        dismissed: _dismissed,
        mcpOptedIn: _mcpOptedIn,
        firstSeen: _firstSeen,
      );

  @override
  Future<void> setDismissed() async => _dismissed = true;

  @override
  Future<void> setMcpOptedIn() async => _mcpOptedIn = true;

  @override
  Future<void> setFirstSeen(DateTime when) async => _firstSeen = when;
}

/// Provider for the [FirstSignInBannerStore] implementation. Tests
/// override with
/// `firstSignInBannerStoreProvider.overrideWithValue(InMemory…())`.
final firstSignInBannerStoreProvider =
    Provider<FirstSignInBannerStore>(
  (ref) => const PrefsFirstSignInBannerStore(),
);

/// Injectable wall clock — overridden in tests to drive the 3-day
/// decay deterministically.
final firstSignInBannerClockProvider =
    Provider<DateTime Function()>((ref) => DateTime.now);

// ─── State + controller ──────────────────────────────────────────────

@immutable
class FirstSignInBannerState {
  const FirstSignInBannerState({
    this.hydrated = false,
    this.dismissed = false,
    this.mcpOptedIn = false,
    this.firstSeen,
  });

  /// True once the persisted facts have been read at least once. The
  /// banner never renders before this flips (so it cannot flash on
  /// the first frame, and a `shared_preferences` failure simply means
  /// the nudge is silently skipped).
  final bool hydrated;

  final bool dismissed;
  final bool mcpOptedIn;
  final DateTime? firstSeen;

  FirstSignInBannerState copyWith({
    bool? hydrated,
    bool? dismissed,
    bool? mcpOptedIn,
    DateTime? firstSeen,
  }) {
    return FirstSignInBannerState(
      hydrated: hydrated ?? this.hydrated,
      dismissed: dismissed ?? this.dismissed,
      mcpOptedIn: mcpOptedIn ?? this.mcpOptedIn,
      firstSeen: firstSeen ?? this.firstSeen,
    );
  }

  /// Pure visibility predicate (PRD §6.1). The banner shows only once
  /// hydration has succeeded and none of the three hide-triggers have
  /// fired: dismissal, an MCP opt-in, or 3 days elapsed.
  bool visibleAt(DateTime now) {
    if (!hydrated || dismissed || mcpOptedIn) return false;
    final seen = firstSeen;
    if (seen == null) return false;
    return now.difference(seen) < kFirstSignInBannerLifetime;
  }
}

/// Drives [FirstSignInBannerState]: hydrates from the store on first
/// build, stamps "first seen" if absent, and exposes the dismiss /
/// opt-in hide-triggers.
class FirstSignInBannerController
    extends Notifier<FirstSignInBannerState> {
  @override
  FirstSignInBannerState build() {
    unawaited(_hydrate());
    return const FirstSignInBannerState();
  }

  Future<void> _hydrate() async {
    final store = ref.read(firstSignInBannerStoreProvider);
    try {
      final loaded = await store.load();
      var firstSeen = loaded.firstSeen;
      if (firstSeen == null && !loaded.dismissed && !loaded.mcpOptedIn) {
        // First run of the banner module for this install: stamp
        // "first seen" now so the 3-day decay has an anchor.
        firstSeen = ref.read(firstSignInBannerClockProvider)();
        await store.setFirstSeen(firstSeen);
      }
      state = FirstSignInBannerState(
        hydrated: true,
        dismissed: loaded.dismissed,
        mcpOptedIn: loaded.mcpOptedIn,
        firstSeen: firstSeen,
      );
    } catch (_) {
      // `shared_preferences` unavailable (e.g. a widget test that did
      // not inject a fake store): leave `hydrated` false so the banner
      // simply never renders. A missing nudge is harmless.
    }
  }

  /// PRD §6.1 "first dismissal" hide-trigger.
  Future<void> dismiss() async {
    state = state.copyWith(dismissed: true);
    try {
      await ref.read(firstSignInBannerStoreProvider).setDismissed();
    } catch (_) {
      // Best-effort persistence — the in-memory flip already hid it.
    }
  }

  /// PRD §6.1 "first MCP opt-in" hide-trigger. Called by
  /// [GlobalMcpsScreen] when a toggle is flipped ON.
  Future<void> markMcpOptedIn() async {
    state = state.copyWith(mcpOptedIn: true);
    try {
      await ref.read(firstSignInBannerStoreProvider).setMcpOptedIn();
    } catch (_) {
      // Best-effort persistence — the in-memory flip already hid it.
    }
  }
}

final firstSignInBannerControllerProvider = NotifierProvider<
    FirstSignInBannerController, FirstSignInBannerState>(
  FirstSignInBannerController.new,
);

// ─── Widget ──────────────────────────────────────────────────────────

/// The first-sign-in banner (PRD §6.1). Renders a [MaterialBanner] at
/// the top of the conversation list while it should be visible, and
/// collapses to nothing otherwise — so callers can include it
/// unconditionally.
class FirstSignInBanner extends ConsumerWidget {
  const FirstSignInBanner({super.key});

  /// Widget key on the banner itself — lets tests assert presence.
  static const ValueKey<String> bannerKey =
      ValueKey<String>('first-sign-in-banner');

  /// Widget key on the dismiss action.
  static const ValueKey<String> dismissKey =
      ValueKey<String>('first-sign-in-banner-dismiss');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(firstSignInBannerControllerProvider);
    final now = ref.watch(firstSignInBannerClockProvider)();
    if (!state.visibleAt(now)) return const SizedBox.shrink();

    final scheme = Theme.of(context).colorScheme;
    return MaterialBanner(
      key: bannerKey,
      backgroundColor: scheme.surfaceContainerHighest,
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
      leading: Icon(Icons.extension_outlined, color: scheme.primary),
      content: const Text(kFirstSignInBannerText),
      actions: [
        TextButton(
          key: dismissKey,
          onPressed: () => unawaited(
            ref
                .read(firstSignInBannerControllerProvider.notifier)
                .dismiss(),
          ),
          child: const Text('Dismiss'),
        ),
      ],
    );
  }
}
