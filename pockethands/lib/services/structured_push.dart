// Structured push-request contract model (PRD §2.6 — deliverable 6).
//
// "Telling the AI to push triggers the same name → provider → create → push
// path" (tracker / §2.6 acceptance). The agent runs server-side in the
// conversation sandbox and CANNOT pop the Flutter name dialog / provider
// drawer or reach the user's provider token directly — so when the user tells
// the AI to push a local-first project, the agent (or the server fallback)
// emits a `pockethands.push_request.v1` signal into the conversation event
// stream. The client decodes it (see [ConversationEvent.pushRequest]) and the
// [GitBarHost] routes it through the EXACT same `_push()` path the Push button
// uses — so the AI-originated push and the tap-Push are one code path.
//
// This file is the DATA CONTRACT only. The matching server/agent-side emit is
// operator-verified (it bakes into the Docker image like the create-remote
// overlay), mirroring how the live remote-create + push is operator-verified
// (PRD §5). Conventions mirror [structured_questions.dart]: a tolerant
// `fromJson` that returns null unless the exact schema discriminator is present,
// `@immutable` with value equality, and a round-tripping `toJson`.

import 'package:flutter/foundation.dart';

/// `schema` discriminator for an agent-originated push request emitted to the
/// app. Strict: an event must carry this exact value before it is decoded as a
/// push request, so an ordinary action/observation never masquerades as one.
const String kPushRequestSchema = 'pockethands.push_request.v1';

/// A decoded `pockethands.push_request.v1` signal — the AI asking the app to
/// push the current (local-first) project, which the client honours by running
/// the same name → provider → create-remote → push flow as the Push button.
@immutable
class PushRequest {
  const PushRequest({
    required this.requestId,
    this.conversationId = '',
    this.suggestedName,
  });

  /// Stable identity used to de-duplicate handling: the host fires the push
  /// flow exactly once per [requestId], so a re-poll of the same event never
  /// re-prompts. Mirrors `QuestionRound.roundId`.
  final String requestId;

  /// The conversation the push was requested for (advisory; the host already
  /// knows its own id). Empty when the server omits it.
  final String conversationId;

  /// An optional repo-name hint the agent inferred (e.g. from the project
  /// contents). Advisory only — the dialog still pre-fills from the chat title
  /// and the user always confirms/edits before anything is created.
  final String? suggestedName;

  /// The schema discriminator — always [kPushRequestSchema].
  String get schema => kPushRequestSchema;

  /// Decode a push request. Returns null when [raw] is not a map, carries a
  /// `schema` we do not recognise, or lacks a `request_id`.
  static PushRequest? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final m = raw.cast<String, dynamic>();
    final schema = m['schema'];
    if (schema is String && schema != kPushRequestSchema) return null;
    final requestId = m['request_id'];
    if (requestId is! String || requestId.isEmpty) return null;
    final conversationId = m['conversation_id'];
    final suggestedName = m['suggested_name'];
    return PushRequest(
      requestId: requestId,
      conversationId:
          conversationId is String ? conversationId : '',
      suggestedName: suggestedName is String && suggestedName.isNotEmpty
          ? suggestedName
          : null,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'schema': kPushRequestSchema,
        'request_id': requestId,
        'conversation_id': conversationId,
        if (suggestedName != null) 'suggested_name': suggestedName,
      };

  @override
  bool operator ==(Object other) =>
      other is PushRequest &&
      other.requestId == requestId &&
      other.conversationId == conversationId &&
      other.suggestedName == suggestedName;

  @override
  int get hashCode => Object.hash(requestId, conversationId, suggestedName);

  @override
  String toString() => 'PushRequest($requestId)';
}
