// Instant, AI-free chat title derivation + an in-memory hint store.
//
// WHY THIS EXISTS
// Chat titles are auto-generated SERVER-SIDE by a hidden LLM callback
// (`SetTitleCallbackProcessor` in upstream OpenHands) a few seconds after the
// conversation gets activity — the user never sees that call. But for the few
// seconds BEFORE that callback lands, a brand-new chat has only the generic
// `Conversation <hex5>` placeholder. When the user opens a new chat straight
// from the picker with a first message, we can show a recognisable title
// INSTANTLY by deriving a short (<=5 word) summary from that first message —
// no AI, no latency. The hidden AI title overrides it automatically once it
// arrives (see `conversationTitleProvider`: server title > local hint >
// fallback).
//
// This is DISPLAY-ONLY: it never writes to the server. The server stays the
// single source of truth for the persisted title; the local hint is a
// transient client-side veneer keyed by conversation id.

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Derive a short, human-readable title (<= [maxWords] words) from a user's
/// first message — no AI. Returns `null` when the message has no usable words
/// (empty / whitespace / only punctuation), so callers can fall back to the
/// generic label rather than show an empty title.
///
/// Rules (kept deliberately simple + deterministic so it's trivially testable):
///   - Strip leading markdown bullets / heading / quote marks on the first
///     non-empty line, plus inline emphasis/code ticks (mirrors the gocode-sync
///     `deriveTitleFromMessages` normalisation so phone + sync agree).
///   - Take the first non-empty LINE (a first message is often multi-line; the
///     first line is the gist), then the first [maxWords] whitespace words.
///   - Collapse internal whitespace, trim, and cap total length so a single
///     very long "word" (e.g. a pasted URL) can't blow out the app bar.
String? deriveLocalChatTitle(String? firstMessage, {int maxWords = 5}) {
  final raw = firstMessage?.trim();
  if (raw == null || raw.isEmpty) return null;

  // First non-empty line — the gist of a multi-line first message.
  String? line;
  for (final l in raw.split('\n')) {
    final t = l.trim();
    if (t.isNotEmpty) {
      line = t;
      break;
    }
  }
  if (line == null || line.isEmpty) return null;

  // Strip leading heading/bullet/quote marks + inline markdown emphasis/code
  // ticks + our zero-width tool sentinel (same normalisation as the sync side).
  final cleaned = line
      .replaceAll(RegExp(r'^[#>\-*+\s]+'), '')
      .replaceAll(RegExp(r'[*_`]+'), '')
      .replaceAll('\u200b', '')
      .trim();
  if (cleaned.isEmpty) return null;

  // First `maxWords` whitespace-delimited words.
  final words = cleaned
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .take(maxWords)
      .toList(growable: false);
  if (words.isEmpty) return null;

  var title = words.join(' ').trim();
  // Hard length cap so a pasted URL / very long token can't overflow the bar.
  const maxChars = 60;
  if (title.length > maxChars) {
    title = '${title.substring(0, maxChars).trimRight()}…';
  }
  return title.isEmpty ? null : title;
}

/// In-memory, client-side interim titles keyed by conversation id.
///
/// Populated the instant a new chat opens with a first message (see
/// `ChatScreen`), read by `conversationTitleProvider` and the chat-list row so
/// a brand-new chat shows a recognisable title immediately — BEFORE the hidden
/// server-side AI title callback lands and takes over. NOT persisted: it's a
/// transient display veneer that the authoritative server title supersedes.
final localChatTitleProvider =
    StateNotifierProvider<LocalChatTitleStore, Map<String, String>>(
  (ref) => LocalChatTitleStore(),
);

/// Tiny map-backed store for [localChatTitleProvider]. Idempotent `set` (first
/// non-empty hint per id wins) so a chat-screen rebuild can't clobber an
/// already-set hint, and a `clear` for when the chat is gone.
class LocalChatTitleStore extends StateNotifier<Map<String, String>> {
  LocalChatTitleStore() : super(const <String, String>{});

  /// Record an interim title for [conversationId]. No-op when [title] is null/
  /// blank or when a hint already exists for this id (first one wins — the
  /// first message is the most representative).
  void set(String conversationId, String? title) {
    final id = conversationId.trim();
    final t = title?.trim();
    if (id.isEmpty || t == null || t.isEmpty) return;
    if (state.containsKey(id)) return;
    state = {...state, id: t};
  }

  /// Read the interim title for [conversationId], or null if none.
  String? get(String conversationId) => state[conversationId.trim()];

  /// Forget the interim title for [conversationId] (e.g. on chat deletion).
  void clear(String conversationId) {
    final id = conversationId.trim();
    if (!state.containsKey(id)) return;
    final next = {...state}..remove(id);
    state = next;
  }
}
