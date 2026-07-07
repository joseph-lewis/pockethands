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

/// `shared_preferences` key holding the last-used LOCAL (on-device) model id,
/// or absent when the last-used model was a cloud profile.
///
/// WHY a SEPARATE key (bug fix 2026-06-20): [kLastUsedModelProfileKey] stores a
/// human label/name only — it is ambiguous (a local model's `displayName` could
/// collide with a server profile name) and, crucially, the badge had no way to
/// know the remembered model was LOCAL. So a brand-new chat showed the local
/// model's name on the badge but never BOUND a `local` [LlmProfile] into
/// `selectedModelProfileProvider` — meaning `resolveChatLane` saw a null profile
/// and routed the send to the SERVER (the "Warming up your sandbox…" banner +
/// "Connection timed out / Check Tailscale" error on a device with no server
/// reachability). Persisting the unambiguous model id lets a new chat
/// deterministically rebuild the local profile and stay on-device.
const String kLastUsedLocalModelIdKey = 'chat.last_used_local_model_id';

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

  /// Return the remembered last-used LOCAL (on-device) model id, or `null` when
  /// the last-used model was a cloud profile (or none has been picked yet).
  Future<String?> readLocalModelId();

  /// Persist [modelId] as the last-used LOCAL model id. A blank id DELETES the
  /// key. Pass `null`/blank from the cloud path to CLEAR it, so a later cloud
  /// pick correctly stops a new chat from defaulting back to a local model.
  Future<void> writeLocalModelId(String? modelId);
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

  @override
  Future<String?> readLocalModelId() async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getString(kLastUsedLocalModelIdKey);
    if (v == null || v.trim().isEmpty) return null;
    return v.trim();
  }

  @override
  Future<void> writeLocalModelId(String? modelId) async {
    final prefs = await SharedPreferences.getInstance();
    final id = modelId?.trim() ?? '';
    if (id.isEmpty) {
      await prefs.remove(kLastUsedLocalModelIdKey);
      return;
    }
    await prefs.setString(kLastUsedLocalModelIdKey, id);
  }
}

/// In-memory store for widget/unit tests.
class InMemoryLastUsedModelStore implements LastUsedModelStore {
  InMemoryLastUsedModelStore([String? initial, String? initialLocalModelId])
      : _value = initial?.trim(),
        _localModelId = initialLocalModelId?.trim();

  String? _value;
  String? _localModelId;

  /// Synchronous peek for test assertions.
  String? peek() => _value;

  /// Synchronous peek for the local-model-id slot (test assertions).
  String? peekLocalModelId() => _localModelId;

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

  @override
  Future<String?> readLocalModelId() async {
    final v = _localModelId;
    return (v == null || v.isEmpty) ? null : v;
  }

  @override
  Future<void> writeLocalModelId(String? modelId) async {
    final id = modelId?.trim() ?? '';
    _localModelId = id.isEmpty ? null : id;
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
