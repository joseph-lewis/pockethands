// Widget tests for D2.2: per-conversation selected-model state + routing guard.
// Minimal tests verifying ModelPickerEntry lane discrimination.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/local_models/local_chat_providers.dart';
import 'package:pockethands/features/local_models/model_catalog.dart';
import 'package:pockethands/features/local_models/unified_model_picker.dart';

void main() {
  LocalModelInfo makeLocalModel({
    String id = 'llama3.2',
    String displayName = 'Llama 3.2',
  }) {
    return LocalModelInfo(
      id: id,
      displayName: displayName,
      company: 'Test',
      url: 'https://example.invalid/$id.gguf',
      sizeBytes: 2000000000,
      minRamMb: 4096,
      tools: ModelToolSupport.weak,
      tier: 'Tiny',
      sha256: 'test-sha',
      recommended: false,
    );
  }

  group('ModelPickerEntry type discrimination', () {
    test('local entry is identified as local', () {
      final model = makeLocalModel();
      final entry = ModelPickerEntry.local(model);
      expect(entry.isLocal, isTrue);
      expect(entry.kind, ProfileKind.local);
      expect(entry.id, equals(model.id));
      expect(entry.label, equals(model.displayName));
    });

    test('server entry is identified as server', () {
      const profile = LlmProfile(name: 'gpt-4o', model: 'gpt-4o');
      final entry = ModelPickerEntry.cloud(profile);
      expect(entry.kind, ProfileKind.server);
      expect(entry.isLocal, isFalse);
      expect(entry.id, equals(profile.name));
      expect(entry.label, equals(profile.name));
    });

    test('local entry with different model id', () {
      final model = makeLocalModel(id: 'qwen2.5', displayName: 'Qwen 2.5');
      final entry = ModelPickerEntry.local(model);
      expect(entry.isLocal, isTrue);
      expect(entry.id, equals('qwen2.5'));
      expect(entry.label, equals('Qwen 2.5'));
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
                  final model = ref.watch(selectedModelProfileProvider('test-chat'));
                  return Text(model?.kind == ProfileKind.local ? 'local' : 'server');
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
