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

import '../../services/structured_push.dart';
import '../../services/structured_questions.dart';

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
    this.imageUrls = const <String>[],
    this.agentState,
    this.questionRound,
    this.pushRequest,
    this.isOptimistic = false,
    this.sendFailed = false,
    this.isOffline = false,
    this.raw,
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
    List<String> imageUrls = const <String>[],
    DateTime? timestamp,
    bool isOffline = false,
  }) {
    return ConversationEvent(
      id: id,
      kind: ConversationEventKind.message,
      role: MessageRole.user,
      text: text,
      imageUrls: imageUrls,
      timestamp: timestamp,
      isOptimistic: true,
      isOffline: isOffline,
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

  /// For `message` events: every `type=image` content part's
  /// `image_url` value, in document order (PRD §4.2 send-message
  /// body shape). Empty for non-message events and for plain text
  /// messages. URLs are either HTTPS strings or
  /// `data:image/...;base64,...` data-URLs (the format the composer
  /// sends for picked images, M7 tracker line "+ button → image
  /// picker → image inline in chat").
  final List<String> imageUrls;

  /// For `agent_state_change` events: the new state (raw server
  /// string, lower-cased). Read by the chat screen's status pill in
  /// the next tracker iteration.
  final String? agentState;

  /// A decoded `pockethands.question.v1` round (PRD §4) when this event
  /// carries one — emitted by the agent's `ask_user_question` tool or
  /// re-emitted by the server text-fallback parser. Null for ordinary
  /// events. When non-null the chat list renders an inline
  /// [QuestionCard] instead of a [MessageBubble] (tracker Phase 2:
  /// "render question rounds inline … as tappable cards").
  final QuestionRound? questionRound;

  /// True when this event carries a structured question round to render
  /// as an inline answerable card rather than a plain bubble.
  bool get isQuestionRound => questionRound != null;

  /// A decoded `pockethands.push_request.v1` signal (PRD §2.6) when this event
  /// carries one — emitted by the agent (or the server fallback) when the user
  /// tells the AI to push a local-first project. Null for ordinary events. When
  /// non-null the [GitBarHost] runs the SAME name → provider → create-remote →
  /// push flow the Push button uses, so the AI-originated push and the
  /// tap-Push are one code path.
  final PushRequest? pushRequest;

  /// True when this event carries an agent-originated push request the app
  /// should honour by running the standard push flow.
  bool get isPushRequest => pushRequest != null;

  /// True when this row was synthesised locally by the composer's
  /// optimistic-UI path (PRD §7.4, tracker "Optimistic UI: user bubble
  /// appears instantly, then reconciles with the server event"). The
  /// chat screen renders these with a slightly faded look so the user
  /// can tell the message has not yet been confirmed by the server,
  /// and the events controller drops them once a matching server
  /// `kind=message` / `role=user` event lands in a poll batch.
  final bool isOptimistic;

  /// True when this OPTIMISTIC row's send has been given up on by the
  /// client-side send timeout (T13b). The composer arms a 45s timer
  /// after a successful POST; if no matching server `kind=message` /
  /// `role=user` echo has reconciled the row by then, the controller
  /// flips this to true. The chat list then renders the bubble at full
  /// opacity with a "Failed to send" line plus Retry / Discard
  /// affordances instead of the faded in-flight look — so a message
  /// the server silently dropped (or normalised so it never echoes)
  /// no longer sticks greyed forever. Only ever true on optimistic
  /// rows; server events leave it false.
  final bool sendFailed;

  /// True when this OPTIMISTIC/pending row was buffered to the durable
  /// offline outbox (`outbox_prompts`) because the device was confirmed
  /// offline at send time (offline-cache PRD §4.6, T-C9 follow-up). The
  /// PendingMessagesBar renders these with a distinct "⤴ queued offline"
  /// chip label instead of the normal "agent is busy" pending look, so the
  /// user can tell the prompt is buffered locally and will auto-send when
  /// the `OutboxFlusher` drains the queue on reconnect. Transient and not
  /// serialized — server events always decode it as `false`.
  final bool isOffline;

  /// The verbatim JSON map this event was decoded from (`null` for
  /// constructor-built / optimistic rows). [toJson] echoes it unchanged
  /// so the full server event — including the nested `llm_message`
  /// structure, question-round payloads, and any fields this client
  /// doesn't model — survives a cache round-trip losslessly (offline-
  /// cache PRD T-C2, used by T-C6's transcript cache). Excluded from
  /// `==`/`hashCode`.
  final Map<String, dynamic>? raw;

  /// Copy this event overriding only the supplied fields. Used by the
  /// chat controller to flip an optimistic row's [sendFailed] state
  /// (T13b) without rebuilding the whole event by hand.
  ConversationEvent copyWith({
    String? id,
    ConversationEventKind? kind,
    DateTime? timestamp,
    MessageRole? role,
    String? text,
    List<String>? imageUrls,
    String? agentState,
    QuestionRound? questionRound,
    PushRequest? pushRequest,
    bool? isOptimistic,
    bool? sendFailed,
    bool? isOffline,
    Map<String, dynamic>? raw,
  }) {
    return ConversationEvent(
      id: id ?? this.id,
      kind: kind ?? this.kind,
      timestamp: timestamp ?? this.timestamp,
      role: role ?? this.role,
      text: text ?? this.text,
      imageUrls: imageUrls ?? this.imageUrls,
      agentState: agentState ?? this.agentState,
      questionRound: questionRound ?? this.questionRound,
      pushRequest: pushRequest ?? this.pushRequest,
      isOptimistic: isOptimistic ?? this.isOptimistic,
      sendFailed: sendFailed ?? this.sendFailed,
      isOffline: isOffline ?? this.isOffline,
      raw: raw ?? this.raw,
    );
  }

  /// Returns true when this event has something worth showing in the
  /// message list. A `message` event is renderable if it has either
  /// non-empty text OR at least one image attachment (PRD §4.2 — a
  /// content array can be `[{type:"image", image_url:"…"}]` with no
  /// text part). Action / observation / agent-state / metrics
  /// events drive status UI elsewhere and aren't rendered as bubbles.
  bool get isRenderableMessage {
    if (kind != ConversationEventKind.message) return false;
    if (text != null && text!.trim().isNotEmpty) return true;
    if (imageUrls.isNotEmpty) return true;
    return false;
  }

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
    var imageUrls = const <String>[];
    String? agentState;
    if (kind == ConversationEventKind.message) {
      // v1 SDK shape nests the message under `llm_message` (with its own
      // `role` + `content[]`); the older shape used flat `role`/`content`.
      final llmMessage = raw['llm_message'] ?? raw['message'];
      final Object? roleSource;
      final Object? content;
      if (llmMessage is Map) {
        roleSource = llmMessage['role'] ?? raw['source'];
        content = llmMessage['content'] ?? llmMessage['text'];
      } else {
        roleSource = raw['role'] ?? raw['source'];
        content = raw['content'] ?? raw['text'] ?? raw['message'];
      }
      role = _roleFromJson(roleSource);
      text = _extractText(content);
      imageUrls = _extractImageUrls(content);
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
      imageUrls: imageUrls,
      agentState: agentState,
      questionRound: _extractQuestionRound(raw),
      pushRequest: _extractPushRequest(raw),
      raw: Map<String, dynamic>.from(raw),
    );
  }

  /// Serialize back to a JSON map. Lossless + forward-compatible
  /// (offline-cache PRD T-C2): server-decoded events carry their
  /// original [raw] map and echo it verbatim, so the nested
  /// `llm_message`/question-round structure and any unmodeled fields
  /// survive the transcript cache round-trip (T-C6). Constructor-built /
  /// optimistic rows (no [raw]) synthesize a minimal canonical map that
  /// [fromJson] decodes back to an equal instance. The client-only
  /// [isOptimistic]/[sendFailed] flags are transient and not serialized
  /// (server events always decode them as `false`).
  Map<String, dynamic> toJson() {
    if (raw != null) return Map<String, dynamic>.from(raw!);
    final out = <String, dynamic>{
      'id': id,
      'kind': _kindToWire(kind),
      'timestamp': timestamp?.toIso8601String(),
    };
    if (kind == ConversationEventKind.message) {
      if (role != null) out['role'] = _roleToWire(role!);
      final content = <Map<String, dynamic>>[];
      if (text != null && text!.isNotEmpty) {
        content.add(<String, dynamic>{'type': 'text', 'text': text});
      }
      for (final url in imageUrls) {
        content.add(<String, dynamic>{'type': 'image', 'image_url': url});
      }
      if (content.isNotEmpty) out['content'] = content;
    } else if (kind == ConversationEventKind.agentStateChange) {
      if (agentState != null) out['agent_state'] = agentState;
    }
    return out;
  }

  /// Inverse of [_kindFromJson] for the synthesized-map path. `unknown`
  /// emits `'unknown'`, which falls through to [ConversationEventKind.unknown].
  static String _kindToWire(ConversationEventKind kind) {
    switch (kind) {
      case ConversationEventKind.message:
        return 'message';
      case ConversationEventKind.action:
        return 'action';
      case ConversationEventKind.observation:
        return 'observation';
      case ConversationEventKind.agentStateChange:
        return 'agent_state_change';
      case ConversationEventKind.metrics:
        return 'metrics';
      case ConversationEventKind.unknown:
        return 'unknown';
    }
  }

  /// Inverse of [_roleFromJson]. `unknown` emits `'unknown'`, which
  /// falls through to [MessageRole.unknown].
  static String _roleToWire(MessageRole role) {
    switch (role) {
      case MessageRole.user:
        return 'user';
      case MessageRole.assistant:
        return 'assistant';
      case MessageRole.system:
        return 'system';
      case MessageRole.unknown:
        return 'unknown';
    }
  }

  /// Look for a `pockethands.question.v1` round on the event. The server
  /// may surface it either as the event row itself (the row carries
  /// `schema: pockethands.question.v1`) or nested inside a payload
  /// field (`content` / `extras` / `payload` / …) — so we probe both the
  /// row and a handful of known carrier keys. Detection is strict: a map
  /// must carry the exact schema discriminator before we hand it to
  /// [QuestionRound.fromJson], so an ordinary message that happens to
  /// have a `round_id` never masquerades as a question card.
  static QuestionRound? _extractQuestionRound(Map<dynamic, dynamic> raw) {
    final direct = _questionRoundOrNull(raw);
    if (direct != null) return direct;
    for (final key in const <String>[
      'content',
      'message',
      'llm_message',
      'payload',
      'extras',
      'data',
      'observation',
      'text',
    ]) {
      final found = _scanForQuestionRound(raw[key]);
      if (found != null) return found;
    }
    // v1 SDK question rounds live under llm_message.content[] — scan there too.
    final llm = raw['llm_message'];
    if (llm is Map) {
      final found = _scanForQuestionRound(llm['content']);
      if (found != null) return found;
    }
    return null;
  }

  static QuestionRound? _scanForQuestionRound(Object? v) {
    if (v is Map) return _questionRoundOrNull(v);
    if (v is List) {
      for (final part in v) {
        if (part is Map) {
          final r = _questionRoundOrNull(part);
          if (r != null) return r;
        }
      }
    }
    return null;
  }

  static QuestionRound? _questionRoundOrNull(Map<dynamic, dynamic> raw) {
    if (raw['schema'] != kQuestionRoundSchema) return null;
    return QuestionRound.fromJson(raw.cast<String, dynamic>());
  }

  /// Look for a `pockethands.push_request.v1` signal on the event (PRD §2.6 —
  /// "telling the AI to push"). Mirrors [_extractQuestionRound]: the server may
  /// surface it as the row itself (the row carries
  /// `schema: pockethands.push_request.v1`) or nested inside a known carrier
  /// key, so we probe both. Detection is strict (the exact schema discriminator
  /// must be present) so an ordinary action/observation never masquerades as a
  /// push request.
  static PushRequest? _extractPushRequest(Map<dynamic, dynamic> raw) {
    final direct = _pushRequestOrNull(raw);
    if (direct != null) return direct;
    for (final key in const <String>[
      'content',
      'message',
      'llm_message',
      'payload',
      'extras',
      'data',
      'observation',
      'text',
    ]) {
      final found = _scanForPushRequest(raw[key]);
      if (found != null) return found;
    }
    final llm = raw['llm_message'];
    if (llm is Map) {
      final found = _scanForPushRequest(llm['content']);
      if (found != null) return found;
    }
    return null;
  }

  static PushRequest? _scanForPushRequest(Object? v) {
    if (v is Map) return _pushRequestOrNull(v);
    if (v is List) {
      for (final part in v) {
        if (part is Map) {
          final r = _pushRequestOrNull(part);
          if (r != null) return r;
        }
      }
    }
    return null;
  }

  static PushRequest? _pushRequestOrNull(Map<dynamic, dynamic> raw) {
    if (raw['schema'] != kPushRequestSchema) return null;
    return PushRequest.fromJson(raw.cast<String, dynamic>());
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
    // The OpenHands v1 agent-SDK event stream uses PascalCase class names
    // (`MessageEvent`, `ActionEvent`, `ObservationEvent`, `SystemPromptEvent`,
    // `AgentStateChangedEvent`), while the older/PRD wire shape used the short
    // lowercase tokens (`message`, `action`, …). Accept BOTH so the chat
    // renders regardless of which server build is talking. (Without this, every
    // v1-SDK event fell through to `unknown` → "No messages yet".)
    switch (raw.toLowerCase()) {
      case 'message':
      case 'messageevent':
        return ConversationEventKind.message;
      case 'action':
      case 'actionevent':
        return ConversationEventKind.action;
      case 'observation':
      case 'observationevent':
        return ConversationEventKind.observation;
      case 'agent_state_change':
      case 'agentstatechange':
      case 'agentstatechangedevent':
      case 'agentstatechangeevent':
        return ConversationEventKind.agentStateChange;
      case 'metrics':
      case 'metricsevent':
        return ConversationEventKind.metrics;
      // SystemPromptEvent / full_state / stats etc. are not chat bubbles.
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
  ///     (PRD §7.4 / §4.2). Image parts are not concatenated into
  ///     the text — they are surfaced separately via
  ///     [_extractImageUrls] and held on
  ///     [ConversationEvent.imageUrls].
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

  /// Pull every `{type:"image", image_url:"..."}` part out of the
  /// `content` array (PRD §4.2 send-message body). Accepts the URL
  /// from either an `image_url` (OpenAI vision style — what our
  /// composer writes), an `image` (some server echoes flatten the
  /// field name), or a nested `{image_url:{url:"..."}}` (OpenAI's
  /// own object form, which LiteLLM may pass through). Returns an
  /// empty list when there are no image parts; never throws.
  static List<String> _extractImageUrls(Object? raw) {
    if (raw is! List) return const <String>[];
    final out = <String>[];
    for (final part in raw) {
      if (part is! Map) continue;
      final type = part['type'];
      if (type != 'image' && type != 'image_url') continue;
      final url = _flattenImageUrl(
        part['image_url'] ?? part['image'] ?? part['url'],
      );
      if (url != null && url.isNotEmpty) out.add(url);
    }
    return out.isEmpty ? const <String>[] : List<String>.unmodifiable(out);
  }

  static String? _flattenImageUrl(Object? raw) {
    if (raw is String) return raw.trim().isEmpty ? null : raw.trim();
    if (raw is Map) {
      // OpenAI shape: { "url": "...", "detail": "low" }.
      final url = raw['url'];
      if (url is String && url.trim().isNotEmpty) return url.trim();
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
      _listEquals(other.imageUrls, imageUrls) &&
      other.agentState == agentState &&
      other.questionRound == questionRound &&
      other.pushRequest == pushRequest &&
      other.isOptimistic == isOptimistic &&
      other.sendFailed == sendFailed &&
      other.isOffline == isOffline;

  @override
  int get hashCode => Object.hash(
        id,
        kind,
        timestamp,
        role,
        text,
        Object.hashAll(imageUrls),
        agentState,
        questionRound,
        pushRequest,
        isOptimistic,
        sendFailed,
        isOffline,
      );

  static bool _listEquals(List<String> a, List<String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  String toString() =>
      'ConversationEvent($id, $kind${role != null ? ', $role' : ''})';
}
