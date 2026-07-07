// D4.1 — OFFLINE "Continue in GoCode" decision logic.
//
// When the device is offline, "Continue in GoCode" can't warm a server sandbox.
// [decideOfflineContinue] is the pure branch that chooses between:
//   - signInRequired  (no account scope)
//   - openLocalChat   (≥1 downloaded model → route to it, seed the transcript)
//   - getModel        (no on-device model → "download a model / reconnect")
//
// This is extracted from [ExternalIdeChatScreen._continueOffline] precisely so
// it can be tested without pumping the screen's heavy provider graph (cached
// repo-search + connectivity + drift), which otherwise never settles offline.

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/ide_chats/offline_continue_decision.dart';

void main() {
  group('decideOfflineContinue', () {
    test('no account scope → signInRequired (even with a model present)', () {
      final d = decideOfflineContinue(
        accountId: null,
        downloadedModelIds: const ['qwen'],
      );
      expect(d.action, OfflineContinueAction.signInRequired);
      expect(d.modelId, isNull);
    });

    test('empty account scope → signInRequired', () {
      final d = decideOfflineContinue(
        accountId: '',
        downloadedModelIds: const ['qwen'],
      );
      expect(d.action, OfflineContinueAction.signInRequired);
    });

    test('signed in + no models → getModel', () {
      final d = decideOfflineContinue(
        accountId: 'acct-A',
        downloadedModelIds: const [],
      );
      expect(d.action, OfflineContinueAction.getModel);
      expect(d.modelId, isNull);
    });

    test('signed in + a model → openLocalChat routed to the first model', () {
      final d = decideOfflineContinue(
        accountId: 'acct-A',
        downloadedModelIds: const ['qwen-2.5-coder', 'phi-3'],
      );
      expect(d.action, OfflineContinueAction.openLocalChat);
      // Most-preferred (first) model wins.
      expect(d.modelId, 'qwen-2.5-coder');
    });

    test('blank/whitespace model ids are skipped (corrupt row must not win)',
        () {
      final d = decideOfflineContinue(
        accountId: 'acct-A',
        downloadedModelIds: const ['  ', '', 'real-model'],
      );
      expect(d.action, OfflineContinueAction.openLocalChat);
      expect(d.modelId, 'real-model');
    });

    test('signed in + only blank model ids → getModel', () {
      final d = decideOfflineContinue(
        accountId: 'acct-A',
        downloadedModelIds: const ['', '   '],
      );
      expect(d.action, OfflineContinueAction.getModel);
    });

    test('value equality (== / hashCode) round-trips', () {
      const a = OfflineContinueDecision(
        OfflineContinueAction.openLocalChat,
        modelId: 'm',
      );
      const b = OfflineContinueDecision(
        OfflineContinueAction.openLocalChat,
        modelId: 'm',
      );
      const c = OfflineContinueDecision(OfflineContinueAction.getModel);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(c));
    });
  });
}
