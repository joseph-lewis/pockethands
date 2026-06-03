// Unit tests for the pure auto-routing logic (§3.1 / §3.2).
//
// `autopilot_routing.dart` is intentionally Flutter-free, so these tests need
// nothing but `flutter_test`'s `test()`/`expect()` — no widget tree, no
// ProviderContainer. They pin down:
//
//   - Stage 1 ([classifyHeuristically]): hard-agent short messages, questions,
//     single-file edits, strong big-job keywords, and multi-item checklists.
//   - Stage 2 ([resolveRoute]): every confidence→outcome boundary
//     (0.59, 0.60, 0.89, 0.90) plus the §3.1 fail-safe degrade and clamping.

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/autopilot_routing.dart';

void main() {
  group('classifyHeuristically — hard-agent short messages', () {
    test('a short statement defers to plain agent and skips the LLM', () {
      final r = classifyHeuristically('make the button blue please');
      expect(r.provisionalRoute, AutopilotRoute.agent);
      expect(r.confidence, 0.0);
      expect(r.strong, isFalse);
      expect(r.skipLlm, isTrue);
      expect(r.reason, 'short message');
    });

    test('an empty / whitespace-only message is trivially agent', () {
      final r = classifyHeuristically('   \n  ');
      expect(r.provisionalRoute, AutopilotRoute.agent);
      expect(r.confidence, 0.0);
      expect(r.strong, isFalse);
      expect(r.skipLlm, isTrue);
      expect(r.reason, 'empty message');
    });
  });

  group('classifyHeuristically — questions', () {
    test('a short "what …?" question short-circuits to agent', () {
      final r = classifyHeuristically('What does this function do?');
      expect(r.provisionalRoute, AutopilotRoute.agent);
      expect(r.skipLlm, isTrue);
      expect(r.strong, isFalse);
      expect(r.reason, 'short question');
    });

    test('any short message ending in "?" is treated as a question', () {
      final r = classifyHeuristically('this still works right?');
      expect(r.provisionalRoute, AutopilotRoute.agent);
      expect(r.skipLlm, isTrue);
      expect(r.reason, 'short question');
    });

    test('a long question (>=25 words) defers to the classifier instead', () {
      // 25+ words: too long for the question short-circuit, no big-job signal,
      // so it falls through to "defer to classifier" (skipLlm == false).
      const msg =
          'How would you go about restructuring the entire authentication and '
          'authorization subsystem across the mobile client and the backend so '
          'that every protected route consistently checks the refreshed token '
          'before it runs the request handler today please?';
      final r = classifyHeuristically(msg);
      expect(r.provisionalRoute, AutopilotRoute.agent);
      expect(r.skipLlm, isFalse);
      expect(r.reason, 'defer to classifier');
    });
  });

  group('classifyHeuristically — single-file edits', () {
    test('"rename …" is a hard-agent single-file edit', () {
      final r = classifyHeuristically('rename the variable foo to bar');
      expect(r.provisionalRoute, AutopilotRoute.agent);
      expect(r.skipLlm, isTrue);
      expect(r.strong, isFalse);
      expect(r.reason, 'single-file edit');
    });

    test('"fix the typo in …" is a hard-agent single-file edit', () {
      final r = classifyHeuristically('fix the typo in the README header');
      expect(r.provisionalRoute, AutopilotRoute.agent);
      expect(r.skipLlm, isTrue);
      expect(r.reason, 'single-file edit');
    });

    test('"add a comment …" is a hard-agent single-file edit', () {
      final r = classifyHeuristically('add a comment above the function');
      expect(r.provisionalRoute, AutopilotRoute.agent);
      expect(r.skipLlm, isTrue);
      expect(r.reason, 'single-file edit');
    });
  });

  group('classifyHeuristically — strong big-job keywords (single signal)', () {
    // A single big-job keyword is a strong-but-suggest signal: provisional
    // suggest, strong == true, but skipLlm == false (Stage 2 may upgrade it).
    void expectStrongSuggest(String message) {
      final r = classifyHeuristically(message);
      expect(r.provisionalRoute, AutopilotRoute.autopilotSuggest,
          reason: 'message: "$message"');
      expect(r.strong, isTrue, reason: 'message: "$message"');
      expect(r.skipLlm, isFalse, reason: 'message: "$message"');
      expect(r.confidence, AutopilotRoutingThresholds.strongConfidence,
          reason: 'message: "$message"');
      expect(r.reason, 'big-job keyword detected', reason: 'message: "$message"');
    }

    test('"overnight" trips a strong signal', () {
      expectStrongSuggest('work on this overnight if you can');
    });

    test('"e2e" trips a strong signal', () {
      expectStrongSuggest('do an e2e pass on the checkout flow');
    });

    test('"marionette" trips a strong signal', () {
      expectStrongSuggest('drive the running app with marionette');
    });

    test('"playwright" trips a strong signal', () {
      expectStrongSuggest('run the playwright tests against staging');
    });

    test('"build the whole" trips a strong signal', () {
      expectStrongSuggest('build the whole settings page from scratch');
    });
  });

  group('classifyHeuristically — very strong (>=2 signals) auto-fires', () {
    test('multiple big-job keywords short-circuit straight to auto-fire', () {
      // e2e + overnight + playwright == 3 distinct signals.
      final r = classifyHeuristically(
          'run the e2e suite overnight with playwright please');
      expect(r.provisionalRoute, AutopilotRoute.autopilotAuto);
      expect(r.strong, isTrue);
      expect(r.skipLlm, isTrue);
      expect(r.confidence, AutopilotRoutingThresholds.veryStrongConfidence);
      expect(r.reason, 'multiple strong big-job signals');
    });
  });

  group('classifyHeuristically — multi-item checklists', () {
    test('a 3-item bullet checklist alone is a single strong signal', () {
      const msg = '- add the login screen\n'
          '- add the signup screen\n'
          '- wire up the session store';
      final r = classifyHeuristically(msg);
      expect(r.provisionalRoute, AutopilotRoute.autopilotSuggest);
      expect(r.strong, isTrue);
      expect(r.skipLlm, isFalse);
      expect(r.confidence, AutopilotRoutingThresholds.strongConfidence);
    });

    test('an ordered (1. 2. 3.) checklist also counts', () {
      const msg = '1. parse the file\n'
          '2. transform the rows\n'
          '3. write the output';
      final r = classifyHeuristically(msg);
      expect(r.provisionalRoute, AutopilotRoute.autopilotSuggest);
      expect(r.strong, isTrue);
    });

    test('a checklist plus a big-job keyword reaches two signals → auto', () {
      const msg = 'build the whole onboarding flow:\n'
          '- welcome screen\n'
          '- permissions screen\n'
          '- first-run tutorial';
      final r = classifyHeuristically(msg);
      expect(r.provisionalRoute, AutopilotRoute.autopilotAuto);
      expect(r.skipLlm, isTrue);
      expect(r.confidence, AutopilotRoutingThresholds.veryStrongConfidence);
    });

    test('only two bullet lines is NOT a checklist signal', () {
      const msg = '- one thing\n- another thing';
      final r = classifyHeuristically(msg);
      // No checklist signal, no keyword → falls through to defer/agent.
      expect(r.provisionalRoute, AutopilotRoute.agent);
      expect(r.strong, isFalse);
    });
  });

  group('resolveRoute — confidence→outcome boundaries (§3.2)', () {
    // A neutral Stage-1 result (deferred, not strong) so resolveRoute decides
    // purely on the classifier's route + confidence.
    const deferHeuristic = AutopilotHeuristicResult(
      provisionalRoute: AutopilotRoute.agent,
      confidence: 0.0,
      strong: false,
      skipLlm: false,
      reason: 'defer to classifier',
    );

    AutopilotRoute resolveAt(double c) => resolveRoute(
          llmRoute: 'autopilot',
          confidence: c,
          heuristic: deferHeuristic,
        );

    test('0.59 (just below suggestFloor) → agent', () {
      expect(resolveAt(0.59), AutopilotRoute.agent);
    });

    test('0.60 (== suggestFloor) → suggest', () {
      expect(resolveAt(0.60), AutopilotRoute.autopilotSuggest);
    });

    test('0.89 (just below autoFire) → suggest', () {
      expect(resolveAt(0.89), AutopilotRoute.autopilotSuggest);
    });

    test('0.90 (== autoFire) → auto-fire', () {
      expect(resolveAt(0.90), AutopilotRoute.autopilotAuto);
    });

    test('an "agent" route always resolves to agent regardless of confidence',
        () {
      expect(
        resolveRoute(
            llmRoute: 'agent', confidence: 0.99, heuristic: deferHeuristic),
        AutopilotRoute.agent,
      );
    });

    test('confidence above 1.0 is clamped → still auto-fire', () {
      expect(resolveAt(1.5), AutopilotRoute.autopilotAuto);
    });

    test('negative confidence is clamped to 0 → agent', () {
      expect(resolveAt(-0.5), AutopilotRoute.agent);
    });

    test('NaN confidence is treated as 0 → agent', () {
      expect(resolveAt(double.nan), AutopilotRoute.agent);
    });
  });

  group('resolveRoute — §3.1 fail-safe degrade on unknown route', () {
    AutopilotHeuristicResult heuristic({required bool strong}) =>
        AutopilotHeuristicResult(
          provisionalRoute: strong
              ? AutopilotRoute.autopilotSuggest
              : AutopilotRoute.agent,
          confidence: strong
              ? AutopilotRoutingThresholds.strongConfidence
              : 0.0,
          strong: strong,
          skipLlm: false,
          reason: strong ? 'big-job keyword detected' : 'defer to classifier',
        );

    test('unknown/empty route + strong heuristic degrades to suggest', () {
      expect(
        resolveRoute(
            llmRoute: '', confidence: 0.0, heuristic: heuristic(strong: true)),
        AutopilotRoute.autopilotSuggest,
      );
    });

    test('unknown route + non-strong heuristic falls back to agent', () {
      expect(
        resolveRoute(
            llmRoute: 'garbage',
            confidence: 0.95,
            heuristic: heuristic(strong: false)),
        AutopilotRoute.agent,
      );
    });
  });
}
