// Per-conversation composer mode: Agent (default) vs Ralph.
//
// PRD §3.1 (Phase 1): the composer gains an `Agent ⇄ Ralph` toggle. This
// file is the state + persistence layer ONLY — the toggle widget (T02), the
// mid-conversation switch wiring in `_send()` (T03), and the Ralph status
// strip (T06) are separate tracker tasks that build on top of this.
//
//   - **Agent** mode: normal turn-by-turn chat (today's behavior).
//   - **Ralph** mode: a plain request is synthesized into a checkbox PRD and
//     an autonomous Ralph Wiggum loop is auto-started (Phase 3).
//
// Mode is **per-conversation** and persisted LOCALLY (device-only), exactly
// like unsent composer drafts: it's a UI preference the server doesn't need
// to own. We mirror the `composer_draft_store.dart` design — a tiny abstract
// [ComposerModeStore] so widget/unit tests inject an in-memory fake instead
// of bootstrapping the `shared_preferences` mock channel — and reuse the same
// `shared_preferences` backing with a distinct key namespace.
//
// Persistence key (per PRD tracker T01): `mode:<conversationId>`, default
// `agent`. A conversation that has never had its mode changed reads back as
// [ComposerMode.agent].

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The two composer modes. `agent` is the default everywhere.
enum ComposerMode {
  /// Normal turn-by-turn coding chat (the default).
  agent,

  /// Ralph Wiggum loops mode: synthesize a PRD + run an autonomous loop.
  ralph;

  /// Stable wire/storage token for this mode. Used as the persisted value so
  /// adding a future mode (or reordering the enum) never silently remaps
  /// stored values to the wrong case.
  String get storageValue => name;

  /// Parse a stored token back into a mode, falling back to [agent] for any
  /// unknown / legacy / corrupt value (the safe default).
  static ComposerMode fromStorageValue(String? value) {
    for (final mode in ComposerMode.values) {
      if (mode.storageValue == value) return mode;
    }
    return ComposerMode.agent;
  }
}

/// Prefix applied to every composer-mode key in `shared_preferences` so mode
/// entries are namespaced away from drafts and the app's other values.
const String kComposerModeKeyPrefix = 'composer_mode.';

/// Build the stable mode key for a conversation. Per the tracker the logical
/// key is `mode:<conversationId>`; [kComposerModeKeyPrefix] is then prepended
/// by the store so the full prefs key is `composer_mode.mode:<id>`.
String composerModeKeyForConversation(String conversationId) =>
    'mode:${conversationId.trim()}';

/// Minimal persistence surface. Tests swap the `shared_preferences`-backed
/// implementation for [InMemoryComposerModeStore]. Mirrors
/// `ComposerDraftStore`.
abstract class ComposerModeStore {
  /// Return the stored mode for [key], or [ComposerMode.agent] (the default)
  /// if nothing has been stored yet.
  Future<ComposerMode> load(String key);

  /// Persist [mode] for [key]. Storing [ComposerMode.agent] (the default)
  /// DELETES the key instead of writing the default, so we never accumulate
  /// redundant entries — an absent key already reads back as `agent`.
  Future<void> save(String key, ComposerMode mode);
}

/// Production store backed by `shared_preferences`.
class PrefsComposerModeStore implements ComposerModeStore {
  const PrefsComposerModeStore();

  String _full(String key) => '$kComposerModeKeyPrefix$key';

  @override
  Future<ComposerMode> load(String key) async {
    final prefs = await SharedPreferences.getInstance();
    return ComposerMode.fromStorageValue(prefs.getString(_full(key)));
  }

  @override
  Future<void> save(String key, ComposerMode mode) async {
    final prefs = await SharedPreferences.getInstance();
    if (mode == ComposerMode.agent) {
      await prefs.remove(_full(key));
      return;
    }
    await prefs.setString(_full(key), mode.storageValue);
  }
}

