// QuestionCard — renders a `pockethands.question.v1` round (PRD §4) as
// an inline, tappable answer card in the chat transcript (tracker
// Phase 2: "render question rounds inline in chat_screen.dart as
// tappable cards (single/multi-select + an always-present 'Other'
// free-text row); on submit, POST the answer round; show the chosen
// answers as a normal user bubble").
//
// ONE widget renders every question surface — agent clarifying, ralph
// synthesis, in-loop escalation — because they all share the §4 schema.
//
// Design notes:
//   - Single-select questions render their options as radio rows;
//     multi-select questions render checkbox rows. EVERY question also
//     renders an always-present "Other" row (a radio/checkbox plus a
//     free-text field) regardless of `allowOther` — the PRD guarantees
//     the user can always supply a custom answer.
//   - The card is pure UI: it builds the [AnswerRound] from the user's
//     selections and hands it to [onSubmit] along with a human-readable
//     [summary] so the caller can POST it and drop the chosen answers
//     into the transcript as an ordinary user bubble. Keeping the POST
//     out of the widget keeps it trivially widget-testable (the next
//     tracker line) and matches the MessageBubble split.
//   - Stable key `ValueKey('question-card-<round_id>')` is set by the
//     caller (`_MessageList`); the widget itself keys its per-question
//     option rows for the same test-stability reason.

import 'package:flutter/material.dart';

import '../../services/structured_questions.dart';

/// Sentinel option id for the always-present free-text "Other" row.
/// Never collides with a server option id (which are author-defined
/// like `o1`) because of the leading/trailing underscores.
const String kOtherOptionId = '__other__';

/// Called when the user taps Submit. Receives the built [AnswerRound]
/// (the §4 wire payload) plus a human-readable [summary] of the chosen
/// answers (for the echoed user bubble). Returns true when the POST
/// succeeded so the card can lock itself; false leaves it editable so
/// the user can retry.
typedef AnswerRoundSubmit = Future<bool> Function(
  AnswerRound answer,
  String summary,
);

class QuestionCard extends StatefulWidget {
  const QuestionCard({
    super.key,
    required this.round,
    required this.onSubmit,
  });

  /// The question round to render.
  final QuestionRound round;

  /// Invoked on Submit with the assembled answer + summary.
  final AnswerRoundSubmit onSubmit;

  @override
  State<QuestionCard> createState() => _QuestionCardState();
}

class _QuestionCardState extends State<QuestionCard> {
  /// Per-question selected option ids. For single-select this set holds
  /// at most one id; for multi-select it holds any number. The "Other"
  /// row is represented by [kOtherOptionId] in this set.
  final Map<String, Set<String>> _selected = <String, Set<String>>{};

  /// Per-question free-text controllers for the "Other" row.
  final Map<String, TextEditingController> _otherText =
      <String, TextEditingController>{};

