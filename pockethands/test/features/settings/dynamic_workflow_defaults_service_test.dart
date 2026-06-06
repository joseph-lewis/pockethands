// Tests for the per-user Dynamic Workflow defaults + cost guardrail
// (Dynamic Workflows PRD §3.4, T-DW6).
//
// The verifiable contract here is the cost guardrail: a per-user `maxAgents`
// ceiling that NO request — Lane A (the LLM asking for more) or Lane B (a
// user-entered count) — may exceed. The arithmetic lives in
// [DynamicWorkflowDefaults.clampMaxAgents] / `.sanitized`; these tests pin it
// down, plus the tolerant settings parse and the JSON shape sent up.

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/manual_dynamic_workflow_action.dart';
import 'package:pockethands/features/settings/dynamic_workflow_defaults_service.dart';

void main() {
  group('DynamicWorkflowDefaults.clampMaxAgents (cost guardrail)', () {
    test('caps a request above the ceiling down to the ceiling', () {
      // T-DW6 verify: setting maxAgents=10 caps an "audit 200 files" request
      // to 10 workers — the LLM cannot exceed the ceiling by asking for more.
      final d = DynamicWorkflowDefaults.sanitized(maxMaxAgents: 10);
      expect(d.clampMaxAgents(200), 10);
      expect(d.clampMaxAgents(999), 10);
      // Lane B parity: the launch suggestion is bounded by the same ceiling.
      expect(suggestMaxAgents('audit 200 files', ceiling: d.maxMaxAgents), 10);
    });

    test('leaves a request at or below the ceiling untouched', () {
      final d = DynamicWorkflowDefaults.sanitized(maxMaxAgents: 50);
      expect(d.clampMaxAgents(8), 8);
      expect(d.clampMaxAgents(50), 50);
    });

    test('raises a sub-floor request to the minimum of 1', () {
      final d = DynamicWorkflowDefaults.sanitized(maxMaxAgents: 50);
      expect(d.clampMaxAgents(0), kDynamicWorkflowMinAgents);
      expect(d.clampMaxAgents(-5), kDynamicWorkflowMinAgents);
    });
  });

  group('DynamicWorkflowDefaults.sanitized', () {
    test('clamps the ceiling itself into [1, 110]', () {
      expect(DynamicWorkflowDefaults.sanitized(maxMaxAgents: 999).maxMaxAgents,
          kDynamicWorkflowMaxAgentsCeiling);
      expect(DynamicWorkflowDefaults.sanitized(maxMaxAgents: 0).maxMaxAgents,
          kDynamicWorkflowMinAgents);
    });

    test('never lets the default exceed the ceiling', () {
      final d = DynamicWorkflowDefaults.sanitized(
        defaultMaxAgents: 80,
        maxMaxAgents: 10,
      );
      expect(d.maxMaxAgents, 10);
      expect(d.defaultMaxAgents, 10);
    });

    test('bounds concurrency by the ceiling too', () {
      final d = DynamicWorkflowDefaults.sanitized(
        concurrency: 40,
        maxMaxAgents: 10,
      );
      expect(d.concurrency, 10);
    });

    test('trims model overrides', () {
      final d = DynamicWorkflowDefaults.sanitized(
        decomposerModel: '  claude-sonnet-4-6  ',
      );
      expect(d.decomposerModel, 'claude-sonnet-4-6');
    });

    test('default constructor matches the safe defaults', () {
      const d = DynamicWorkflowDefaults();
      expect(d.concurrency, kDynamicWorkflowDefaultConcurrency);
      expect(d.defaultMaxAgents, kDynamicWorkflowDefaultMaxAgents);
      expect(d.maxMaxAgents, kDynamicWorkflowMaxAgentsCeiling);
      expect(d.decomposerModel, '');
    });
  });

  group('DynamicWorkflowDefaults.toJson', () {
    test('omits empty model overrides, keeps the counts', () {
      final json = DynamicWorkflowDefaults.sanitized(
        workerModel: 'claude-haiku-4-5',
        concurrency: 8,
        defaultMaxAgents: 50,
        maxMaxAgents: 110,
      ).toJson();
      expect(json.containsKey('decomposer_model'), isFalse);
      expect(json.containsKey('synth_model'), isFalse);
      expect(json['worker_model'], 'claude-haiku-4-5');
      expect(json['concurrency'], 8);
      expect(json['default_max_agents'], 50);
      expect(json['max_max_agents'], 110);
    });
  });

  group('DynamicWorkflowDefaultsService.parseDefaults', () {
    test('reads the block under agent_settings.mcp_resources', () {
      final d = DynamicWorkflowDefaultsService.parseDefaults(<String, Object?>{
        'agent_settings': <String, Object?>{
          'mcp_resources': <String, Object?>{
            'claude-workflows': <String, Object?>{
              'defaults': <String, Object?>{
                'decomposer_model': 'claude-sonnet-4-6',
                'worker_model': 'claude-haiku-4-5',
                'concurrency': 12,
                'default_max_agents': 40,
                'max_max_agents': 60,
              },
            },
          },
        },
      });
      expect(d.decomposerModel, 'claude-sonnet-4-6');
      expect(d.workerModel, 'claude-haiku-4-5');
      expect(d.concurrency, 12);
      expect(d.defaultMaxAgents, 40);
      expect(d.maxMaxAgents, 60);
    });

    test('reads a flat top-level mcp_resources too', () {
      final d = DynamicWorkflowDefaultsService.parseDefaults(<String, Object?>{
        'mcp_resources': <String, Object?>{
          'claude-workflows': <String, Object?>{
            'defaults': <String, Object?>{'max_max_agents': 25},
          },
        },
      });
      expect(d.maxMaxAgents, 25);
    });

    test('clamps an out-of-band server value rather than trusting it', () {
      // A bad/hostile server value can never raise the effective ceiling.
      final d = DynamicWorkflowDefaultsService.parseDefaults(<String, Object?>{
        'mcp_resources': <String, Object?>{
          'claude-workflows': <String, Object?>{
            'defaults': <String, Object?>{'max_max_agents': 99999},
          },
        },
      });
      expect(d.maxMaxAgents, kDynamicWorkflowMaxAgentsCeiling);
    });

    test('coerces stringy numbers', () {
      final d = DynamicWorkflowDefaultsService.parseDefaults(<String, Object?>{
        'mcp_resources': <String, Object?>{
          'claude-workflows': <String, Object?>{
            'defaults': <String, Object?>{'max_max_agents': '15'},
          },
        },
      });
      expect(d.maxMaxAgents, 15);
    });

    test('falls back to safe defaults for a missing / garbled block', () {
      final safe = DynamicWorkflowDefaults.sanitized();
      expect(DynamicWorkflowDefaultsService.parseDefaults(null), safe);
      expect(DynamicWorkflowDefaultsService.parseDefaults('nope'), safe);
      expect(
        DynamicWorkflowDefaultsService.parseDefaults(<String, Object?>{
          'mcp_resources': <String, Object?>{'claude-workflows': 'oops'},
        }),
        safe,
      );
    });
  });
}
