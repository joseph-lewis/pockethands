// Local, device-only persistence for unsent composer text ("drafts").
//
// Issue 4 (PocketHands UX overhaul): unsent text the user has typed into a
// chat's composer — OR into the first-message box of a not-yet-created
// "New chat" — must survive:
//   - switching between chats,
//   - navigating away and back,
//   - closing / killing the app.
//
// The user explicitly chose LOCAL-ONLY persistence (no server round-trip for
// drafts): a draft is just text the agent hasn't seen yet, so there is no
// reason to create a server-side conversation for it. We store drafts in
// `shared_preferences` keyed by a stable per-target string:
//
//   - existing conversation  -> "conv:<conversationId>"
//   - new chat for a repo     -> "newchat:<git_provider>:<owner/repo>"
//
// The "new chat" key is repo+provider-scoped so a half-typed new chat for
// `owner/a` doesn't bleed into `owner/b`. When the user finally SENDS, the
// caller clears the draft (the text now lives in the real conversation /
// server transcript). When the user clears the field to empty, we delete the
// key so we don't accumulate empty entries.
//
// Design mirrors `OnboardingCompletionStore` / `ThemeModeStore`: a tiny
// abstract surface so widget tests inject an in-memory fake instead of
// bootstrapping the `shared_preferences` mock channel.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Prefix applied to every draft key in `shared_preferences` so draft
/// entries are namespaced away from the app's other persisted values.
const String kComposerDraftKeyPrefix = 'composer_draft.';

/// Build the stable draft key for an existing conversation.
String composerDraftKeyForConversation(String conversationId) =>
    'conv:${conversationId.trim()}';

/// Build the stable draft key for a not-yet-created "New chat" against a
/// specific repo on a specific provider. Provider is folded in so the same
/// `owner/repo` name on GitHub vs GitLab keeps independent drafts.
String composerDraftKeyForNewChat({
  required String gitProvider,
  required String fullName,
}) =>
    'newchat:${gitProvider.trim().toLowerCase()}:${fullName.trim()}';

/// Minimal persistence surface. Tests swap the `shared_preferences`-backed
/// implementation for [InMemoryComposerDraftStore].
abstract class ComposerDraftStore {
  /// Return the stored draft text for [key], or `null` if none.
  Future<String?> load(String key);

  /// Persist [text] for [key]. An empty / whitespace-only [text] DELETES the
  /// key instead of storing a blank value, so we never accumulate empties.
  Future<void> save(String key, String text);

  /// Remove the draft for [key] (called after a successful send).
  Future<void> clear(String key);
}

/// Production store backed by `shared_preferences`.
class PrefsComposerDraftStore implements ComposerDraftStore {
  const PrefsComposerDraftStore();

  String _full(String key) => '$kComposerDraftKeyPrefix$key';

  @override
  Future<String?> load(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getString(_full(key));
    if (v == null || v.isEmpty) return null;
    return v;
  }

  @override
  Future<void> save(String key, String text) async {
    final prefs = await SharedPreferences.getInstance();
    if (text.trim().isEmpty) {
      await prefs.remove(_full(key));
      return;
    }
    await prefs.setString(_full(key), text);
  }

  @override
  Future<void> clear(String key) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_full(key));
  }
}

/// In-memory store for widget/unit tests.
class InMemoryComposerDraftStore implements ComposerDraftStore {
  InMemoryComposerDraftStore([Map<String, String>? initial])
      : _data = {...?initial};

  final Map<String, String> _data;

  /// Synchronous peek for test assertions.
  String? peek(String key) => _data[key];

  @override
  Future<String?> load(String key) async {
    final v = _data[key];
    return (v == null || v.isEmpty) ? null : v;
  }

  @override
  Future<void> save(String key, String text) async {
    if (text.trim().isEmpty) {
      _data.remove(key);
      return;
    }
    _data[key] = text;
  }

  @override
  Future<void> clear(String key) async {
    _data.remove(key);
  }
}

/// Injectable store provider. Tests override with an
/// [InMemoryComposerDraftStore].
final composerDraftStoreProvider = Provider<ComposerDraftStore>(
  (ref) => const PrefsComposerDraftStore(),
);

/// Test guard so a rename of the key prefix flips a unit test red.
@visibleForTesting
String composerDraftKeyPrefixForTest() => kComposerDraftKeyPrefix;
