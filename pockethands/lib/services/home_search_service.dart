// Local fuzzy search for the home screen (GOCODE_HOME_UX §3.2).
//
// Tracker line:
//   "Typing in the search bar filters chats AND projects locally (fuzzy).
//    - 'busminder driver' returns a project named 'driver-busminder-flutter'.
//    - 'bug' returns chats with 'bug' in the title."
//
// This file ships ONLY the pure, dependency-free local matching layer:
// [fuzzyScore] plus the [fuzzyFilterChats] / [fuzzyFilterRepos] helpers
// that the home search bar (§3.1) calls on every keystroke. The
// AI-powered fallback (`aiSearchChats` / `aiSearchRepos`, §3.3–§3.4) is a
// later tracker task and intentionally NOT added here — keeping this layer
// pure makes the fuzzy behaviour trivially unit-testable.

import 'dart:math' as math;

import '../features/projects/app_conversation.dart';
import '../features/projects/repository.dart';

/// A result must score at least this to be shown (GOCODE_HOME_UX §3.2 —
/// "show a result if `score >= 0.4`").
const double kHomeFuzzyMatchThreshold = 0.4;

/// Split [s] into lowercase tokens on the delimiter set `[-_/ ]` (PRD
/// §3.2: "split on [-_/ ] boundaries"). Empty tokens are dropped so a
/// leading/trailing/doubled delimiter never skews the denominator.
List<String> _tokenize(String s) {
  return s
      .toLowerCase()
      .split(RegExp(r'[-_/ ]+'))
      .where((t) => t.isNotEmpty)
      .toList(growable: false);
}

/// Returns a score 0.0–1.0 for how well [query] matches [target]
/// (GOCODE_HOME_UX §3.2).
///
/// Two signals, taking the stronger of the two:
///   1. **Whole-query substring** — if the normalised query appears as a
///      contiguous substring of the target it's a strong, direct hit
///      (score `1.0`). This is what makes `'bug'` match a chat titled
///      `'Fix the login bug'` even though token overlap alone would score
///      it low (1 matched token / 4 = 0.25). The acceptance criterion
///      "'bug' returns chats with 'bug' in the title" relies on this.
///   2. **Token overlap** — order- and delimiter-insensitive. Score =
///      `matchedTokens / max(queryTokens, targetTokens)`. A query token
///      counts as matched when it equals, is a prefix of, or is a
///      substring of any target token (the `startsWith` fallback the PRD
///      calls for). This is what makes `'busminder driver'`
///      (tokens `[busminder, driver]`) match `'driver-busminder-flutter'`
///      (tokens `[driver, busminder, flutter]`): 2 matched / max(2,3) =
///      0.667 ≥ 0.4.
double fuzzyScore(String query, String target) {
  final q = query.trim().toLowerCase();
  final t = target.trim().toLowerCase();
  if (q.isEmpty || t.isEmpty) return 0.0;

  // 1. Whole-query substring → strongest signal.
  if (t.contains(q)) return 1.0;

  // 2. Token overlap.
  final qTokens = _tokenize(q);
  final tTokens = _tokenize(t);
  if (qTokens.isEmpty || tTokens.isEmpty) return 0.0;

  var matched = 0;
  for (final qt in qTokens) {
    final hit = tTokens.any(
      (tt) => tt == qt || tt.startsWith(qt) || qt.startsWith(tt) ||
          tt.contains(qt),
    );
    if (hit) matched++;
  }
  if (matched == 0) return 0.0;
  return matched / math.max(qTokens.length, tTokens.length);
}

/// The best [fuzzyScore] of [query] against any of [fields] (null/blank
/// fields are skipped). Returns `0.0` when there are no scoreable fields.
double _bestScore(String query, Iterable<String?> fields) {
  var best = 0.0;
  for (final f in fields) {
    if (f == null || f.trim().isEmpty) continue;
    final s = fuzzyScore(query, f);
    if (s > best) best = s;
  }
  return best;
}

/// Local fuzzy filter over [chats] (GOCODE_HOME_UX §3.2 — match against
/// `conv.title` and `conv.selectedRepository`). Returns the matches whose
/// best field score is `>= kHomeFuzzyMatchThreshold`, sorted by score
/// descending (ties keep the input order — stable). A blank [query]
/// returns an empty list (the caller shows the normal home content
/// instead).
List<AppConversation> fuzzyFilterChats(
  String query,
  List<AppConversation> chats,
) {
  if (query.trim().isEmpty) return const <AppConversation>[];
  final scored = <(double, int, AppConversation)>[];
  for (var i = 0; i < chats.length; i++) {
    final c = chats[i];
    final score = _bestScore(query, [c.title, c.selectedRepository]);
    if (score >= kHomeFuzzyMatchThreshold) scored.add((score, i, c));
  }
  scored.sort((a, b) {
    final cmp = b.$1.compareTo(a.$1);
    return cmp != 0 ? cmp : a.$2.compareTo(b.$2);
  });
  return [for (final e in scored) e.$3];
}

/// Local fuzzy filter over [repos] (GOCODE_HOME_UX §3.2 — match against
/// `repo.fullName`, `repo.name`, and `repo.description`). Same threshold +
/// score-descending (stable) ordering as [fuzzyFilterChats].
List<Repository> fuzzyFilterRepos(
  String query,
  List<Repository> repos,
) {
  if (query.trim().isEmpty) return const <Repository>[];
  final scored = <(double, int, Repository)>[];
  for (var i = 0; i < repos.length; i++) {
    final r = repos[i];
    final score = _bestScore(query, [r.fullName, r.name, r.description]);
    if (score >= kHomeFuzzyMatchThreshold) scored.add((score, i, r));
  }
  scored.sort((a, b) {
    final cmp = b.$1.compareTo(a.$1);
    return cmp != 0 ? cmp : a.$2.compareTo(b.$2);
  });
  return [for (final e in scored) e.$3];
}
