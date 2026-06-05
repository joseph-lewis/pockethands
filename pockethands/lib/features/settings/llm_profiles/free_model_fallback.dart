// Opt-in free-model fallback rotation (Free Cloud Models BYO-key PRD, T-F6 /
// G7 / §5 / DoD "opt-in fallback rotation works and is off by default").
//
// THE PROBLEM. Free cloud tiers (Groq, OpenRouter `:free`, Gemini-free,
// Cerebras, NVIDIA NIM, OpenCode Zen) rate-limit aggressively and return
// HTTP 429 under load. When the user's active free profile 429s, this module
// lets them OPTIONALLY retry the same request through the NEXT configured free
// profile — oldest-tried-first — with exponential backoff and a hard attempt
// cap, surfacing which profile actually answered.
//
// HARD CONSTRAINTS (PRD §6, §2 "Hard constraints"):
//   • OFF BY DEFAULT. [FreeModelFallbackSettings.enabled] defaults to `false`;
//     a disabled selector is a pure no-op ([FallbackStop.disabled]) for EVERY
//     status code, so there is provably no behavioural change when off.
//   • CLIENT-SIDE ONLY (N4). This is a pure decision function — it never
//     touches the server, never pools keys server-side, and never mutates the
//     user's saved active/Autopilot/Sentinel default. The primary profile is
//     always tried first by the caller; fallback only re-routes THIS request.
//   • NO KEY LEAKAGE (§6.3). This module deals in profile NAMES only — it never
//     reads, stores, or logs an api_key. Nothing here is serialized.
//   • NON-429 ERRORS DO NOT ROTATE (T-F6 verify). Only a genuine rate-limit
//     (HTTP 429) advances the rotation; any other failure stops immediately so
//     a real error is never masked by silently hopping providers.
//
// This file is intentionally framework-free (no Flutter, no Dio, no I/O) so the
// rotation logic is unit-testable in isolation. The wiring point is the request
// dispatch path, but the live wiring is gated entirely by [enabled] — when the
// flag is off (the default) the selector returns [FallbackStop.disabled] and
// the existing single-profile flow is byte-for-byte unchanged.

import '../../conversations/profiles_service.dart' show LlmProfile;

/// Default for the opt-in "Auto-fallback on rate limit" toggle: **off**.
///
/// Kept as a named constant (not a magic `false`) so the off-by-default
/// invariant is explicit and greppable. Flipping a user's setting is the only
/// way fallback ever activates — never a silent default change (PRD §6.4).
const bool kFreeModelFallbackEnabledByDefault = false;

/// Default cap on TOTAL attempts (primary + fallbacks) for one request, so a
/// long list of 429-ing free profiles can never spin forever (T-F6 "cap").
const int kFreeModelFallbackDefaultMaxAttempts = 3;

/// Default base backoff before the FIRST fallback attempt; doubles per attempt
/// up to [FreeModelFallbackSettings.maxBackoff] (T-F6 "backoff").
const Duration kFreeModelFallbackDefaultBaseBackoff =
    Duration(milliseconds: 500);

/// Default ceiling on a single backoff delay so exponential growth is bounded.
const Duration kFreeModelFallbackDefaultMaxBackoff = Duration(seconds: 8);

/// User-tunable settings for free-model fallback rotation (T-F6).
///
/// Immutable; defaults satisfy the "off by default, bounded" invariant.
class FreeModelFallbackSettings {
  const FreeModelFallbackSettings({
    this.enabled = kFreeModelFallbackEnabledByDefault,
    this.maxAttempts = kFreeModelFallbackDefaultMaxAttempts,
    this.baseBackoff = kFreeModelFallbackDefaultBaseBackoff,
    this.maxBackoff = kFreeModelFallbackDefaultMaxBackoff,
  });

  /// Master opt-in. `false` (default) → the selector is a no-op for every
  /// status code; the existing single-profile flow is unchanged.
  final bool enabled;

  /// Hard cap on TOTAL attempts (the primary try counts as attempt 0, so a
  /// cap of `3` permits the primary + 2 fallbacks). Always ≥ 1 in effect.
  final int maxAttempts;

  /// Backoff before the first fallback; doubles each subsequent attempt.
  final Duration baseBackoff;

  /// Upper bound on any single computed backoff delay.
  final Duration maxBackoff;

  FreeModelFallbackSettings copyWith({
    bool? enabled,
    int? maxAttempts,
    Duration? baseBackoff,
    Duration? maxBackoff,
  }) =>
      FreeModelFallbackSettings(
        enabled: enabled ?? this.enabled,
        maxAttempts: maxAttempts ?? this.maxAttempts,
        baseBackoff: baseBackoff ?? this.baseBackoff,
        maxBackoff: maxBackoff ?? this.maxBackoff,
      );

  @override
  bool operator ==(Object other) =>
      other is FreeModelFallbackSettings &&
      other.enabled == enabled &&
      other.maxAttempts == maxAttempts &&
      other.baseBackoff == baseBackoff &&
      other.maxBackoff == maxBackoff;

  @override
  int get hashCode => Object.hash(enabled, maxAttempts, baseBackoff, maxBackoff);
}

/// HTTP status that triggers a rotation. Only a genuine rate-limit advances the
/// chain (T-F6: "a non-429 error does NOT rotate").
const int kRateLimitStatus = 429;

/// The selector's verdict after one attempt failed (or before the first try).
sealed class FallbackDecision {
  const FallbackDecision();
}

/// Try [profile] next, after waiting [backoff]. [attempt] is the 1-based index
/// of THIS fallback (the primary try is attempt 0), so the caller can surface
/// "retrying via `<profile>` (attempt N)" and knows which model answered.
class FallbackRetry extends FallbackDecision {
  const FallbackRetry({
    required this.profile,
    required this.backoff,
    required this.attempt,
  });