  bool _submitting = false;
  bool _submitted = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    for (final q in widget.round.questions) {
      _selected[q.id] = <String>{};
      _otherText[q.id] = TextEditingController();
    }
  }

  @override
  void dispose() {
    for (final c in _otherText.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _toggleOption(Question q, String optionId) {
    if (_submitting || _submitted) return;
    setState(() {
      _error = null;
      final set = _selected[q.id]!;
      if (q.multiSelect) {
        if (!set.remove(optionId)) set.add(optionId);
      } else {
        // Single-select: replace the selection.
        set
          ..clear()
          ..add(optionId);
      }
    });
  }

  /// At least one question must carry a real selection (an option or a
  /// non-empty "Other" text) before Submit is enabled.
  bool get _hasAnyAnswer {
    for (final q in widget.round.questions) {
      if (_answerFor(q) != null) return true;
    }
    return false;
  }

  /// Build the §4 [Answer] for [q], or null when the user left it blank.
  /// "Other" contributes its free text; a selected "Other" row with an
  /// empty field is treated as no answer for that question.
  Answer? _answerFor(Question q) {
    final set = _selected[q.id]!;
    final otherChosen = set.contains(kOtherOptionId);
    final otherText = _otherText[q.id]!.text.trim();
    final realOptionIds =
        set.where((id) => id != kOtherOptionId).toList(growable: false);
    final hasOther = otherChosen && otherText.isNotEmpty;
    if (realOptionIds.isEmpty && !hasOther) return null;
    return Answer(
      questionId: q.id,
      selectedOptionIds: realOptionIds,
      otherText: hasOther ? otherText : null,
    );
  }

  /// Human-readable echo of the chosen answers, one line per question.
  String _buildSummary(List<Answer> answers) {
    final byId = <String, Question>{
      for (final q in widget.round.questions) q.id: q,
    };
    final lines = <String>[];
    for (final a in answers) {
      final q = byId[a.questionId];
      final label = (q != null && q.header.isNotEmpty)
          ? q.header
          : (q?.prompt ?? a.questionId);
      final parts = <String>[];
      if (q != null) {
        final optLabels = <String, String>{
          for (final o in q.options) o.id: o.label,
        };
        for (final id in a.selectedOptionIds) {
          parts.add(optLabels[id] ?? id);
        }
      } else {
        parts.addAll(a.selectedOptionIds);
      }
      if (a.otherText != null && a.otherText!.isNotEmpty) {
        parts.add(a.otherText!);
      }
      lines.add('$label: ${parts.join(', ')}');
    }
    return lines.join('\n');
  }

  Future<void> _submit() async {
    if (_submitting || _submitted) return;
    final answers = <Answer>[
      for (final q in widget.round.questions) ?_answerFor(q),
    ];
    if (answers.isEmpty) {
      setState(() => _error = 'Choose at least one answer first.');
      return;
    }
    final answerRound =
        AnswerRound(roundId: widget.round.roundId, answers: answers);
    final summary = _buildSummary(answers);
    setState(() {
      _submitting = true;
      _error = null;
    });
    final ok = await widget.onSubmit(answerRound, summary);
    if (!mounted) return;
    setState(() {
      _submitting = false;
      if (ok) {
        _submitted = true;
      } else {
        _error = 'Could not send your answer. Tap Submit to try again.';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final locked = _submitting || _submitted;

    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.92,
        ),
        child: Card(
          margin: EdgeInsets.zero,
          color: scheme.surfaceContainerHigh,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: scheme.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Icon(Icons.help_outline,
                        size: 18, color: scheme.primary),
                    const SizedBox(width: 6),
                    Text('A few questions', style: text.labelLarge),
                  ],
                ),
                const SizedBox(height: 4),
                for (final q in widget.round.questions)
                  _QuestionBlock(
                    key: ValueKey('question-${widget.round.roundId}-${q.id}'),
                    question: q,
                    selected: _selected[q.id]!,
                    otherController: _otherText[q.id]!,
                    enabled: !locked,
                    onToggle: (optionId) => _toggleOption(q, optionId),
                    onOtherChanged: () => setState(() => _error = null),
                  ),
                if (_error != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    _error!,
                    style: text.bodySmall?.copyWith(color: scheme.error),
                  ),
                ],
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: _submitted
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.check_circle,
                                size: 18, color: scheme.primary),
                            const SizedBox(width: 6),
                            Text('Answer sent', style: text.labelMedium),
                          ],
                        )
                      : FilledButton(
                          key: ValueKey(
                              'question-card-submit-${widget.round.roundId}'),
                          onPressed:
                              (_submitting || !_hasAnyAnswer) ? null : _submit,
                          child: _submitting
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2),
                                )
                              : const Text('Submit'),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One question within a [QuestionCard]: the prompt, its options, and
/// the always-present "Other" free-text row.
class _QuestionBlock extends StatelessWidget {
  const _QuestionBlock({
    super.key,
    required this.question,
    required this.selected,
    required this.otherController,
    required this.enabled,
    required this.onToggle,
    required this.onOtherChanged,
  });

  final Question question;
  final Set<String> selected;
  final TextEditingController otherController;
  final bool enabled;
  final void Function(String optionId) onToggle;
  final VoidCallback onOtherChanged;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final otherChosen = selected.contains(kOtherOptionId);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            question.prompt.isNotEmpty ? question.prompt : question.header,
            style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
          ),
          for (final o in question.options)
            _OptionRow(
              key: ValueKey('option-${question.id}-${o.id}'),
              label: o.label,
              description: o.description,
              multi: question.multiSelect,
              checked: selected.contains(o.id),
              enabled: enabled,
              onTap: () => onToggle(o.id),
            ),
          // Always-present "Other" row (PRD §4: app always renders a
          // free-text row, independent of `allowOther`).
          _OptionRow(
            key: ValueKey('option-${question.id}-other'),
            label: 'Other',
            description: null,
            multi: question.multiSelect,
            checked: otherChosen,
            enabled: enabled,
            onTap: () => onToggle(kOtherOptionId),
          ),
          if (otherChosen)
            Padding(
              padding: const EdgeInsets.only(left: 32, top: 2, right: 4),
              child: TextField(
                key: ValueKey('question-${question.id}-other-text'),
                controller: otherController,
                enabled: enabled,
                style: text.bodyMedium,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'Type your answer…',
                  filled: true,
                  fillColor: scheme.surface,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                onChanged: (_) => onOtherChanged(),
              ),
            ),
        ],
      ),
    );
  }
}

/// A single selectable option row — a leading radio (single-select) or
/// checkbox (multi-select), the label, and an optional description.
class _OptionRow extends StatelessWidget {
  const _OptionRow({
    super.key,
    required this.label,
    required this.description,
    required this.multi,
    required this.checked,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final String? description;
  final bool multi;
  final bool checked;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              multi
                  ? (checked
                      ? Icons.check_box
                      : Icons.check_box_outline_blank)
                  : (checked
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked),
              size: 20,
              color: checked ? scheme.primary : scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(label, style: text.bodyMedium),
                  if (description != null && description!.isNotEmpty)
                    Text(
                      description!,
                      style: text.bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
