// Model-discovery service for the "Add LLM provider" flow (PRD
// POCKETHANDS LLM Profiles overhaul, T-LP-3 / AC-4 / AC-5 / §0.2).
//
// Given a provider + credentials this probes the provider's models
// endpoint and returns a typed [ModelDiscoveryResult]. It talks DIRECTLY
// to the LLM provider (api.anthropic.com, api.openai.com, …), NOT to the
// user's OpenHands server — so it rides a PLAIN Dio with NO auth
// interceptor: we must never attach the OpenHands JWT to a third-party
// host. Discovery is best-effort; every failure degrades to a
// human-readable result the UI turns into the manual-entry fallback
// (AC-5) so the user is NEVER blocked.
//
// SECURITY: the API key must NEVER appear in a result message or a log
// line. The Google adapter puts the key in the query string (Google's
// convention) so that URL is NEVER logged, and the network humanizer
// uses only canned strings — it never echoes `DioException.message`,
// which could otherwise contain the request URL (and thus the key).
// T-LP-4 adds a regression test asserting the key never leaks.

import 'dart:developer' as developer;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'llm_provider.dart';

/// One model row returned by a provider's discovery endpoint.
@immutable
class DiscoveredModel {
  const DiscoveredModel({
    required this.id,
    this.displayName,
    this.contextWindow,
  });

  /// The model identifier passed verbatim to the server profile
  /// (e.g. `gpt-5`, `claude-opus-4-7`, `gemini-3-pro`).
  final String id;

  /// Optional human-friendly label some providers supply (Google).
  final String? displayName;

  /// Optional context-window size, when the provider reports it.
  final int? contextWindow;
}

/// Result of a discovery probe. Sealed so the UI can exhaustively switch
/// on the four outcomes (AC-4 / AC-5).
sealed class ModelDiscoveryResult {
  const ModelDiscoveryResult();
}

/// Discovery succeeded with ≥1 model — the multi-select list renders.
class ModelDiscoveryOk extends ModelDiscoveryResult {
  const ModelDiscoveryOk(this.models);
  final List<DiscoveredModel> models;
}

/// The credentials were rejected (401/403). The form stays so the user
/// can re-paste the key — this is the ONLY result that does not fall
/// back to manual model entry (AC-5).
class ModelDiscoveryUnauthorized extends ModelDiscoveryResult {
  const ModelDiscoveryUnauthorized([this.message]);
  final String? message;
}

/// The endpoint exists but doesn't expose a usable model list (404,
/// malformed body, or an empty list). UI auto-shows manual entry.
class ModelDiscoveryUnsupported extends ModelDiscoveryResult {
  const ModelDiscoveryUnsupported([this.message]);
  final String? message;
}

/// A network/transport failure (timeout, connection error, 5xx). UI
/// auto-shows manual entry.
class ModelDiscoveryError extends ModelDiscoveryResult {
  const ModelDiscoveryError(this.message);
  final String message;
}

/// The provider rate-limited the discovery request (HTTP 429). Distinct
/// from [ModelDiscoveryError] so the UI can show a "try again shortly"
/// message instead of a generic server-error one (T11: useful 429s).
/// UI auto-shows manual entry, same as other non-auth failures.
class ModelDiscoveryRateLimited extends ModelDiscoveryResult {
  const ModelDiscoveryRateLimited([this.message]);
  final String? message;
}

class ModelDiscoveryService {
  ModelDiscoveryService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// Tight budget — the user is staring at a spinner (PRD §0.2). Connect
  /// timeout is set on the injected Dio's [BaseOptions]; receive is
  /// per-request here.
  static const Duration _sendTimeout = Duration(seconds: 5);
  static const Duration _receiveTimeout = Duration(seconds: 8);

  static const String _anthropicModelsUrl =
      'https://api.anthropic.com/v1/models';
  static const String _googleModelsBase =
      'https://generativelanguage.googleapis.com/v1beta/models';

  /// Single entry point. Dispatches to the per-provider adapter.
  Future<ModelDiscoveryResult> discover({
    required LlmProvider provider,
    required String baseUrl,
    required String apiKey,
    CancelToken? cancelToken,
  }) async {
    switch (provider) {
      case LlmProvider.anthropic:
        return _discoverAnthropic(apiKey, cancelToken);
      case LlmProvider.google:
        return _discoverGoogle(apiKey, cancelToken);
      case LlmProvider.openai:
      case LlmProvider.openrouter:
      case LlmProvider.groq:
      case LlmProvider.cerebras:
      case LlmProvider.nvidiaNim:
      case LlmProvider.opencodeZen:
      case LlmProvider.otherCompatible:
        return _discoverOpenAiCompatible(baseUrl, apiKey, cancelToken);
    }
  }

