// T43 — Unit tests for compactLocalSystemPrompt()
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/local_models/local_ask_agent.dart';
import 'package:pockethands/features/local_models/model_catalog.dart';

void main() {
  const project = 'TestProject';

  group('compactLocalSystemPrompt', () {
    test('full variant is non-empty and ≤ 300 chars', () {
      final prompt = compactLocalSystemPrompt(
        projectName: project,
        modelToolSupport: ModelToolSupport.full,
      );
      expect(prompt, isNotEmpty);
      expect(prompt.length, lessThanOrEqualTo(300),
          reason: 'full prompt must be ≤ 300 chars, got \${prompt.length}');
    });

    test('basic variant is non-empty and ≤ 300 chars', () {
      final prompt = compactLocalSystemPrompt(
        projectName: project,
        modelToolSupport: ModelToolSupport.basic,
      );
      expect(prompt, isNotEmpty);
      expect(prompt.length, lessThanOrEqualTo(300),
          reason: 'basic prompt must be ≤ 300 chars, got \${prompt.length}');
    });

    test('weak variant is non-empty and ≤ 150 chars', () {
      final prompt = compactLocalSystemPrompt(
        projectName: project,
        modelToolSupport: ModelToolSupport.weak,
      );
      expect(prompt, isNotEmpty);
      expect(prompt.length, lessThanOrEqualTo(150),
          reason: 'weak prompt must be ≤ 150 chars, got \${prompt.length}');
    });

    test('full variant mentions read_file and grep tools', () {
      final prompt = compactLocalSystemPrompt(
        projectName: project,
        modelToolSupport: ModelToolSupport.full,
      );
      expect(prompt, contains('read_file'),
          reason: 'full prompt should list read_file');
      expect(prompt, contains('grep'),
          reason: 'full prompt should list grep');
    });

    test('weak variant does not list individual tool names', () {
      final prompt = compactLocalSystemPrompt(
        projectName: project,
        modelToolSupport: ModelToolSupport.weak,
      );
      expect(prompt, isNot(contains('read_file')),
          reason: 'weak prompt should not list individual tools');
    });

    test('full and basic return the same prompt (shared case branch)', () {
      final full = compactLocalSystemPrompt(
        projectName: project,
        modelToolSupport: ModelToolSupport.full,
      );
      final basic = compactLocalSystemPrompt(
        projectName: project,
        modelToolSupport: ModelToolSupport.basic,
      );
      // Both fall into the same switch case in the implementation.
      expect(full, equals(basic));
    });

    test('weak differs from full', () {
      final full = compactLocalSystemPrompt(
        projectName: project,
        modelToolSupport: ModelToolSupport.full,
      );
      final weak = compactLocalSystemPrompt(
        projectName: project,
        modelToolSupport: ModelToolSupport.weak,
      );
      expect(full, isNot(equals(weak)));
    });

    test('prompt contains the projectName', () {
      final prompt = compactLocalSystemPrompt(
        projectName: project,
        modelToolSupport: ModelToolSupport.full,
      );
      expect(prompt, contains(project));
    });
  });
}
