// Pre-flight tool-calling capability probe client (Agentic-Capability Gate
// PRD §3 / G1-G3, tracker T3). Given a saved profile NAME, this asks the
// user's OpenHands server to run ONE cheap `/chat/completions` round-trip
// against that profile's model and report whether the model can emit a tool
// call (`agentic_capable`). The Flutter LLM-Profiles screen uses the verdict
// to BLOCK assigning a non-tool-caller to an agentic role (Worker / Oracle
// Prime) and to WARN — but not block — on the Oracle tile (§3.6 / §3.5).
//
// Unlike [ModelDiscoveryService] (which talks DIRECTLY to third-party LLM
// hosts on a plain Dio), this endpoint lives on the user's OWN OpenHands
// server, so it rides the AUTHENTICATED Dio: the per-user JWT scopes the
// probe to the caller's own `settings.json` profiles (PRD §3.2). The server
// resolves the profile's model/base_url/api_key itself and NEVER returns the
// key — this client only ever sees the key-safe response block (§3.2/§3.7).
//
// Failure philosophy (§3.5): block only the KNOWN-bad, never the unknown.
//   - reason ∈ {model_returned_no_tool_call, model_refused_prompt,
//     context_too_small, unauthorized} → a hard fail (block Worker/Prime).
//   - reason = provider_error, OR any client-side transport failure / non-2xx
//     / undeployed endpoint (404) → INCONCLUSIVE. Never block, never hang the
//     UI; the caller proceeds with a soft "couldn't verify" note.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/api/api_client.dart';

/// The §3.3 `reason` enum, mirrored verbatim from the server's
/// `routes/llm_capability.py` reason constants.
enum CapabilityProbeReason {
  /// `ok` — the model emitted a valid tool call.
  ok,

  /// `model_returned_no_tool_call` — replied but no tool call (the Sonnet
  /// wedge case from T3 of the wedge PRD). Deterministic → block.
  modelReturnedNoToolCall,

  /// `model_refused_prompt` — refused / safety-blocked the agent-style
  /// prompt. Deterministic → block.
  modelRefusedPrompt,

  /// `context_too_small` — the probe itself overflowed the model's window;
  /// it can't even hold the agent system prompt. Deterministic → block.
  contextTooSmall,

  /// `provider_error` — 5xx / network / timeout upstream; the probe is
  /// inconclusive. NEVER block (§3.5).
  providerError,

  /// `unauthorized` — bad API key (upstream 401/403). Block with a
  /// "fix your API key" message (§3.5).
  unauthorized,

  /// `model_returned_empty_completion` — PER_ROLE_CASCADE: the ADVISOR
  /// (oracle) probe got a reachable model that returned no usable prose. A
  /// deterministic fail for the oracle role only.
  modelReturnedEmptyCompletion,

  /// Any reason string the server sends that this client doesn't recognise
  /// (forwards-compat). Treated as inconclusive — never block.
  unknown;

  /// Forgiving parse of the server's `reason` string.
  static CapabilityProbeReason fromWire(Object? value) {
    if (value is String) {
      switch (value.trim()) {
        case 'ok':
          return CapabilityProbeReason.ok;
        case 'model_returned_no_tool_call':
          return CapabilityProbeReason.modelReturnedNoToolCall;
        case 'model_refused_prompt':
          return CapabilityProbeReason.modelRefusedPrompt;
        case 'context_too_small':
          return CapabilityProbeReason.contextTooSmall;
        case 'provider_error':
          return CapabilityProbeReason.providerError;
        case 'unauthorized':
          return CapabilityProbeReason.unauthorized;
        case 'model_returned_empty_completion':
          return CapabilityProbeReason.modelReturnedEmptyCompletion;
      }
    }
    return CapabilityProbeReason.unknown;
  }

  /// True for the deterministic, reproducible reasons that BLOCK an agentic
  /// (Worker / Oracle Prime) assignment per §3.5. `provider_error` and
  /// `unknown` are inconclusive and never block.
  bool get blocksAgenticAssignment {
    switch (this) {
      case CapabilityProbeReason.modelReturnedNoToolCall:
      case CapabilityProbeReason.modelRefusedPrompt:
      case CapabilityProbeReason.contextTooSmall:
      case CapabilityProbeReason.unauthorized:
      case CapabilityProbeReason.modelReturnedEmptyCompletion:
        return true;
      case CapabilityProbeReason.ok:
      case CapabilityProbeReason.providerError:
      case CapabilityProbeReason.unknown:
        return false;
    }
  }
}

/// PER_ROLE_CASCADE — which Autopilot role a probe is qualifying for. Drives
/// the optional `?role=` query param: [oracle] runs the lighter ADVISOR probe
/// (non-empty prose passes, no tool call required); [worker] and [oraclePrime]
/// run the strict AGENTIC (tool-call) probe.
enum AutopilotRole {
  worker,
  oracle,
  oraclePrime;

  /// The wire value sent as `?role=`. Matches the server's `_normalize_role`
  /// vocabulary in `routes/llm_capability.py`.
  String get wire {
    switch (this) {
      case AutopilotRole.worker:
        return 'worker';
      case AutopilotRole.oracle:
        return 'oracle';
      case AutopilotRole.oraclePrime:
        return 'oracle_prime';
    }
  }

  /// True when this role needs the strict agentic (tool-call) probe. The
  /// oracle is an advisor and only needs to reason.
  bool get isAgentic => this != AutopilotRole.oracle;
}

