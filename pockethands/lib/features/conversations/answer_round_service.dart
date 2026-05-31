// Thin client for `POST /api/v1/conversation/{id}/answer-round` (PRD §4).
//
// Posts a `pockethands.answer.v1` payload back to the OpenHands server,
// which correlates it to the paused question round by `round_id`,
// resolves the awaiting turn, and injects the answer as the next user
// turn (overlay route — see
// `.pockethands-patches/v0/openhands/server/questions/router.py`).
//
// Mirrors the defensive posture of `events_service.dart`: the auth
// interceptor attaches the active account's JWT, we inspect the status
// code ourselves (so 401 maps to a typed `Unauthorized`), and every
// failure path returns a value type rather than throwing — the inline
// [QuestionCard] surfaces a non-blocking error and lets the user retry.

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../services/structured_questions.dart';

/// Outcome of an [AnswerRoundService.submit] call.
sealed class AnswerRoundResult {
  const AnswerRoundResult();
}

/// The answer round was accepted (2xx).
class AnswerRoundOk extends AnswerRoundResult {
  const AnswerRoundOk();
}

/// The session is unauthorized (401). The auth interceptor will also
/// fire and bounce the user back to onboarding; we surface a typed
/// result so the card can stop spinning.
class AnswerRoundUnauthorized extends AnswerRoundResult {
  const AnswerRoundUnauthorized();
}

/// Any other failure — network error, 403 (round not owned by this
/// caller / conversation), 404 (round already resolved or unknown),
/// 422 (malformed body), or a 5xx. Carries a human-readable message.
class AnswerRoundFailure extends AnswerRoundResult {
  const AnswerRoundFailure(this.message);
  final String message;
}

class AnswerRoundService {
  AnswerRoundService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  /// POSTs [answer] to `/api/v1/conversation/{conversationId}/answer-round`.
  ///
  /// [baseUrl] is the OpenHands server URL (no trailing slash — see
  /// [ApiClient.normalizeBaseUrl]). [conversationId] is the conversation
  /// UUID (path segment); the server rejects a round that does not
  /// belong to the JWT subject + this conversation with a 403.
  Future<AnswerRoundResult> submit({
    required String baseUrl,
    required String conversationId,
    required AnswerRound answer,
  }) async {
    final normalized = ApiClient.normalizeBaseUrl(baseUrl);
    if (normalized == null) {
      return const AnswerRoundFailure('Server URL is not configured.');
    }
    final id = conversationId.trim();
    if (id.isEmpty) {
      return const AnswerRoundFailure('Conversation id is empty.');
    }
    final url = '$normalized/api/v1/conversation/$id/answer-round';
    try {
      final response = await _dio.post<dynamic>(
        url,
        data: answer.toJson(),
        options: Options(
          validateStatus: (_) => true,
          sendTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 30),
        ),
      );
      final code = response.statusCode ?? 0;
      if (code == 401) {
        return const AnswerRoundUnauthorized();
      }
      if (code == 403) {
        return const AnswerRoundFailure(
          'This question can no longer be answered from here.',
        );
      }
      if (code == 404) {
        return const AnswerRoundFailure(
          'This question is no longer awaiting an answer.',
        );
      }
      if (code < 200 || code >= 300) {
        return AnswerRoundFailure('Server replied with HTTP $code.');
      }
      return const AnswerRoundOk();
    } on DioException catch (e) {
      return AnswerRoundFailure(_humanize(e));
    } catch (e) {
      return AnswerRoundFailure(e.toString());
    }
  }

  static String _humanize(DioException e) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return 'Connection timed out. Check Tailscale is up and try again.';
      case DioExceptionType.badCertificate:
        return 'TLS certificate rejected.';
      case DioExceptionType.connectionError:
        return 'Could not reach the server. Is Tailscale connected?';
      case DioExceptionType.cancel:
        return 'Request cancelled.';
      case DioExceptionType.badResponse:
        return 'Server returned an unexpected response.';
      case DioExceptionType.unknown:
        return e.message ?? 'Unknown network error.';
    }
  }
}

/// Riverpod-injectable singleton — built on [authenticatedDioProvider]
/// so the answer POST carries the active account's JWT (the server
/// derives ownership from the `sub`, never from the body).
final answerRoundServiceProvider = Provider<AnswerRoundService>((ref) {
  return AnswerRoundService(dio: ref.watch(authenticatedDioProvider));
});