  // ─── Adapters ──────────────────────────────────────────────────────

  Future<ModelDiscoveryResult> _discoverOpenAiCompatible(
    String baseUrl,
    String apiKey,
    CancelToken? cancelToken,
  ) async {
    final trimmed = _trimTrailingSlashes(baseUrl);
    final uri = Uri.tryParse(trimmed);
    if (trimmed.isEmpty ||
        uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return const ModelDiscoveryError(
        'Enter a valid Base URL (including https://) before connecting.',
      );
    }
    // Double-`/v1` guard: a base already ending in `/v1` (OpenAI,
    // OpenRouter, Groq) must not become `/v1/v1/models`.
    final url =
        trimmed.endsWith('/v1') ? '$trimmed/models' : '$trimmed/v1/models';
    return _get(
      url,
      headers: {'Authorization': 'Bearer $apiKey'},
      parse: _parseOpenAiData,
      cancelToken: cancelToken,
    );
  }

  Future<ModelDiscoveryResult> _discoverAnthropic(
    String apiKey,
    CancelToken? cancelToken,
  ) async {
    // Anthropic's models host is fixed; the form hides the base-URL field
    // for it (AC-2), but be defensive and ignore anything passed.
    developer.log(
      'Anthropic discovery uses the fixed host; ignoring any custom base URL.',
      name: 'ModelDiscoveryService',
    );
    return _get(
      _anthropicModelsUrl,
      headers: {
        'x-api-key': apiKey,
        'anthropic-version': '2023-06-01',
      },
      parse: _parseOpenAiData,
      cancelToken: cancelToken,
    );
  }

  Future<ModelDiscoveryResult> _discoverGoogle(
    String apiKey,
    CancelToken? cancelToken,
  ) async {
    // Google takes the key as a query param. This URL is NEVER logged.
    final url = '$_googleModelsBase?key=$apiKey';
    return _get(
      url,
      headers: const {},
      parse: _parseGoogleModels,
      cancelToken: cancelToken,
    );
  }

  // ─── Shared request + status mapping ───────────────────────────────

  Future<ModelDiscoveryResult> _get(
    String url, {
    required Map<String, String> headers,
    required List<DiscoveredModel>? Function(Object? body) parse,
    CancelToken? cancelToken,
  }) async {
    final Response<dynamic> response;
    try {
      response = await _dio.get<dynamic>(
        url,
        cancelToken: cancelToken,
        options: Options(
          headers: headers,
          // Inspect the status ourselves so each code maps to a typed
          // result instead of a generic DioException.
          validateStatus: (_) => true,
          sendTimeout: _sendTimeout,
          receiveTimeout: _receiveTimeout,
        ),
      );
    } on DioException catch (e) {
      return ModelDiscoveryError(_humanizeNetwork(e));
    }
    final code = response.statusCode ?? 0;
    if (code == 401 || code == 403) {
      return const ModelDiscoveryUnauthorized(
        'API key rejected. Check that you pasted it correctly.',
      );
    }
    if (code < 200 || code >= 300) {
      if (code == 429) {
        return const ModelDiscoveryRateLimited(
          "You're being rate-limited (HTTP 429). Wait a moment and try "
          'again, or type a model id manually below.',
        );
      }
      if (code >= 500) {
        return ModelDiscoveryError(
          'The provider returned a server error (HTTP $code). '
          'Try again in a moment.',
        );
      }
      return ModelDiscoveryUnsupported(
        'This endpoint did not return a model list (HTTP $code). '
        'You can still type a model id manually below.',
      );
    }
    final models = parse(response.data);
    if (models == null) {
      return const ModelDiscoveryUnsupported(
        "Couldn't read the model list from this endpoint. "
        'You can still type a model id manually below.',
      );
    }
    if (models.isEmpty) {
      return const ModelDiscoveryUnsupported(
        'The provider returned an empty model list. '
        'You can still type a model id manually below.',
      );
    }
    return ModelDiscoveryOk(List<DiscoveredModel>.unmodifiable(models));
  }

  // ─── Parsers (return null on a shape we can't read) ────────────────

