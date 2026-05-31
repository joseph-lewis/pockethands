// Shared structured-question contract models (PRD §4).
//
// ONE schema for every question surface — agent clarifying, ralph synthesis,
// and in-loop escalation — so the Flutter question card is built once and
// renders a `pockethands.question.v1` round identically regardless of which
// surface emitted it. The matching server-side pydantic models live in the
// overlay at `.pockethands-patches/v0/openhands/server/questions/models.py`.
//
// This file is the Phase-2 DATA CONTRACT only. The inline question-card
// widget, the server text-fallback parser, the `answer-round` endpoint, and
// the synthesis/in-loop wiring are separate tracker items that build on these
// models — they are intentionally NOT implemented here.
//
// Conventions mirror the existing thin models in `ralph_api.dart`: every
// `fromJson` tolerates unknown / missing keys (the server may add or omit
// fields without breaking the client), models are `@immutable` with value
// equality, and `toJson` round-trips the §4 wire shape.

import 'package:flutter/foundation.dart';

// ─── Wire schema identifiers (PRD §4) ───────────────────────────────
/// `schema` discriminator for a question round emitted to the app.
const String kQuestionRoundSchema = 'pockethands.question.v1';

/// `schema` discriminator for an answer payload posted back from the app.
const String kAnswerRoundSchema = 'pockethands.answer.v1';

// ─── JSON decode helpers ────────────────────────────────────────────
// Tolerant primitives, same defensive posture as `ralph_api.dart`.

Map<String, dynamic>? _map(Object? v) =>
    v is Map ? v.cast<String, dynamic>() : null;

List<dynamic> _list(Object? v) => v is List ? v : const <dynamic>[];

String? _str(Object? v) => v is String && v.isNotEmpty ? v : null;

String _strOr(Object? v, String fallback) =>
    v is String && v.isNotEmpty ? v : fallback;

bool _boolOr(Object? v, bool fallback) => v is bool ? v : fallback;

List<String> _stringList(Object? v) =>
    v is List ? v.whereType<String>().toList(growable: false) : const <String>[];

// ─── origin (PRD §4) ────────────────────────────────────────────────

/// Which surface raised the question round. Wire values match §4 verbatim.
enum QuestionOrigin {
  agentClarify('agent_clarify'),
  ralphSynthesis('ralph_synthesis'),
  ralphInloop('ralph_inloop');

  const QuestionOrigin(this.wireValue);

  /// The on-the-wire string for this origin (e.g. `'agent_clarify'`).
  final String wireValue;

  /// Decode a wire value, falling back to [fallback] for unknown / missing
  /// values so a newer server origin never breaks the client.
  static QuestionOrigin fromWire(
    Object? raw, {
    QuestionOrigin fallback = QuestionOrigin.agentClarify,
  }) {
    for (final o in QuestionOrigin.values) {
      if (o.wireValue == raw) return o;
    }
    return fallback;
  }
}

// ─── question option ────────────────────────────────────────────────

/// One selectable option within a [Question] (§4 `options[]`).
@immutable
class QuestionOption {
  const QuestionOption({
    required this.id,
    required this.label,
    this.description,
  });

  final String id;
  final String label;

  /// Optional explanatory line shown under the label (trade-offs / implications).
  final String? description;

  static QuestionOption? fromJson(Object? raw) {
    final m = _map(raw);
    if (m == null) return null;
    final id = _str(m['id']);
    if (id == null) return null;
    return QuestionOption(
      id: id,
      label: _strOr(m['label'], ''),
      description: _str(m['description']),
    );
  }

  static List<QuestionOption> listFromJson(Object? raw) => _list(raw)
      .map(QuestionOption.fromJson)
      .whereType<QuestionOption>()
      .toList(growable: false);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'label': label,
        if (description != null) 'description': description,
      };

  @override
  bool operator ==(Object other) =>
      other is QuestionOption &&
      other.id == id &&
      other.label == label &&
      other.description == description;

  @override
  int get hashCode => Object.hash(id, label, description);
}

// ─── question ───────────────────────────────────────────────────────

/// A single question within a [QuestionRound] (§4 `questions[]`).
@immutable
class Question {
  const Question({
    required this.id,
    required this.header,
    required this.prompt,
    this.multiSelect = false,
    this.options = const <QuestionOption>[],
    this.allowOther = true,
  });

  final String id;

  /// Short chip label (≤12 chars for Claude parity — not enforced here; the
  /// app truncates for display).
  final String header;
  final String prompt;
  final bool multiSelect;
  final List<QuestionOption> options;

  /// The app always renders a free-text "Other" row; this signals intent.
  final bool allowOther;

  static Question? fromJson(Object? raw) {
    final m = _map(raw);
    if (m == null) return null;
    final id = _str(m['id']);
    if (id == null) return null;
    return Question(
      id: id,
      header: _strOr(m['header'], ''),
      prompt: _strOr(m['prompt'], ''),
      multiSelect: _boolOr(m['multiSelect'], false),
      options: QuestionOption.listFromJson(m['options']),
      allowOther: _boolOr(m['allowOther'], true),
    );
  }

