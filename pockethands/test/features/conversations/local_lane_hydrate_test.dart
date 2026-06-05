// Offline-Ask T-L6b2 / PRD §4.7 — open a `local:` conversation into the LOCAL
// LANE: the ChatScreen's events controller must detect the `local:` id, SKIP
// the server events poll (no 404 loop), and hydrate the transcript from
// [LocalChatRepository] (read-only resume on reopen).
//
// These are CONTROLLER-level tests (no `pumpWidget`) that drive the REAL drift
// hydrate pipeline directly — per the project guardrail (2026-06-05 22:30):
// cover the real drift read/write in a pure `test()` and keep drift OUT of the
// widget pump loop. `hydrate()` is a one-shot select (no `watch()` stream), so
// there is no keep-alive timer to wedge the runner.
//
// Coverage:
//   - A `local:` chat hydrates its transcript in seq order, with stored roles
//     mapped onto MessageRole, and NEVER touches the server (lastResult stays
//     null because no poll ran → the 404 loop is structurally avoided).
//   - Signed out (no cache scope) → empty transcript, bootstrapping cleared, no
//     unscoped read (account isolation holds).
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/core/cache/cache_scope.dart';
import 'package:pockethands/features/conversations/chat_screen.dart';
import 'package:pockethands/features/conversations/event.dart';
import 'package:pockethands/features/local_models/local_chat_repository.dart';

const account = 'github:42';

/// Pump the event loop until [predicate] holds or [maxTurns] is exhausted. The
/// controller fires `_hydrateLocal()` unawaited in its constructor; a few
/// micro/event-loop turns let the single awaited drift read settle.
Future<void> _settle(bool Function() predicate, {int maxTurns = 50}) async {
  for (var i = 0; i < maxTurns && !predicate(); i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late AppDatabase db;
  var tick = DateTime.utc(2026, 1, 1);
  DateTime clock() => tick = tick.add(const Duration(seconds: 1));

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    tick = DateTime.utc(2026, 1, 1);
  });

  tearDown(() async {
    await db.close();
  });

  ProviderContainer makeContainer({String? scope = account}) {
    return ProviderContainer(
      overrides: <Override>[
        appDatabaseProvider.overrideWithValue(db),
        cacheScopeProvider.overrideWithValue(scope),
      ],
    );
  }

  test('hydrates a local: transcript in seq order and skips the server poll',
      () async {
    // Seed a local chat with two turns (appended OUT of seq order to prove the
    // hydrate sorts by seq, exactly like a resumed server chat).
    final repo = LocalChatRepository(
      db.localConversationsDao,
      db.localEventsDao,
      clock: clock,
    );
    final id = await repo.startConversation(
      accountId: account,
      id: 'c1',
      title: 'Grounded ask',
    );
    await repo.appendTurn(
      accountId: account,
      conversationId: id,
      eventId: 'e2',
      seq: 2,
      role: 'assistant',
      content: 'It lives in lib/main.dart.',
    );
    await repo.appendTurn(
      accountId: account,
      conversationId: id,
      eventId: 'e1',
      seq: 1,
      role: 'user',
      content: 'Where is main()?',
    );

    final container = makeContainer();
    addTearDown(container.dispose);
    // Keep the autoDispose controller alive while we wait for hydrate.
    final sub = container.listen(
      chatEventsControllerProvider(id),
      (_, _) {},
    );
    addTearDown(sub.close);

    await _settle(() => !container.read(chatEventsControllerProvider(id)).bootstrapping);

    final state = container.read(chatEventsControllerProvider(id));
    // Transcript hydrated in seq order with stored roles mapped.
    expect(state.events.map((e) => e.id).toList(), <String>['e1', 'e2']);
    expect(state.events[0].role, MessageRole.user);
    expect(state.events[0].text, 'Where is main()?');
    expect(state.events[1].role, MessageRole.assistant);
    expect(state.events[1].text, 'It lives in lib/main.dart.');
    // Every hydrated row is a message event.
    expect(
      state.events.every((e) => e.kind == ConversationEventKind.message),
      isTrue,
    );
    // The bootstrap spinner is cleared...
    expect(state.bootstrapping, isFalse);
    // ...and NO server poll ran — `lastResult` is only ever set by `_apply`
    // after a network fetch, so its null-ness proves the 404 loop was skipped.
    expect(state.lastResult, isNull);
    expect(state.unauthorized, isFalse);
  });

  test('signed out: a local: chat hydrates to empty without an unscoped read',
      () async {
    // Seed under a real account so a leaky (unscoped) read WOULD surface it.
    final repo = LocalChatRepository(
      db.localConversationsDao,
      db.localEventsDao,
      clock: clock,
    );
    final id = await repo.startConversation(accountId: account, id: 'c1');
    await repo.appendTurn(
      accountId: account,
      conversationId: id,
      eventId: 'e1',
      seq: 1,
      role: 'user',
      content: 'secret',
    );

    final container = makeContainer(scope: null); // nobody signed in
    addTearDown(container.dispose);
    final sub = container.listen(
      chatEventsControllerProvider(id),
      (_, _) {},
    );
    addTearDown(sub.close);

    await _settle(() => !container.read(chatEventsControllerProvider(id)).bootstrapping);

    final state = container.read(chatEventsControllerProvider(id));
    expect(state.events, isEmpty); // account isolation: no leak when signed out
    expect(state.bootstrapping, isFalse);
    expect(state.lastResult, isNull); // still no server poll
  });
}
