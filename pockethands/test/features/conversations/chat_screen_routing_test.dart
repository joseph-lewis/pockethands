// Widget tests for D2.2: per-conversation selected-model state + routing guard.
// Minimal tests verifying UnifiedModelEntry type discrimination.
// Full GoRouter+AccountStore harness deferred (see tracker FOLLOW-UP).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/local_models/local_llm_model.dart';
import 'package:pockethands/features/model_picker/unified_model_picker.dart';
import 'package:pockethands/features/conversations/providers/model_selection_provider.dart';

void main() {
  LocalLlmModel _makeLocalModel({String id = 'llama3.2', String displayName = 'Llama 3.2'}) {
    return LocalLlmModel(
      id: id,
      displayName: displayName,
      sizeBytes: 2000000000,
      status: LocalModelStatus.ready,
      ggufPath: '/models/\$id.gguf',
    );
  }

  group('UnifiedModelEntry type discrimination', () {
    test('local entry is identified as local', () {
      final model = _makeLocalModel();
      final entry = UnifiedModelEntry.local(model);
      expect(entry.isLocal, isTrue);
      expect(entry.localModel, equals(model));
      expect(entry.serverProfile, isNull);
      expect(entry.isServer, isFalse);
    });

    test('server entry is identified as server', () {
      const profileName = 'gpt-4o';
      final entry = UnifiedModelEntry.server(profileName);
      expect(entry.isServer, isTrue);
      expect(entry.serverProfile, equals(profileName));
      expect(entry.isLocal, isFalse);
      expect(entry.localModel, isNull);
    });

    test('local entry with different model id', () {
      final model = _makeLocalModel(id: 'qwen2.5', displayName: 'Qwen 2.5');
      final entry = UnifiedModelEntry.local(model);
      expect(entry.isLocal, isTrue);
      expect(entry.localModel?.id, equals('qwen2.5'));
      expect(entry.localModel?.displayName, equals('Qwen 2.5'));
    });
  });

  group('selectedModelProfileProvider default state', () {
    testWidgets('provider default is null (server lane)', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  final model = ref.watch(selectedModelProfileProvider);
                  return Text(model?.isLocal == true ? 'local' : 'server');
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('server'), findsOneWidget);
    });
  });
}
