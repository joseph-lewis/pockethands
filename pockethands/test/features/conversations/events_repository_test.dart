// T-C6 unit tests for [EventsRepository] — the chat transcript (events) cache
// slice (PRD §4.2 / §5 T-C6). Uses an in-memory drift database (hermetic, no
// path_provider). Proves the offline-transcript hydrate + persist behaviour and
// the safety invariants: per-account isolation, never-wipe-on-empty, seq
// ordering, null-scope passthrough, and lossless forward-compat round-trip.
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/conversations/event.dart';
import 'package:pockethands/features/conversations/events_repository.dart';

const accountA = 'github:111';
const accountB = 'github:222';
const conv1 = 'conv-1';
const conv2 = 'conv-2';

/// A server-decoded message event (carries a [ConversationEvent.raw] map, so the
/// cache round-trips it losslessly — the offline-transcript path).
ConversationEvent _msg(
  String id, {
  String role = 'assistant',
  String text = 'hello',
  String timestamp = '2026-01-01T00:00:00Z',
}) =>
    ConversationEvent.fromJson(<String, dynamic>{
      'id': id,
      'kind': 'message',
      'role': role,
      'timestamp': timestamp,
      'content': [
        {'type': 'text', 'text': text},
      ],
    })!;

void main() {
  late AppDatabase db;
  late EventsRepository repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = EventsRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  Future<List<ConversationEvent>> cached(String? scope, String conversationId) =>
      repo.cached(scope: scope, conversationId: conversationId);

  Future<void> persist(
    String? scope,
    String conversationId,
    List<ConversationEvent> events,
  ) =>
      repo.persist(
        scope: scope,
        conversationId: conversationId,
        events: events,
      );

  test('cold cache: returns an empty transcript', () async {
    expect(await cached(accountA, conv1), isEmpty);
  });

  test('persist then cached: full transcript, in seq (chronological) order',
      () async {
    await persist(accountA, conv1, [_msg('a'), _msg('b'), _msg('c')]);

    final back = await cached(accountA, conv1);
    expect(back.map((e) => e.id), ['a', 'b', 'c']);
  });

  test('seq ordering follows the persisted list order, not id/timestamp',
      () async {
    // Persist out of natural id order; the cache must read them back in the
    // exact order they were written (seq = list index).
    await persist(accountA, conv1, [
      _msg('zeta', timestamp: '2026-03-01T00:00:00Z'),
      _msg('alpha', timestamp: '2026-01-01T00:00:00Z'),
      _msg('mu', timestamp: '2026-02-01T00:00:00Z'),
    ]);

    final back = await cached(accountA, conv1);
    expect(back.map((e) => e.id), ['zeta', 'alpha', 'mu']);
  });

  test('re-persist appends new events and keeps order (incremental poll)',
      () async {
    await persist(accountA, conv1, [_msg('a'), _msg('b')]);
    await persist(accountA, conv1, [_msg('a'), _msg('b'), _msg('c')]);

    final back = await cached(accountA, conv1);
    expect(back.map((e) => e.id), ['a', 'b', 'c']);
  });

  test('an empty persist never wipes a good transcript', () async {
    await persist(accountA, conv1, [_msg('a'), _msg('b')]);
    await persist(accountA, conv1, const <ConversationEvent>[]);

    final back = await cached(accountA, conv1);
    expect(back.map((e) => e.id), ['a', 'b']);
  });

  test('per-conversation scoping: conv2 never sees conv1 events', () async {
    await persist(accountA, conv1, [_msg('a')]);
    await persist(accountA, conv2, [_msg('b')]);

    expect((await cached(accountA, conv1)).map((e) => e.id), ['a']);
    expect((await cached(accountA, conv2)).map((e) => e.id), ['b']);
  });

  test('per-account isolation: account B never sees account A transcript',
      () async {
    await persist(accountA, conv1, [_msg('a')]);
    await persist(accountB, conv1, [_msg('b')]);

    expect((await cached(accountA, conv1)).map((e) => e.id), ['a']);
    expect((await cached(accountB, conv1)).map((e) => e.id), ['b']);
  });

  test('null scope (signed out) is a pure no-op — nothing cached or read',
      () async {
    await persist(null, conv1, [_msg('a')]);
    // Nothing was written under any account.
    expect(await cached(accountA, conv1), isEmpty);
    // And a null-scope read is empty, never an unscoped query.
    expect(await cached(null, conv1), isEmpty);
  });

  test('rawJson round-trips losslessly incl. unknown forward-compat fields',
      () async {
    final fromServer = ConversationEvent.fromJson(<String, dynamic>{
      'id': 'fwd',
      'kind': 'message',
      'role': 'assistant',
      'timestamp': '2026-01-01T00:00:00Z',
      'content': [
        {'type': 'text', 'text': 'survives'},
      ],
      'mystery_field': 'kept', // unmodeled — must survive the cache round-trip
    })!;
    await persist(accountA, conv1, [fromServer]);

    final back = (await cached(accountA, conv1)).single;
    expect(back.id, 'fwd');
    expect(back.text, 'survives');
    expect(back.raw?['mystery_field'], 'kept');
    // Value-equality holds (raw is excluded from ==, but the modeled fields all
    // round-trip), confirming a faithful transcript hydrate.
    expect(back, fromServer);
  });

  test('agent_state_change events round-trip (drives the offline status pill)',
      () async {
    final stateChange = ConversationEvent.fromJson(<String, dynamic>{
      'id': 'state-1',
      'kind': 'agent_state_change',
      'agent_state': 'RUNNING',
      'timestamp': '2026-01-01T00:00:00Z',
    })!;
    await persist(accountA, conv1, [_msg('a'), stateChange]);

    final back = await cached(accountA, conv1);
    expect(back.map((e) => e.id), ['a', 'state-1']);
    expect(back.last.kind, ConversationEventKind.agentStateChange);
    expect(back.last.agentState, 'running');
  });
}
