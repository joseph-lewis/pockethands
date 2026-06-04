// Local, device-only persistence for the user's LAST-USED LLM profile, so a
// brand-new chat defaults to the model they last picked instead of forcing a
// reselect every time (tracker T13a).
//
// Behaviour the PRD asks for:
//   - When the user switches the model for a chat (the app-bar model badge →
//     `switch_profile`), remember that profile name here.
//   - When a NEW chat is created, prefer the remembered profile IF it's still
//     one of the user's saved profiles; otherwise fall back to the server's
//     active/default profile. This "valid → use it, invalid → fall back"
//     decision is the pure [resolveDefaultProfile] resolver below (unit-tested).
//
// We store only the profile NAME (its stable id / URL path segment — see
// `LlmProfile.name`). No model string, no key — just the pointer.
//
// Design mirrors `ComposerDraftStore` / `OnboardingCompletionStore`: a tiny
// abstract surface so tests inject an in-memory fake instead of bootstrapping
// the `shared_preferences` mock channel.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// `shared_preferences` key holding the last-used LLM profile name. The PRD
/// names this key explicitly (`chat.last_used_model_profile`).
const String kLastUsedModelProfileKey = 'chat.last_used_model_profile';

/// Pure resolver: pick the profile a new chat should default to.
///
/// Returns [persisted] when it is a non-empty name that still appears in the
/// user's [available] profiles. Otherwise returns [serverDefault] (which may
/// itself be null — callers then let the server choose its own active profile).
///
/// This is the heart of T13a and is what the unit test exercises: "persisted id
/// still valid → use it; invalid → fallback to default".
String? resolveDefaultProfile({
  required String? persisted,
  required Iterable<String> available,
  required String? serverDefault,
}) {
  final name = persisted?.trim();
  if (name != null && name.isNotEmpty && available.contains(name)) {
    return name;
  }
  return serverDefault;
}

/// Minimal persistence surface. Tests swap the `shared_preferences`-backed
/// implementation for [InMemoryLastUsedModelStore].
abstract class LastUsedModelStore {
  /// Return the remembered profile name, or `null` if none / blank.
  Future<String?> read();

  /// Persist [profileName] as the last-used model. A blank name DELETES the
  /// key so we never store an empty pointer.
  Future<void> write(String profileName);
}

/// Production store backed by `shared_preferences`.
class PrefsLastUsedModelStore implements LastUsedModelStore {
  const PrefsLastUsedModelStore();

  @override
  Future<String?> read() async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getString(kLastUsedModelProfileKey);
    if (v == null || v.trim().isEmpty) return null;
    return v.trim();
  }

  @override
  Future<void> write(String profileName) async {
    final prefs = await SharedPreferences.getInstance();
    final name = profileName.trim();
    if (name.isEmpty) {
      await prefs.remove(kLastUsedModelProfileKey);
      return;
    }
    await prefs.setString(kLastUsedModelProfileKey, name);
  }
}

/// In-memory store for widget/unit tests.
class InMemoryLastUsedModelStore implements LastUsedModelStore {
  InMemoryLastUsedModelStore([String? initial]) : _value = initial?.trim();

  String? _value;

  /// Synchronous peek for test assertions.
  String? peek() => _value;

  @override
  Future<String?> read() async {
    final v = _value;
    return (v == null || v.isEmpty) ? null : v;
  }

  @override
  Future<void> write(String profileName) async {
    final name = profileName.trim();
    _value = name.isEmpty ? null : name;
  }
}

/// Injectable store provider. Tests override with an
/// [InMemoryLastUsedModelStore].
final lastUsedModelStoreProvider = Provider<LastUsedModelStore>(
  (ref) => const PrefsLastUsedModelStore(),
);

/// Test guard so a rename of the key flips a unit test red.
@visibleForTesting
String lastUsedModelProfileKeyForTest() => kLastUsedModelProfileKey;