/// In-memory store for widget/unit tests so they don't have to bootstrap the
/// `shared_preferences` mock channel.
class InMemoryComposerModeStore implements ComposerModeStore {
  InMemoryComposerModeStore([Map<String, ComposerMode>? initial])
      : _data = {...?initial};

  final Map<String, ComposerMode> _data;

  /// Synchronous peek for test assertions.
  ComposerMode? peek(String key) => _data[key];

  @override
  Future<ComposerMode> load(String key) async =>
      _data[key] ?? ComposerMode.agent;

  @override
  Future<void> save(String key, ComposerMode mode) async {
    if (mode == ComposerMode.agent) {
      _data.remove(key);
      return;
    }
    _data[key] = mode;
  }
}

/// Injectable store provider. Tests override with an
/// [InMemoryComposerModeStore].
final composerModeStoreProvider = Provider<ComposerModeStore>(
  (ref) => const PrefsComposerModeStore(),
);

/// Controller owning one conversation's composer mode. The in-memory state
/// starts at [ComposerMode.agent] (the safe default that renders on the first
/// frame) and is reconciled with the persisted value on the next tick via
/// [_bootstrap]. [setMode] flips the in-memory state immediately (so the UI is
/// responsive) and persists transactionally.
///
/// Why StateNotifier + family (not a plain StateProvider): mode is
/// per-conversation, persisted, and has a side-effecting setter — the same
/// shape as `MicButtonController` / the composer draft controllers.
class ComposerModeController extends StateNotifier<ComposerMode> {
  ComposerModeController({
    required ComposerModeStore store,
    required String conversationId,
  })  : _store = store,
        _key = composerModeKeyForConversation(conversationId),
        super(ComposerMode.agent) {
    _bootstrap();
  }

  final ComposerModeStore _store;
  final String _key;

  /// Set once the user explicitly picks a mode via [setMode]. The async
  /// [_bootstrap] must NOT clobber an explicit choice — even an explicit
  /// switch back to `agent` that lands before the persisted load resolves
  /// (checking `state == agent` alone can't tell that apart from the
  /// untouched default).
  bool _userTouched = false;

  Future<void> _bootstrap() async {
    ComposerMode persisted;
    try {
      persisted = await _store.load(_key);
    } catch (_) {
      // Bootstrap is best-effort reconciliation; the safe fallback is already
      // the current default. Swallow load failures so a flaky prefs channel
      // never surfaces as an unhandled async error from this fire-and-forget
      // constructor call.
      return;
    }
    if (!mounted) return;
    // Only adopt the persisted value if the user hasn't already made an
    // explicit choice while the load was in flight.
    if (!_userTouched && persisted != state) {
      state = persisted;
    }
  }

  /// Set the mode for this conversation, persisting it. Idempotent. Marks the
  /// controller as user-touched so a late [_bootstrap] won't override it.
  Future<void> setMode(ComposerMode mode) async {
    _userTouched = true;
    state = mode;
    await _store.save(_key, mode);
  }

  /// Convenience toggle between the two modes (used by the T02 toggle widget).
  Future<void> toggle() => setMode(
        state == ComposerMode.agent ? ComposerMode.ralph : ComposerMode.agent,
      );
}

/// Riverpod provider — one controller per `conversationId` so switching the
/// mode in one chat never clobbers another. AutoDispose so it tears down when
/// the chat closes; same family + autoDispose pattern as
/// `micButtonControllerProvider` and the composer draft controllers.
final composerModeControllerProvider = AutoDisposeStateNotifierProvider.family<
    ComposerModeController, ComposerMode, String>((ref, conversationId) {
  return ComposerModeController(
    store: ref.watch(composerModeStoreProvider),
    conversationId: conversationId,
  );
});

/// Test guard so a rename of the key prefix flips a unit test red.
@visibleForTesting
String composerModeKeyPrefixForTest() => kComposerModeKeyPrefix;
