// T03 — mid-conversation mode switching: `_send()` reads the CURRENT
// composer mode each time it runs, so flipping Agent⇄Ralph mid-chat takes
// effect on the very next send.
//
// `_send()` does exactly `composerSendActionForMode(ref.read(provider))` —
// these tests exercise that same pair (pure mapper + live provider read) so
// the contract is covered without standing up the whole Composer widget tree.

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/chat_screen.dart';
import 'package:pockethands/features/conversations/composer_mode.dart';

void main() {
  test('composerSendActionForMode maps each mode to its send action', () {
    expect(
      composerSendActionForMode(ComposerMode.agent),
      ComposerSendAction.agentSend,
    );
    expect(
      composerSendActionForMode(ComposerMode.ralph),
      ComposerSendAction.ralphSynthesize,
    );
  });

  test('a mid-conversation switch changes the next send action', () async {
    final container = ProviderContainer(
      overrides: [
        composerModeStoreProvider
            .overrideWithValue(InMemoryComposerModeStore()),
      ],
    );
    addTearDown(container.dispose);

    const conversationId = 'conv-1';
    final notifier = container
        .read(composerModeControllerProvider(conversationId).notifier);

    ComposerSendAction nextAction() => composerSendActionForMode(
          container.read(composerModeControllerProvider(conversationId)),
        );

    // Default: Agent → normal turn-by-turn send.
    expect(nextAction(), ComposerSendAction.agentSend);

    // Switch to Ralph mid-conversation → the very next send reads Ralph.
    await notifier.setMode(ComposerMode.ralph);
    expect(nextAction(), ComposerSendAction.ralphSynthesize);

    // Switch back to Agent → the next send is a normal turn again.
    await notifier.setMode(ComposerMode.agent);
    expect(nextAction(), ComposerSendAction.agentSend);
  });

  test('ralph-mode placeholder copy is non-empty and mentions Agent', () {
    // The placeholder must steer the user back to Agent for normal sends
    // until the Phase 3 synthesis flow lands.
    expect(kRalphModePlaceholderMessage, isNotEmpty);
    expect(kRalphModePlaceholderMessage, contains('Agent'));
  });
}
