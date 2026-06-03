// Auto-routing logic for the unified chat composer (GoCode "Autopilot").
//
// PRD: "GoCode — Unified Chat + Autopilot (Ralph Rename)", §3 (auto-routing).
//
// On every send, the composer decides between three outcomes:
//
//   - `agent`          → normal turn-by-turn chat (today's `_sendAgentTurn`).
//   - `autopilotAuto`  → auto-fire the autonomous loop + an Undo snackbar.
//   - `autopilotSuggest` → show a one-tap suggestion chip (borderline big job).
//
// The decision is two-stage (§3.1):
//
//   Stage 1 — a pure, instant, no-network heuristic ([classifyHeuristically]).
//             It can short-circuit the LLM entirely (`skipLlm`) for obvious
//             small tasks (hard-agent) and for very-strong autopilot signals.
//   Stage 2 — a server LLM classification turn (POST /api/v1/ralph/classify),
//             whose `{route, confidence}` result is folded in by [resolveRoute]
//             using the §3.2 confidence thresholds.
//
// This file is intentionally **pure**: NO Flutter, NO network, NO I/O imports.
// Everything here is unit-testable in isolation (see
// `test/features/conversations/autopilot_routing_test.dart`). The big-job
// keyword lists and the confidence thresholds live here as `const` so they can
// be tuned in exactly one place (§3.2).

/// The three routing outcomes the composer can take on send (§3).
enum AutopilotRoute {
  /// Normal turn-by-turn agent chat (the default for most messages).
  agent,

  /// Very-high-confidence big job: auto-fire the autonomous loop immediately
  /// (with the §3.3 "Building this on Autopilot — Undo" snackbar).
  autopilotAuto,

  /// Borderline / medium-confidence big job: surface the §3.4 suggestion chip
  /// ("Looks like a bigger job — Run on Autopilot? / Just chat").
  autopilotSuggest,
}

/// The hybrid confidence thresholds from §3.2.
///
/// `c` is the confidence that the request is an *autopilot* (big) job:
///   - `c >= autoFire`                         → [AutopilotRoute.autopilotAuto]
///   - `suggestFloor <= c < autoFire`          → [AutopilotRoute.autopilotSuggest]
///   - `c < suggestFloor`                      → [AutopilotRoute.agent]
///
/// Tune here only. Defaults are the PRD's: auto-fire at 0.90, suggest at 0.60.
class AutopilotRoutingThresholds {
  const AutopilotRoutingThresholds._();

  /// At/above this autopilot-confidence we auto-fire the loop (§3.2).
  static const double autoFire = 0.90;

  /// At/above this (and below [autoFire]) we surface the suggestion chip (§3.2).
  static const double suggestFloor = 0.60;

  /// Confidence we pin onto a "very strong" Stage-1 signal that short-circuits
  /// the LLM straight to auto-fire (≥ [autoFire]).
  static const double veryStrongConfidence = 0.95;

  /// Confidence we pin onto a single strong Stage-1 signal — high enough to
  /// suggest, but we still let the LLM confirm/upgrade it.
  static const double strongConfidence = 0.75;
}

/// The result of the Stage-1 local heuristic ([classifyHeuristically]).
///
/// Pure data. `confidence` is the *autopilot* confidence (0..1).
class AutopilotHeuristicResult {
  const AutopilotHeuristicResult({
    required this.provisionalRoute,
    required this.confidence,
    required this.strong,
    required this.skipLlm,
    required this.reason,
  });

  /// The route Stage 1 would take on its own evidence.
  final AutopilotRoute provisionalRoute;

  /// Autopilot confidence in [0, 1] implied by the heuristic.
  final double confidence;

  /// True when at least one strong big-job signal was found. Drives the §3.1
  /// fail-safe: if the LLM is unavailable, a `strong` heuristic degrades to
  /// [AutopilotRoute.autopilotSuggest] (not silently to `agent`).
  final bool strong;

  /// True when Stage 1 is confident enough to skip the LLM call entirely —
  /// either a hard-agent short-circuit or a very-strong autopilot signal.
  final bool skipLlm;

  /// A short human-readable reason (used for the suggestion chip / logging).
  final String reason;
}

