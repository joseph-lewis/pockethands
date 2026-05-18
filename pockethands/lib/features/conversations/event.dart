// Plain value type for an OpenHands conversation event row returned by
// `GET /api/v1/conversation/{id}/events/search` (PRD §4.3).
//
// Scope kept minimal for this tracker line (M3: "ChatScreen rendering
// messages from events/search, poll every 2s"). We decode the fields
// the chat list needs today:
//   - `id` / `event_id`: canonical identifier used to de-duplicate
//     polled batches (the server returns events newer-than a cursor,
//     but a poll firing right on the second boundary can briefly see
//     the same row twice; dedup is by `id`).
//   - `timestamp`: used as the poll cursor (`timestamp__gte=<last>`)
//     and for ordering. Best-effort parse — falls back to "no
//     timestamp" rather than throwing.
//   - `kind`: one of `message` / `action` / `observation` /
//     `agent_state_change` / `metrics` per PRD §4.3. Folded to a
//     small enum; unknown values land in `.unknown` so the UI never
//     crashes on a new server enum.
//   - `role`: for `message` events — `user` / `assistant` / `system`.
//   - `text`: for `message` events the plain-text body. Concatenated
//     across `content` parts of `type=text` so messages with image
//     parts (PRD §7.4 attachments) still render their text. The
//     "markdown rendering, code blocks" iteration is the NEXT tracker
//     line — for this iter we surface raw text and let the next one
//     swap in `flutter_markdown`.
//   - `agentState`: for `agent_state_change` events — the new state,
//     used by the next-iter status pill. Decoded today so the model
//     is forward-compatible without re-touching this file.
//
// Future fields (action name, observation content, image attachments)
// can be added without breaking [fromJson] — unknown JSON keys are
// silently ignored.

import 'package:flutter/foundation.dart';

/// Coarse-grained event kind, matching `EventKind` in PRD §4.3.
enum ConversationEventKind {
  message,
  action,
  observation,
  agentStateChange,
  metrics,
  unknown,
}

/// Sub-classification of `message` events.
enum MessageRole { user, assistant, system, unknown }

@immutable
class ConversationEvent {
  const ConversationEvent({
    required this.id,
    required this.kind,
    this.timestamp,
    this.role,
    this.text,
    this.agentState,
    this.isOptimistic = false,
  });

  /// Build a client-side "optimistic" user message — used by the
  /// composer to drop a bubble into the chat the instant the user
  /// taps Send, before the server has acknowledged the POST or the
  /// next events poll has surfaced the canonical row (tracker line
  /// "Optimistic UI: user bubble appears instantly, then reconciles
  /// with the server event").
  ///
  /// Optimistic rows are filtered out of the polled cursor logic
  /// (their [timestamp] is local-clock-now, not server-authoritative)
  /// and are dropped by the chat controller once a matching server
  /// `kind=message` / `role=user` event arrives.
  ///
  /// [id] should be unique per pending send — callers typically use
  /// a `optimistic-<seq>` synthesis so the value-equality check
  /// against server ids never collides.
  factory ConversationEvent.optimisticUserMessage({
    required String id,
    required String text,
    DateTime? timestamp,
  }) {
    return ConversationEvent(
      id: id,
      kind: ConversationEventKind.message,
      role: MessageRole.user,
      text: text,
      timestamp: timestamp,
      isOptimistic: true,
    );
  }

  /// Canonical event id (`id` or `event_id`). Used as the dedup key
  /// across polls and as the `ValueKey` on the bubble widget so the
  /// list reconciles cleanly when new events arrive.
  final String id;

  /// Decoded event kind. `unknown` for anything we don't render today.
  final ConversationEventKind kind;

  /// Best-effort timestamp. May be null when the server omits it; in
  /// that case the row is appended in arrival order but is not used
  /// to advance the poll cursor.
  final DateTime? timestamp;

  /// For `message` events: who said it.
  final MessageRole? role;

  /// For `message` events: concatenated text of every `type=text`
  /// content part. May be empty for a message that's only an image.
  final String? text;

  /// For `agent_state_change` events: the new state (raw server
  /// string, lower-cased). Read by the chat screen's status pill in
  /// the next tracker iteration.
  final String? agentState;

  /// True when this row was synthesised locally by the composer's
  /// optimistic-UI path (PRD §7.4, tracker "Optimistic UI: user bubble
  /// appears instantly, then reconciles with the server event"). The
  /// chat screen renders these with a slightly faded look so the user
  /// can tell the message has not yet been confirmed by the server,
  /// and the events controller drops them once a matching server
  /// `kind=message` / `role=user` event lands in a poll batch.
  final bool isOptimistic;

  /// Returns true when this event has something worth showing in the
  /// message list. Today that's a `message` event with non-empty
  /// text. Action / observation / agent-state / metrics events drive
  /// status UI later but aren't rendered as bubbles in this iter.
  bool get isRenderableMessage =>
      kind == ConversationEventKind.message &&
      text != null &&
      text!.trim().isNotEmpty;

