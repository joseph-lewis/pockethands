// Unit tests for the opt-in free-model fallback rotation selector
// (Free Cloud Models BYO-key PRD, T-F6 / G7 / DoD "opt-in fallback rotation
// works and is off by default").
//
// Pure value-type checks — no widgets, no network, no Flutter binding. Covers
// the T-F6 verify matrix:
//   • 429 → next profile (oldest-tried-first)
//   • exhaustion (pool drained / cap reached) → terminal Stop
//   • backoff/cap respected (exponential, clamped to maxBackoff)
//   • a non-429 error does NOT rotate
//   • OFF BY DEFAULT — disabled selector is a no-op for every status code
//     (proven no behavioural change when disabled).

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/settings/llm_profiles/free_model_fallback.dart';

LlmProfile _p(String name) => LlmProfile(name: name, model: '$name-model');

void main() {
  final groq = _p('groq-free');
  final openrouter = _p('openrouter-free');
  final cerebras = _p('cerebras-free');
  final pool = <LlmProfile>[groq, openrouter, cerebras];

  group('off by default', () {
    test('the default toggle constant is false', () {
      expect(kFreeModelFallbackEnabledByDefault, isFalse);
      expect(const FreeModelFallbackSettings().enabled, isFalse);
    });

    test('disabled selector is a no-op for a 429 (no behavioural change)', () {
      final sel = FreeModelFallbackSelector(
        settings: const FreeModelFallbackSettings(), // enabled defaults false
        pool: pool,
      );
      expect(
        sel.decide(statusCode: 429, priorAttempts: 1),
        FallbackStop.disabled,
      );
    });

    test('disabled selector is a no-op for EVERY status code', () {
      final sel = FreeModelFallbackSelector(
        settings: const FreeModelFallbackSettings(enabled: false),
        pool: pool,
      );
      for (final code in <int>[200, 401, 429, 500, 503]) {
        expect(
          sel.decide(statusCode: code, priorAttempts: 1),
          FallbackStop.disabled,
          reason: 'status $code should be a no-op when disabled',
        );
      }
    });
  });

  group('non-429 never rotates', () {
    final sel = FreeModelFallbackSelector(
      settings: const FreeModelFallbackSettings(enabled: true),
      pool: pool,
    );

    test('a 500 stops with notRateLimited (does not advance the chain)', () {
      expect(
        sel.decide(statusCode: 500, priorAttempts: 1),
        FallbackStop.notRateLimited,
      );
    });

    test('401/403/200 all stop with notRateLimited', () {
      for (final code in <int>[200, 401, 403, 408, 502]) {
        expect(
          sel.decide(statusCode: code, priorAttempts: 1),
          FallbackStop.notRateLimited,
          reason: 'status $code must not rotate',
        );
      }
    });
  });

  group('429 → next profile, oldest-tried-first', () {
    // High cap so exhaustion is driven by the pool, not the cap.
    final sel = FreeModelFallbackSelector(
      settings: const FreeModelFallbackSettings(enabled: true, maxAttempts: 99),
      pool: pool,
    );

    test('first 429 (after primary) proposes pool[0]', () {
      final d = sel.decide(statusCode: 429, priorAttempts: 1);
      expect(d, isA<FallbackRetry>());
      final r = d as FallbackRetry;
      expect(r.profile, groq);
      expect(r.attempt, 1);
    });

    test('subsequent 429s walk the pool in order', () {
      expect((sel.decide(statusCode: 429, priorAttempts: 1) as FallbackRetry)
          .profile, groq);
      expect((sel.decide(statusCode: 429, priorAttempts: 2) as FallbackRetry)
          .profile, openrouter);
      expect((sel.decide(statusCode: 429, priorAttempts: 3) as FallbackRetry)
          .profile, cerebras);
    });
  });

  group('exhaustion', () {
    test('pool drained → noMoreProfiles', () {
      final sel = FreeModelFallbackSelector(
        settings:
            const FreeModelFallbackSettings(enabled: true, maxAttempts: 99),
        pool: pool, // 3 fallbacks
      );
      // priorAttempts 4 means primary + 3 fallbacks already tried.
      expect(
        sel.decide(statusCode: 429, priorAttempts: 4),
        FallbackStop.noMoreProfiles,
      );
    });

    test('empty pool → noMoreProfiles on the first 429', () {
      final sel = FreeModelFallbackSelector(
        settings:
            const FreeModelFallbackSettings(enabled: true, maxAttempts: 99),
        pool: const <LlmProfile>[],
      );
      expect(
        sel.decide(statusCode: 429, priorAttempts: 1),
        FallbackStop.noMoreProfiles,
      );
    });

    test('cap reached before the pool drains → capReached', () {
      final sel = FreeModelFallbackSelector(
        // cap of 2 → primary + exactly 1 fallback allowed
        settings:
            const FreeModelFallbackSettings(enabled: true, maxAttempts: 2),
        pool: pool,
      );
      // After the primary (priorAttempts 1) one fallback is allowed...
      expect(sel.decide(statusCode: 429, priorAttempts: 1), isA<FallbackRetry>());
      // ...but the 2nd consult hits the cap before reaching openrouter.
      expect(
        sel.decide(statusCode: 429, priorAttempts: 2),
        FallbackStop.capReached,
      );
    });

    test('a cap < 1 still permits the primary but zero fallbacks', () {
      final sel = FreeModelFallbackSelector(
        settings:
            const FreeModelFallbackSettings(enabled: true, maxAttempts: 0),
        pool: pool,
      );
      expect(
        sel.decide(statusCode: 429, priorAttempts: 1),
        FallbackStop.capReached,
      );
    });
  });

  group('backoff', () {
    final sel = FreeModelFallbackSelector(
      settings: const FreeModelFallbackSettings(
        enabled: true,
        maxAttempts: 99,
        baseBackoff: Duration(milliseconds: 500),
        maxBackoff: Duration(seconds: 8),
      ),
      pool: pool,
    );

    test('exponential growth from the base', () {
      expect(sel.backoffFor(1), const Duration(milliseconds: 500));
      expect(sel.backoffFor(2), const Duration(seconds: 1));
      expect(sel.backoffFor(3), const Duration(seconds: 2));
      expect(sel.backoffFor(4), const Duration(seconds: 4));
    });

    test('clamped at maxBackoff', () {
      expect(sel.backoffFor(5), const Duration(seconds: 8)); // would be 8s
      expect(sel.backoffFor(6), const Duration(seconds: 8)); // would be 16s
      expect(sel.backoffFor(100), const Duration(seconds: 8)); // no overflow
    });

    test('attempt < 1 → zero', () {
      expect(sel.backoffFor(0), Duration.zero);
      expect(sel.backoffFor(-3), Duration.zero);
    });

    test('the proposed retry carries the matching backoff', () {
      final r = sel.decide(statusCode: 429, priorAttempts: 1) as FallbackRetry;
      expect(r.backoff, const Duration(milliseconds: 500));
      final r2 = sel.decide(statusCode: 429, priorAttempts: 2) as FallbackRetry;
      expect(r2.backoff, const Duration(seconds: 1));
    });
  });

  group('value semantics', () {
    test('FallbackStop singletons compare by reason', () {
      expect(FallbackStop.disabled,
          const FallbackStop(FallbackStopReason.disabled));
      expect(FallbackStop.capReached == FallbackStop.noMoreProfiles, isFalse);
    });

    test('FallbackRetry equality includes profile, backoff and attempt', () {
      const a = Duration(milliseconds: 500);
      expect(
        FallbackRetry(profile: groq, backoff: a, attempt: 1),
        FallbackRetry(profile: groq, backoff: a, attempt: 1),
      );
      expect(
        FallbackRetry(profile: groq, backoff: a, attempt: 1) ==
            FallbackRetry(profile: openrouter, backoff: a, attempt: 1),
        isFalse,
      );
    });

    test('settings copyWith + equality', () {
      const s = FreeModelFallbackSettings();
      expect(s.copyWith(enabled: true).enabled, isTrue);
      expect(s.copyWith(enabled: true) == s, isFalse);
      expect(s.copyWith(), s);
    });

    test('the selector never mutates or reorders its pool', () {
      final src = <LlmProfile>[groq, openrouter];
      final sel = FreeModelFallbackSelector(
        settings: const FreeModelFallbackSettings(enabled: true),
        pool: src,
      );
      expect(sel.pool, <LlmProfile>[groq, openrouter]);
      expect(() => sel.pool.add(cerebras), throwsUnsupportedError);
    });
  });
}