// ---------------------------------------------------------------------------
// Stage-1 keyword + phrase tables (§3.1). Kept `const`/`final` and local so
// they are tunable in one place. All matching is case-insensitive against the
// lowercased message.
// ---------------------------------------------------------------------------

/// Big-job keyword / phrase patterns (§3.1). Any match is a *strong* autopilot
/// signal. Most still pass through the LLM (Stage 2) unless the message trips
/// the "very strong" rule (≥2 distinct signals).
final List<RegExp> _bigJobKeywordPatterns = <RegExp>[
  RegExp(r'\bovernight\b'),
  RegExp(r'\bautonomous(ly)?\b'),
  RegExp(r'keep going until'),
  RegExp(r'\bloop\b'),
  RegExp(r'build the (whole|entire|full)'),
  RegExp(r'implement (all|every|the entire)'),
  RegExp(r'migrate the (whole|entire)'),
  RegExp(r'refactor the (whole|entire|codebase)'),
  RegExp(r'end[ -]to[ -]end'),
  RegExp(r'\be2e\b'),
  RegExp(r'test (every|all) (screen|page|flow)'),
  RegExp(r'\bmarionette\b'),
  RegExp(r'\bplaywright\b'),
  RegExp(r'qa sweep'),
  RegExp(r'full test'),
  RegExp(r'until it (works|passes|builds)'),
  RegExp(r'over the next (hour|few hours|night)'),
];

/// Single-file / single-symbol edit openers (§3.1) — hard-agent signals when no
/// big-job signal is present.
final List<RegExp> _singleEditPatterns = <RegExp>[
  RegExp(r'^rename\b'),
  RegExp(r'^fix the typo'),
  RegExp(r'fix the typo in '),
  RegExp(r'^add a comment'),
];

/// Question openers (§3.1). A message that starts with one of these, or ends
/// with `?`, and is < 25 words, is treated as hard-agent.
final RegExp _questionOpener = RegExp(
  r'^(who|what|why|how|where|when|can|does|do|did|is|are|should|could|would|will)\b',
);

/// Splits a message into whitespace-delimited words (for the length gates).
int _wordCount(String message) {
  final trimmed = message.trim();
  if (trimmed.isEmpty) return 0;
  return trimmed.split(RegExp(r'\s+')).length;
}

/// True when the message is a multi-item checklist: ≥3 lines that start with a
/// bullet (`-`, `*`) or an ordered marker (`1.`, `2)` …). (§3.1)
bool _isMultiItemChecklist(String message) {
  final lines = message.split('\n');
  var items = 0;
  final bullet = RegExp(r'^\s*([-*]|\d+[.)])\s+\S');
  for (final line in lines) {
    if (bullet.hasMatch(line)) items++;
  }
  return items >= 3;
}

/// Counts how many *distinct* big-job keyword patterns the message trips, plus
/// one for a multi-item checklist. Used to decide "very strong" (§3.1).
int _distinctBigJobSignals(String lower, String raw) {
  var count = 0;
  for (final pat in _bigJobKeywordPatterns) {
    if (pat.hasMatch(lower)) count++;
  }
  if (_isMultiItemChecklist(raw)) count++;
  return count;
}