  /// Decode a single event row. Returns `null` when the row is missing
  /// its canonical identifier — we'd rather drop a malformed row than
  /// crash the whole list.
  static ConversationEvent? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'] ?? raw['event_id'] ?? raw['eventId'];
    if (id is! String || id.isEmpty) return null;
    final kind = _kindFromJson(raw['kind'] ?? raw['type'] ?? raw['event_type']);
    final timestamp = _parseTimestamp(
      raw['timestamp'] ??
          raw['created_at'] ??
          raw['createdAt'] ??
          raw['time'],
    );
    MessageRole? role;
    String? text;
    String? agentState;
    if (kind == ConversationEventKind.message) {
      role = _roleFromJson(raw['role'] ?? raw['source']);
      text = _extractText(raw['content'] ?? raw['text'] ?? raw['message']);
    } else if (kind == ConversationEventKind.agentStateChange) {
      final s = raw['agent_state'] ?? raw['state'] ?? raw['new_state'];
      if (s is String && s.isNotEmpty) agentState = s.toLowerCase();
    }
    return ConversationEvent(
      id: id,
      kind: kind,
      timestamp: timestamp,
      role: role,
      text: text,
      agentState: agentState,
    );
  }

  /// Decode a list of events from either:
  ///   - a bare JSON array, or
  ///   - a paginated `{ "items": [...] }` envelope (current OpenHands
  ///     shape — see PRD §4.2 search endpoints, and §4.3 events).
  /// Drops rows that fail [fromJson]; never throws.
  static List<ConversationEvent> listFromJson(Object? raw) {
    final List<dynamic> rows;
    if (raw is List) {
      rows = raw;
    } else if (raw is Map && raw['items'] is List) {
      rows = raw['items'] as List<dynamic>;
    } else if (raw is Map && raw['results'] is List) {
      rows = raw['results'] as List<dynamic>;
    } else if (raw is Map && raw['events'] is List) {
      rows = raw['events'] as List<dynamic>;
    } else {
      return const <ConversationEvent>[];
    }
    final out = <ConversationEvent>[];
    for (final row in rows) {
      final e = ConversationEvent.fromJson(row);
      if (e != null) out.add(e);
    }
    return out;
  }

  static ConversationEventKind _kindFromJson(Object? raw) {
    if (raw is! String) return ConversationEventKind.unknown;
    switch (raw.toLowerCase()) {
      case 'message':
        return ConversationEventKind.message;
      case 'action':
        return ConversationEventKind.action;
      case 'observation':
        return ConversationEventKind.observation;
      case 'agent_state_change':
      case 'agentstatechange':
        return ConversationEventKind.agentStateChange;
      case 'metrics':
        return ConversationEventKind.metrics;
      default:
        return ConversationEventKind.unknown;
    }
  }

  static MessageRole _roleFromJson(Object? raw) {
    if (raw is! String) return MessageRole.unknown;
    switch (raw.toLowerCase()) {
      case 'user':
        return MessageRole.user;
      case 'assistant':
      case 'agent':
        return MessageRole.assistant;
      case 'system':
        return MessageRole.system;
      default:
        return MessageRole.unknown;
    }
  }

  /// Pull plain text out of either:
  ///   - a bare string (legacy / simple events), or
  ///   - the OpenHands `content` array of parts where each part is a
  ///     `{type:"text", text:"..."}` or `{type:"image", ...}` map
  ///     (PRD §7.4). Image parts are ignored at this layer; the
  ///     attachments tracker line (M7) will surface them.
  static String? _extractText(Object? raw) {
    if (raw == null) return null;
    if (raw is String) return raw;
    if (raw is List) {
      final buf = StringBuffer();
      for (final part in raw) {
        if (part is Map) {
          final type = part['type'];
          if (type == 'text') {
            final t = part['text'];
            if (t is String && t.isNotEmpty) {
              if (buf.isNotEmpty) buf.write('\n');
              buf.write(t);
            }
          }
        } else if (part is String && part.isNotEmpty) {
          if (buf.isNotEmpty) buf.write('\n');
          buf.write(part);
        }
      }
      return buf.isEmpty ? null : buf.toString();
    }
    return null;
  }

  static DateTime? _parseTimestamp(Object? raw) {
    if (raw is String && raw.isNotEmpty) {
      return DateTime.tryParse(raw);
    }
    if (raw is int) {
      if (raw > 1000000000000) {
        return DateTime.fromMillisecondsSinceEpoch(raw, isUtc: true);
      }
      if (raw > 1000000000) {
        return DateTime.fromMillisecondsSinceEpoch(raw * 1000, isUtc: true);
      }
    }
    if (raw is double) {
      final ms = (raw * 1000).round();
      if (ms > 0) {
        return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
      }
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is ConversationEvent &&
      other.id == id &&
      other.kind == kind &&
      other.timestamp == timestamp &&
      other.role == role &&
      other.text == text &&
      other.agentState == agentState &&
      other.isOptimistic == isOptimistic;

  @override
  int get hashCode =>
      Object.hash(id, kind, timestamp, role, text, agentState, isOptimistic);

  @override
  String toString() =>
      'ConversationEvent($id, $kind${role != null ? ', $role' : ''})';
}