  final LlmProfile profile;
  final Duration backoff;
  final int attempt;

  @override
  bool operator ==(Object other) =>
      other is FallbackRetry &&
      other.profile == profile &&
      other.backoff == backoff &&
      other.attempt == attempt;

  @override
  int get hashCode => Object.hash(profile, backoff, attempt);

  @override
  String toString() =>
      'FallbackRetry(${profile.name}, +${backoff.inMilliseconds}ms, '
      'attempt $attempt)';
}

/// Why the rotation stopped without proposing another profile.
enum FallbackStopReason {
  /// The setting is off (the default) — no behavioural change at all.
  disabled,

  /// The failure was not a 429, so rotating would mask a real error.
  notRateLimited,

  /// Every configured fallback profile has been tried (chain exhausted).
  noMoreProfiles,

  /// The total-attempts cap was reached before the pool ran out.
  capReached,
}

/// Terminal verdict: do not propose another profile. Carries the [reason] so
/// the caller can surface the right message ("rate-limited, no free models
/// left" vs. propagating the original non-429 error).
class FallbackStop extends FallbackDecision {
  const FallbackStop(this.reason);

  final FallbackStopReason reason;

  // Named singletons for ergonomic switch-arms and value equality.
  static const FallbackStop disabled =
      FallbackStop(FallbackStopReason.disabled);
  static const FallbackStop notRateLimited =
      FallbackStop(FallbackStopReason.notRateLimited);
  static const FallbackStop noMoreProfiles =
      FallbackStop(FallbackStopReason.noMoreProfiles);
  static const FallbackStop capReached =
      FallbackStop(FallbackStopReason.capReached);

  @override
  bool operator ==(Object other) =>
      other is FallbackStop && other.reason == reason;

  @override
  int get hashCode => reason.hashCode;

  @override
  String toString() => 'FallbackStop(${reason.name})';
}

/// Pure, stateless rotation planner for free-model fallback (T-F6).
///
/// The caller owns the loop and the actual HTTP calls; this class only decides
/// "given the failure I just saw and how many attempts I've made, what next?".
/// That keeps it trivially unit-testable and free of any network/Dio coupling.
///
/// [pool] is the ordered list of the user's configured FREE profiles to fall
/// back through, **oldest-tried-first** (the caller orders it; this class does
/// not reorder). The primary/active profile is the caller's responsibility to
/// try first — it is NOT part of [pool] and is never mutated here.
class FreeModelFallbackSelector {
  FreeModelFallbackSelector({
    required this.settings,
    required List<LlmProfile> pool,
  }) : pool = List<LlmProfile>.unmodifiable(pool);

  final FreeModelFallbackSettings settings;

  /// Fallback candidates in oldest-tried-first order (primary excluded).
  final List<LlmProfile> pool;

  /// Decide what to do after an attempt returned [statusCode].
  ///
  /// [priorAttempts] is how many attempts have ALREADY happened (the primary
  /// try is `1` by the time you first consult this; a fresh fallback bumps it).
  /// Pass the count INCLUDING the just-failed primary, so the first call after
  /// the primary 429s has `priorAttempts == 1`.
  ///
  /// Contract (the T-F6 verify cases):
  ///   • disabled            → [FallbackStop.disabled]      (no-op, any code)
  ///   • statusCode != 429   → [FallbackStop.notRateLimited] (never rotate)
  ///   • cap reached         → [FallbackStop.capReached]
  ///   • pool exhausted      → [FallbackStop.noMoreProfiles]
  ///   • otherwise           → [FallbackRetry] with the next profile + backoff
  FallbackDecision decide({
    required int statusCode,
    required int priorAttempts,
  }) {
    // Off by default → provably no behavioural change for ANY status code.
    if (!settings.enabled) return FallbackStop.disabled;

    // Only a genuine rate-limit advances the chain; a real error propagates.
    if (statusCode != kRateLimitStatus) return FallbackStop.notRateLimited;

    // `priorAttempts` already counts the primary; the next fallback is the
    // (priorAttempts)-th entry of the 0-indexed pool (pool[0] is the 1st
    // fallback, used after the primary's single failure).
    final fallbackIndex = priorAttempts - 1;

    // Total-attempts cap (primary + fallbacks). A cap < 1 still allows the
    // primary; it just permits zero fallbacks.
    final cap = settings.maxAttempts < 1 ? 1 : settings.maxAttempts;
    if (priorAttempts >= cap) return FallbackStop.capReached;

    // Ran out of configured free profiles to try.
    if (fallbackIndex < 0 || fallbackIndex >= pool.length) {
      return FallbackStop.noMoreProfiles;
    }

    return FallbackRetry(
      profile: pool[fallbackIndex],
      backoff: backoffFor(priorAttempts),
      attempt: priorAttempts,
    );
  }

  /// Exponential backoff for the given 1-based attempt, capped at
  /// [FreeModelFallbackSettings.maxBackoff]. attempt 1 → base, 2 → 2×base, …
  Duration backoffFor(int attempt) {
    if (attempt < 1) return Duration.zero;
    final base = settings.baseBackoff.inMicroseconds;
    // Shift instead of pow() to stay int-exact and avoid float drift; clamp the
    // exponent so the shift can never overflow on a pathological attempt count.
    final shift = (attempt - 1).clamp(0, 30);
    final scaled = base * (1 << shift);
    final capped = scaled > settings.maxBackoff.inMicroseconds
        ? settings.maxBackoff.inMicroseconds
        : scaled;
    return Duration(microseconds: capped);
  }
}
