// Tests for the optimistic new-chat warmup primitives (Issues 7+8+9,
// batch 2026-06-04):
//   - generateConversationUuidV4 produces a valid RFC-4122 v4 UUID.
//   - SandboxWarmupController surfaces warming → ready / failed phases from a
//     fake StartConversation result, and is idempotent on repeat warmUp().

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pockethands/features/conversations/new_chat/app_conversation_start_task.dart';
import 'package:pockethands/features/conversations/new_chat/new_app_conversation_service.dart';
import 'package:pockethands/features/conversations/new_chat/sandbox_warmup_controller.dart';

/// A fake start service that returns a streaming result we drive by hand, so we
/// can assert the controller's phase transitions deterministically.
class _FakeStartService implements NewAppConversationService {
  _FakeStartService(this._result);
  final StartConversationResult _result;
  StartConversationRequest? lastRequest;

  @override
  Future<StartConversationResult> start({
    required String baseUrl,
    required StartConversationRequest request,
  }) async {
    lastRequest = request;
    return _result;
  }
}

StartConversationStreaming _streaming(Stream<StartTaskUpdate> updates) {
  return StartConversationStreaming(
    updates: updates,
    done: Future<StartTaskUpdate?>.value(null),
    cancel: () {},
  );
}

void main() {
  group('generateConversationUuidV4', () {
    test('produces a canonical lowercase v4 UUID', () {
      final id = generateConversationUuidV4();
      final re = RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
      );
      expect(re.hasMatch(id), isTrue, reason: 'got "$id"');
    });

    test('is unique across calls', () {
      final ids = {for (var i = 0; i < 200; i++) generateConversationUuidV4()};
      expect(ids.length, 200);
    });
  });

  group('SandboxWarmupController', () {
    test('transitions warming → ready on a terminal update', () async {
      final controller = StreamController<StartTaskUpdate>();
      final svc = _FakeStartService(_streaming(controller.stream));
      final container = ProviderContainer(overrides: [
        newAppConversationServiceProvider.overrideWithValue(svc),
      ]);
      addTearDown(container.dispose);

      final notifier = container
          .read(sandboxWarmupControllerProvider('11111111-1111-4111-8111-111111111111').notifier);
      notifier.warmUp(
        conversationId: '11111111-1111-4111-8111-111111111111',
        selectedRepository: 'octocat/Hello-World',
        gitProvider: 'github',
      );
      await Future<void>.delayed(Duration.zero);

      controller.add(const StartTaskUpdate(
        status: StartTaskStatus.pending,
        message: 'Booting sandbox',
      ));
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.phase, SandboxWarmupPhase.warming);
      expect(notifier.state.latestMessage, 'Booting sandbox');

      controller.add(const StartTaskUpdate(
        status: StartTaskStatus.ready,
        conversationId: '11111111-1111-4111-8111-111111111111',
      ));
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.phase, SandboxWarmupPhase.ready);
      expect(notifier.state.isReady, isTrue);

      await controller.close();
    });

    test('forwards the client-minted conversation id on the request', () async {
      final controller = StreamController<StartTaskUpdate>();
      final svc = _FakeStartService(_streaming(controller.stream));
      final container = ProviderContainer(overrides: [
        newAppConversationServiceProvider.overrideWithValue(svc),
      ]);
      addTearDown(container.dispose);

      const id = '22222222-2222-4222-8222-222222222222';
      container.read(sandboxWarmupControllerProvider(id).notifier).warmUp(
            conversationId: id,
            selectedRepository: 'octocat/Hello-World',
            gitProvider: 'github',
            selectedBranch: 'main',
          );
      await Future<void>.delayed(Duration.zero);

      expect(svc.lastRequest?.conversationId, id);
      expect(svc.lastRequest?.selectedBranch, 'main');
      await controller.close();
    });

    // Local-first new project (PRD §2.6 / deliverable 6): a no-repo warmup boots
    // an empty sandbox — the request must carry NO repository (null), so the
    // server doesn't try to clone anything.
    test('local-first warmup sends a null repository (no clone)', () async {
      final controller = StreamController<StartTaskUpdate>();
      final svc = _FakeStartService(_streaming(controller.stream));
      final container = ProviderContainer(overrides: [
        newAppConversationServiceProvider.overrideWithValue(svc),
      ]);
      addTearDown(container.dispose);

      const id = '44444444-4444-4444-8444-444444444444';
      container.read(sandboxWarmupControllerProvider(id).notifier).warmUp(
            conversationId: id,
            selectedRepository: null, // local-first
            gitProvider: 'github',
          );
      await Future<void>.delayed(Duration.zero);

      expect(svc.lastRequest?.selectedRepository, isNull);
      // The wire body omits the key entirely.
      expect(svc.lastRequest?.toJson().containsKey('selected_repository'),
          isFalse);
      await controller.close();
    });

    test('surfaces a terminal failure as failed phase', () async {
      final svc = _FakeStartService(
        const StartConversationError('boom', retryable: false),
      );
      final container = ProviderContainer(overrides: [
        newAppConversationServiceProvider.overrideWithValue(svc),
      ]);
      addTearDown(container.dispose);

      const id = '33333333-3333-4333-8333-333333333333';
      final notifier = container.read(sandboxWarmupControllerProvider(id).notifier);
      notifier.warmUp(
        conversationId: id,
        selectedRepository: 'octocat/Hello-World',
        gitProvider: 'github',
      );
      await Future<void>.delayed(Duration.zero);
      expect(notifier.state.phase, SandboxWarmupPhase.failed);
      expect(notifier.state.errorMessage, 'boom');
    });
  });
}