/// Stage 1 — the pure local heuristic (§3.1).
///
/// Produces a provisional route, an autopilot confidence, whether a strong
/// signal was seen, and whether the caller may skip the LLM call entirely.
/// No network, no Flutter, no I/O — fully unit-testable.
AutopilotHeuristicResult classifyHeuristically(String message) {
  final raw = message;
  final trimmed = raw.trim();
  final lower = trimmed.toLowerCase();

  // Empty / whitespace-only → trivially agent, no LLM needed.
  if (trimmed.isEmpty) {
    return const AutopilotHeuristicResult(
      provisionalRoute: AutopilotRoute.agent,
      confidence: 0.0,
      strong: false,
      skipLlm: true,
      reason: 'empty message',
    );
  }

  final signals = _distinctBigJobSignals(lower, raw);
  final words = _wordCount(trimmed);

  // --- Strong autopilot signal (§3.1) -------------------------------------
  // A big-job keyword or a multi-item checklist. ≥2 distinct signals is "very
  // strong" → pin high and skip the LLM (straight to auto-fire). A single
  // signal is strong-but-suggest: we still let Stage 2 confirm/upgrade it.
  if (signals > 0) {
    if (signals >= 2) {
      return const AutopilotHeuristicResult(
        provisionalRoute: AutopilotRoute.autopilotAuto,
        confidence: AutopilotRoutingThresholds.veryStrongConfidence,
        strong: true,
        skipLlm: true,
        reason: 'multiple strong big-job signals',
      );
    }
    return const AutopilotHeuristicResult(
      provisionalRoute: AutopilotRoute.autopilotSuggest,
      confidence: AutopilotRoutingThresholds.strongConfidence,
      strong: true,
      skipLlm: false,
      reason: 'big-job keyword detected',
    );
  }

  // --- Hard-agent short-circuits (§3.1) -----------------------------------
  // Only reached when NO big-job signal is present.

  // Single-file / single-symbol edit ("rename X", "fix the typo in Y", …).
  for (final pat in _singleEditPatterns) {
    if (pat.hasMatch(lower)) {
      return const AutopilotHeuristicResult(
        provisionalRoute: AutopilotRoute.agent,
        confidence: 0.0,
        strong: false,
        skipLlm: true,
        reason: 'single-file edit',
      );
    }
  }

  // Clearly a question and short.
  final isQuestion = _questionOpener.hasMatch(lower) || lower.endsWith('?');
  if (isQuestion && words < 25) {
    return const AutopilotHeuristicResult(
      provisionalRoute: AutopilotRoute.agent,
      confidence: 0.0,
      strong: false,
      skipLlm: true,
      reason: 'short question',
    );
  }

  // Short message with no big-job keyword.
  if (words < 12) {
    return const AutopilotHeuristicResult(
      provisionalRoute: AutopilotRoute.agent,
      confidence: 0.0,
      strong: false,
      skipLlm: true,
      reason: 'short message',
    );
  }

  // --- Otherwise: defer to Stage 2 (§3.1) ---------------------------------
  // No strong signal, not obviously hard-agent. Provisionally agent, but DO
  // call the LLM (skipLlm == false) so it can upgrade to suggest/auto.
  return const AutopilotHeuristicResult(
    provisionalRoute: AutopilotRoute.agent,
    confidence: 0.0,
    strong: false,
    skipLlm: false,
    reason: 'defer to classifier',
  );
}

/// Stage-2 fold-in — the §3.2 confidence→outcome mapping.
///
/// [llmRoute] is the classifier's route (`"agent"` | `"autopilot"`).
/// [confidence] is its autopilot confidence in [0, 1] (clamped defensively).
/// [heuristic] is the Stage-1 result, used ONLY for the fail-safe degrade:
/// if the classifier is unavailable (empty/unknown route), a `strong`
/// heuristic degrades to [AutopilotRoute.autopilotSuggest] rather than silently
/// dropping to `agent` (§3.1 fail-safe).
///
/// Pure — no Flutter, no network.
AutopilotRoute resolveRoute({
  required String llmRoute,
  required double confidence,
  required AutopilotHeuristicResult heuristic,
}) {
  final route = llmRoute.trim().toLowerCase();

  // Fail-safe (§3.1): classifier unavailable / unknown route → degrade to the
  // Stage-1 provisional. Default agent unless Stage 1 found a strong signal.
  if (route != 'agent' && route != 'autopilot') {
    return heuristic.strong
        ? AutopilotRoute.autopilotSuggest
        : AutopilotRoute.agent;
  }

  if (route == 'agent') return AutopilotRoute.agent;

  // route == 'autopilot' → apply the §3.2 thresholds.
  final c = confidence.isNaN ? 0.0 : confidence.clamp(0.0, 1.0).toDouble();
  if (c >= AutopilotRoutingThresholds.autoFire) {
    return AutopilotRoute.autopilotAuto;
  }
  if (c >= AutopilotRoutingThresholds.suggestFloor) {
    return AutopilotRoute.autopilotSuggest;
  }
  return AutopilotRoute.agent;
}