/// A server verdict block (the key-safe §3.3 response, minus the api_key the
/// server never sends).
@immutable
class CapabilityProbeVerdict {
  const CapabilityProbeVerdict({
    required this.agenticCapable,
    required this.reason,
    this.detail,
    this.model,
    this.contextWindow,
  });

  /// The server's overall pass/fail. Mirrors `agentic_capable`.
  final bool agenticCapable;

  /// The classified §3.3 reason.
  final CapabilityProbeReason reason;

  /// Optional human-readable detail line the server attached.
  final String? detail;

  /// The model string the server probed (for warning copy).
  final String? model;

  /// Optional context-window size, when the provider reported it (§3.4).
  final int? contextWindow;

  /// Parse a 2xx body into a verdict. Tolerates missing fields.
  static CapabilityProbeVerdict fromJson(Object? raw) {
    if (raw is! Map) {
      return const CapabilityProbeVerdict(
        agenticCapable: false,
        reason: CapabilityProbeReason.unknown,
      );
    }
    final capable = raw['agentic_capable'];
    final ctx = raw['context_window'];
    final model = raw['model'];
    final detail = raw['detail'];
    return CapabilityProbeVerdict(
      agenticCapable: capable is bool ? capable : false,
      reason: CapabilityProbeReason.fromWire(raw['reason']),
      detail: detail is String && detail.trim().isNotEmpty
          ? detail.trim()
          : null,
      model: model is String && model.trim().isNotEmpty ? model.trim() : null,
      contextWindow: ctx is int ? ctx : (ctx is num ? ctx.toInt() : null),
    );
  }
}

/// Outcome of [CapabilityProbeService.probe]. Sealed so the tile can switch
/// exhaustively over "got a verdict" vs "couldn't verify".
sealed class CapabilityProbeOutcome {
  const CapabilityProbeOutcome();
}

/// The server ran the probe and returned a verdict.
class CapabilityProbeOk extends CapabilityProbeOutcome {
  const CapabilityProbeOk(this.verdict);
  final CapabilityProbeVerdict verdict;
}

/// The probe could NOT produce a verdict (network/timeout/non-2xx/undeployed
/// endpoint/parse failure). INCONCLUSIVE: the caller must NOT block on this —
/// it degrades to a soft "couldn't verify, proceed at your own risk" note
/// (§3.5 / §3.6 "timeout → soft, never hang the UI").
class CapabilityProbeUnreachable extends CapabilityProbeOutcome {
  const CapabilityProbeUnreachable(this.message);
  final String message;
}

class CapabilityProbeService {
  CapabilityProbeService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Probe the saved profile named [profileName] on the user's OpenHands
  /// server. Returns a [CapabilityProbeOk] when the server answers, or a
  /// [CapabilityProbeUnreachable] for any inconclusive case. NEVER throws —
  /// the UI must never hang or crash on a probe (§3.6).
  Future<CapabilityProbeOutcome> probe({
    required String profileName,
    required String baseUrl,
    AutopilotRole? role,
    CancelToken? cancelToken,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const CapabilityProbeUnreachable('Server URL is not configured.');
    }
    final name = profileName.trim();
    if (name.isEmpty) {
      return const CapabilityProbeUnreachable('No profile selected.');
    }
    // PER_ROLE_CASCADE — append `?role=` so the server runs the role-correct
    // probe. Omitted (null) keeps the legacy strict agentic probe.
    final roleQuery = role == null ? '' : '?role=${role.wire}';
    final url = '$normalized/api/v1/llm-profiles/'
        '${Uri.encodeComponent(name)}/capability-probe$roleQuery';
    try {
      final response = await _dio.post<dynamic>(
        url,
        cancelToken: cancelToken,
        options: Options(
          contentType: 'application/json',
          // Inspect the status ourselves so each code maps to a typed
          // outcome instead of a generic DioException.
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 5),
          // The probe now runs in the BACKGROUND after the pick is already
          // saved (snappy-save fix), so it never blocks the UI. Reasoning
          // models behind the AI2 `cp/` bridge (opus / sonnet) legitimately
          // take 8–28 s to answer the probe, so a short client budget would
          // false-negative every reasoning model. Give the server's 30 s
          // upstream budget real headroom (35 s) — it's free, the user is not
          // waiting on it.
          receiveTimeout: const Duration(seconds: 35),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code < 200 || code >= 300) {
        // Endpoint-level 401/403 (JWT expired), 404 (endpoint not deployed
        // yet — T7), 5xx, etc. all degrade to inconclusive. The subsequent
        // save step surfaces a real auth error if the session expired.
        return CapabilityProbeUnreachable(
          "Couldn't verify this model (server replied HTTP $code).",
        );
      }
      return CapabilityProbeOk(
        CapabilityProbeVerdict.fromJson(response.data),
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) {
        return const CapabilityProbeUnreachable('Probe cancelled.');
      }
      return const CapabilityProbeUnreachable(
        "Couldn't reach the server to verify this model.",
      );
    } catch (e) {
      return const CapabilityProbeUnreachable(
        "Couldn't verify this model right now.",
      );
    }
  }
}

/// Riverpod-injectable singleton — built on the AUTHENTICATED Dio so the
/// probe carries the active account's JWT (the endpoint is on the user's own
/// OpenHands server, PRD §3.2). Tests override this with a fake service.
final capabilityProbeServiceProvider =
    Provider<CapabilityProbeService>((ref) {
  return CapabilityProbeService(dio: ref.watch(authenticatedDioProvider));
});