  /// OpenAI-compatible + Anthropic: `{ "data": [ {"id": "..."}, ... ] }`.
  /// Populates [DiscoveredModel.contextWindow] when the row (or its nested
  /// `model_info`, LiteLLM's shape) reports one — the capability-gate PRD §3.4
  /// "cheap win" that finally fills the previously-dead field. Used only for
  /// warning copy, never for client-side token math (NG4).
  static List<DiscoveredModel>? _parseOpenAiData(Object? body) {
    if (body is! Map) return null;
    final raw = body['data'];
    if (raw is! List) return null;
    final out = <DiscoveredModel>[];
    for (final entry in raw) {
      if (entry is Map) {
        final id = entry['id'];
        if (id is String && id.trim().isNotEmpty) {
          out.add(DiscoveredModel(
            id: id.trim(),
            contextWindow: _contextWindowFrom(entry),
          ));
        }
      }
    }
    return out;
  }

  /// Pull a positive context-window int out of a discovery row, tolerating the
  /// several keys providers use: top-level `context_window` /
  /// `context_length` / `max_context_length` / `max_input_tokens`, or a nested
  /// `model_info` map (LiteLLM). Returns null when none is present/usable.
  static int? _contextWindowFrom(Map<Object?, Object?> entry) {
    const keys = <String>[
      'context_window',
      'context_length',
      'max_context_length',
      'max_input_tokens',
    ];
    for (final key in keys) {
      final v = _positiveInt(entry[key]);
      if (v != null) return v;
    }
    final info = entry['model_info'];
    if (info is Map) {
      for (final key in keys) {
        final v = _positiveInt(info[key]);
        if (v != null) return v;
      }
    }
    return null;
  }

  static int? _positiveInt(Object? value) {
    int? n;
    if (value is int) {
      n = value;
    } else if (value is num) {
      n = value.toInt();
    } else if (value is String) {
      n = int.tryParse(value.trim());
    }
    return (n != null && n > 0) ? n : null;
  }

  /// Google: `{ "models": [ {"name": "models/gemini-3-pro"}, ... ] }`.
  /// Strips the `models/` prefix so the id matches what LiteLLM expects.
  static List<DiscoveredModel>? _parseGoogleModels(Object? body) {
    if (body is! Map) return null;
    final raw = body['models'];
    if (raw is! List) return null;
    final out = <DiscoveredModel>[];
    for (final entry in raw) {
      if (entry is Map) {
        final name = entry['name'];
        if (name is String && name.trim().isNotEmpty) {
          final trimmed = name.trim();
          final id = trimmed.startsWith('models/')
              ? trimmed.substring('models/'.length)
              : trimmed;
          final display = entry['displayName'];
          out.add(DiscoveredModel(
            id: id,
            displayName: display is String && display.trim().isNotEmpty
                ? display.trim()
                : null,
            // Google reports the window as `inputTokenLimit` (§3.4).
            contextWindow: _positiveInt(entry['inputTokenLimit']),
          ));
        }
      }
    }
    return out;
  }

  // ─── Helpers ───────────────────────────────────────────────────────

  static String _trimTrailingSlashes(String s) {
    var out = s.trim();
    while (out.endsWith('/')) {
      out = out.substring(0, out.length - 1);
    }
    return out;
  }

  /// Canned, key-safe network-error messages. Deliberately does NOT echo
  /// `DioException.message` — for the Google adapter that string can hold
  /// the request URL, which contains the API key.
  static String _humanizeNetwork(DioException e) {
    if (CancelToken.isCancel(e)) return 'Discovery cancelled.';
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return 'Timed out reaching the provider. '
            'Check the Base URL and your connection.';
      case DioExceptionType.badCertificate:
        return "The provider's TLS certificate was rejected.";
      case DioExceptionType.connectionError:
        return "Couldn't reach the provider. "
            'Check the Base URL and your connection.';
      case DioExceptionType.cancel:
        return 'Discovery cancelled.';
      case DioExceptionType.badResponse:
        return 'The provider returned an unexpected response.';
      case DioExceptionType.unknown:
        return 'Unexpected network error reaching the provider.';
    }
  }
}

/// Riverpod-injectable singleton. Uses a PLAIN [Dio] (NOT
/// [authenticatedDioProvider]) because discovery hits third-party LLM
/// hosts — attaching the OpenHands JWT there would leak it. Connect
/// timeout is set here; receive/send timeouts are per-request. Tests
/// override this provider with a service built on an adapter-stubbed Dio.
final modelDiscoveryServiceProvider = Provider<ModelDiscoveryService>((ref) {
  return ModelDiscoveryService(
    dio: Dio(BaseOptions(connectTimeout: const Duration(seconds: 5))),
  );
});