  static List<Question> listFromJson(Object? raw) => _list(raw)
      .map(Question.fromJson)
      .whereType<Question>()
      .toList(growable: false);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'header': header,
        'prompt': prompt,
        'multiSelect': multiSelect,
        'options': options.map((o) => o.toJson()).toList(growable: false),
        'allowOther': allowOther,
      };

  @override
  bool operator ==(Object other) =>
      other is Question &&
      other.id == id &&
      other.header == header &&
      other.prompt == prompt &&
      other.multiSelect == multiSelect &&
      listEquals(other.options, options) &&
      other.allowOther == allowOther;

  @override
  int get hashCode => Object.hash(
        id,
        header,
        prompt,
        multiSelect,
        Object.hashAll(options),
        allowOther,
      );
}

// ─── question round (pockethands.question.v1) ───────────────────────

/// A `pockethands.question.v1` round (§4) — emitted by the agent (tool call)
/// or parsed from assistant text by the server fallback parser, then rendered
/// once by the shared question card.
@immutable
class QuestionRound {
  const QuestionRound({
    required this.roundId,
    required this.origin,
    required this.conversationId,
    this.ralphProjectId,
    this.questions = const <Question>[],
  });

  /// Correlates the matching [AnswerRound] back (`qr_<uuid>`).
  final String roundId;
  final QuestionOrigin origin;
  final String conversationId;

  /// Set for `ralph_inloop` rounds; null otherwise (§4).
  final String? ralphProjectId;
  final List<Question> questions;

  /// The schema discriminator — always [kQuestionRoundSchema].
  String get schema => kQuestionRoundSchema;

  /// Decode a round. Returns null if [raw] is not a map, carries a `schema`
  /// we do not recognise, or lacks a `round_id`.
  static QuestionRound? fromJson(Object? raw) {
    final m = _map(raw);
    if (m == null) return null;
    final schema = _str(m['schema']);
    if (schema != null && schema != kQuestionRoundSchema) return null;
    final roundId = _str(m['round_id']);
    if (roundId == null) return null;
    return QuestionRound(
      roundId: roundId,
      origin: QuestionOrigin.fromWire(m['origin']),
      conversationId: _strOr(m['conversation_id'], ''),
      ralphProjectId: _str(m['ralph_project_id']),
      questions: Question.listFromJson(m['questions']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'schema': kQuestionRoundSchema,
        'round_id': roundId,
        'origin': origin.wireValue,
        'conversation_id': conversationId,
        'ralph_project_id': ralphProjectId,
        'questions': questions.map((q) => q.toJson()).toList(growable: false),
      };

  @override
  bool operator ==(Object other) =>
      other is QuestionRound &&
      other.roundId == roundId &&
      other.origin == origin &&
      other.conversationId == conversationId &&
      other.ralphProjectId == ralphProjectId &&
      listEquals(other.questions, questions);

  @override
  int get hashCode => Object.hash(
        roundId,
        origin,
        conversationId,
        ralphProjectId,
        Object.hashAll(questions),
      );
}

// ─── answer (pockethands.answer.v1) ─────────────────────────────────

/// One answered question within an [AnswerRound] (§4 `answers[]`).
@immutable
class Answer {
  const Answer({
    required this.questionId,
    this.selectedOptionIds = const <String>[],
    this.otherText,
  });

  final String questionId;
  final List<String> selectedOptionIds;

  /// Free-text supplied when the user chose the always-present "Other" row.
  final String? otherText;

  static Answer? fromJson(Object? raw) {
    final m = _map(raw);
    if (m == null) return null;
    final questionId = _str(m['question_id']);
    if (questionId == null) return null;
    return Answer(
      questionId: questionId,
      selectedOptionIds: _stringList(m['selected_option_ids']),
      otherText: _str(m['other_text']),
    );
  }

  static List<Answer> listFromJson(Object? raw) => _list(raw)
      .map(Answer.fromJson)
      .whereType<Answer>()
      .toList(growable: false);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'question_id': questionId,
        'selected_option_ids': selectedOptionIds,
        'other_text': otherText,
      };

  @override
  bool operator ==(Object other) =>
      other is Answer &&
      other.questionId == questionId &&
      listEquals(other.selectedOptionIds, selectedOptionIds) &&
      other.otherText == otherText;

  @override
  int get hashCode => Object.hash(
        questionId,
        Object.hashAll(selectedOptionIds),
        otherText,
      );
}

// ─── answer round (pockethands.answer.v1) ───────────────────────────

/// A `pockethands.answer.v1` payload (§4) — posted by the app back to the
/// server, correlated to its [QuestionRound] by [roundId].
@immutable
class AnswerRound {
  const AnswerRound({
    required this.roundId,
    this.answers = const <Answer>[],
  });

  final String roundId;
  final List<Answer> answers;

  /// The schema discriminator — always [kAnswerRoundSchema].
  String get schema => kAnswerRoundSchema;

  static AnswerRound? fromJson(Object? raw) {
    final m = _map(raw);
    if (m == null) return null;
    final schema = _str(m['schema']);
    if (schema != null && schema != kAnswerRoundSchema) return null;
    final roundId = _str(m['round_id']);
    if (roundId == null) return null;
    return AnswerRound(
      roundId: roundId,
      answers: Answer.listFromJson(m['answers']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'schema': kAnswerRoundSchema,
        'round_id': roundId,
        'answers': answers.map((a) => a.toJson()).toList(growable: false),
      };

  @override
  bool operator ==(Object other) =>
      other is AnswerRound &&
      other.roundId == roundId &&
      listEquals(other.answers, answers);

  @override
  int get hashCode => Object.hash(roundId, Object.hashAll(answers));
}
