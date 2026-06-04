// Pure, side-effect-free transforms for the client-side pending-message
// queue mirror (T13c — "Pending chat queue: reorder + edit + real
// delete").
//
// The chat controller holds the queue as `List<ConversationEvent>` in
// `ChatEventsState.pending`. These helpers are the unit-testable core
// of the queue model the tracker asks for ("reorder preserves items,
// edit mutates text in place, delete removes from the to-send set"):
// each returns a NEW list, never mutating the input, so the controller
// can hand the result straight to `state.copyWith(pending: …)` and
// Riverpod sees a fresh reference.
//
// Order matters: the server drains its queue in insert (created_at)
// order, so the on-screen order IS the delivery order. After any
// mutation the controller re-syncs the server (clear + re-add in this
// order) so the displayed order is what actually gets delivered.

import 'event.dart';

class PendingQueueOps {
  const PendingQueueOps._();

  /// Move the item at [from] to [to] (both 0-based indices into the
  /// post-removal list — i.e. the caller has already applied the
  /// ReorderableListView "if (to > from) to -= 1" adjustment).
  ///
  /// Out-of-range [from] is a no-op (returns the input unchanged).
  /// [to] is clamped into range. Reorder preserves every item and its
  /// identity — only positions change.
  static List<ConversationEvent> move(
    List<ConversationEvent> items,
    int from,
    int to,
  ) {
    if (from < 0 || from >= items.length) return items;
    final copy = <ConversationEvent>[...items];
    final item = copy.removeAt(from);
    final clamped = to.clamp(0, copy.length);
    copy.insert(clamped, item);
    return copy;
  }

  /// Replace the text of the row whose [id] matches with [newText]
  /// (trimmed), leaving every other row untouched. A blank [newText]
  /// or a missing [id] is a no-op so an accidental empty edit can never
  /// silently wipe a queued prompt (deletion is its own explicit
  /// action — see [removeById]).
  static List<ConversationEvent> editText(
    List<ConversationEvent> items,
    String id,
    String newText,
  ) {
    final trimmed = newText.trim();
    if (trimmed.isEmpty) return items;
    var changed = false;
    final updated = <ConversationEvent>[
      for (final e in items)
        if (e.id == id && (e.text ?? '') != trimmed)
          () {
            changed = true;
            return e.copyWith(text: trimmed);
          }()
        else
          e,
    ];
    return changed ? updated : items;
  }

  /// Drop the row whose [id] matches from the to-send set. Returns the
  /// input unchanged when nothing matched.
  static List<ConversationEvent> removeById(
    List<ConversationEvent> items,
    String id,
  ) {
    final filtered = <ConversationEvent>[
      for (final e in items)
        if (e.id != id) e,
    ];
    return filtered.length == items.length ? items : filtered;
  }

  /// The ordered, trimmed, non-empty texts to re-add to the server
  /// when re-syncing the queue after a mutation. Mirrors the on-screen
  /// order so the server drains in the order the user arranged.
  static List<String> sendTexts(List<ConversationEvent> items) {
    return <String>[
      for (final e in items)
        if ((e.text ?? '').trim().isNotEmpty) (e.text ?? '').trim(),
    ];
  }
}
