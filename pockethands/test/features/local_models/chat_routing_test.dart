// Offline-Ask T-L5 — routing decision + profile-kind (de)serialization +
// dispose-server-session-on-switch-to-local. Pure-Dart core, no engine.
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/local_models/chat_routing.dart';

/// Records dispose calls so we can assert the routing side-effect.
class _RecordingDisposer implements ServerSessionDisposer {
  final List<String> disposed = [];
  @override
  Future<void> disposeServerSession(String conversationId) async {
    disposed.add(conversationId);
  }
}

LlmProfile _server({String name = 'opus'}) =>
    LlmProfile(name: name, model: 'openai/cp/claude-opus-4-7');

LlmProfile _local({String name = 'gemma', String id = 'gemma-4-e2b'}) =>
    LlmProfile(name: name, kind: ProfileKind.local, localModelId: id);

void main() {
  group('ProfileKind (de)serialization', () {
    test('server profile from API has no kind field and defaults to server',
        () {
      final p = LlmProfile.fromJson({
        'name': 'opus',
        'model': 'm',
        'api_key_set': true,
      })!;
      expect(p.kind, ProfileKind.server);
      expect(p.localModelId, isNull);
      // toJson must NOT introduce a kind field for server profiles — the
      // server flow's serialized shape stays exactly as before.
      expect(p.toJson().containsKey('kind'), isFalse);
    });

    test('local profile round-trips kind + localModelId through toJson', () {
      final p = _local();
      final round = LlmProfile.fromJson(p.toJson())!;
      expect(round.kind, ProfileKind.local);
      expect(round.localModelId, 'gemma-4-e2b');
      expect(round, equals(p), reason: 'kind + localModelId are in ==');
    });

    test('fromWire maps unknown/null to server, "local" to local', () {
      expect(ProfileKind.fromWire(null), ProfileKind.server);
      expect(ProfileKind.fromWire('bogus'), ProfileKind.server);
      expect(ProfileKind.fromWire('server'), ProfileKind.server);
      expect(ProfileKind.fromWire('local'), ProfileKind.local);
    });

    test('equality distinguishes server vs local of the same name', () {
      expect(_server(name: 'x') == _local(name: 'x'), isFalse);
    });
  });

  group('resolveChatLane', () {
    test('feature OFF → always server, even for a local profile', () {
      expect(resolveChatLane(_local(), localModelEnabled: false),
          ChatLane.server);
    });

    test('null profile → server', () {
      expect(resolveChatLane(null, localModelEnabled: true), ChatLane.server);
    });

    test('server profile with feature ON → server', () {
      expect(resolveChatLane(_server(), localModelEnabled: true),
          ChatLane.server);
    });

    test('local profile with feature ON → local', () {
      expect(resolveChatLane(_local(), localModelEnabled: true),
          ChatLane.local);
    });
  });

  group('applyProfileSelection', () {
    test('selecting a LOCAL model disposes the server session boot', () async {
      final disposer = _RecordingDisposer();
      final lane = await applyProfileSelection(
        conversationId: 'conv-1',
        profile: _local(),
        localModelEnabled: true,
        disposer: disposer,
      );
      expect(lane, ChatLane.local);
      expect(disposer.disposed, ['conv-1']);
    });

    test('selecting a SERVER model never disposes anything', () async {
      final disposer = _RecordingDisposer();
      final lane = await applyProfileSelection(
        conversationId: 'conv-2',
        profile: _server(),
        localModelEnabled: true,
        disposer: disposer,
      );
      expect(lane, ChatLane.server);
      expect(disposer.disposed, isEmpty);
    });

    test('feature OFF: a local profile still routes server, no disposal',
        () async {
      final disposer = _RecordingDisposer();
      final lane = await applyProfileSelection(
        conversationId: 'conv-3',
        profile: _local(),
        localModelEnabled: false,
        disposer: disposer,
      );
      expect(lane, ChatLane.server);
      expect(disposer.disposed, isEmpty);
    });
  });
}
