// Tests for the project-settings model + service (GoCode Project Settings PRD
// §3 / §4.2 / T-Phase2).
//
// Three contracts under test:
//   1. FORGIVING PARSE — a missing / null / wrong-typed field falls back to the
//      §3 default rather than throwing, so an old app build (or a future server
//      that adds a key) never crashes the settings screen.
//   2. PARTIAL WRITES — PUT sends only the supplied diff (under `settings` /
//      `overrides`), so two editors touching different fields don't clobber
//      each other; the service surfaces Ok / Unauthorized / Error cleanly.
//   3. INHERIT-VS-OVERRIDE FLAGS — the effective envelope exposes which dotted
//      leaf paths are overridden at the repo scope (PRD §4.2), vs inherited.
//
// Strategy mirrors `notify_settings_test.dart`: install an [HttpClientAdapter]
// under a fresh [Dio] so the service's real `validateStatus` / JSON-decode /
// status branches all run (mocking at the adapter layer, not subclassing).

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/settings/notify/notify_settings.dart';
import 'package:pockethands/features/settings/project_settings/project_settings_model.dart';
import 'package:pockethands/features/settings/project_settings/project_settings_service.dart';

class _CapturingAdapter implements HttpClientAdapter {
  _CapturingAdapter(this.handler);

  final Future<ResponseBody> Function(RequestOptions options) handler;
  final List<RequestOptions> allOptions = <RequestOptions>[];
  final List<Object?> allBodies = <Object?>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<dynamic>? cancelFuture,
  ) async {
    allOptions.add(options);
    allBodies.add(options.data);
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object body, {int status = 200}) {
  return ResponseBody.fromBytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: const {
      Headers.contentTypeHeader: ['application/json'],
    },
  );
}

Dio _buildDio(_CapturingAdapter adapter) {
  final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 1)));
  dio.httpClientAdapter = adapter;
  return dio;
}

/// The captured request body may reach the adapter either already JSON-encoded
/// (a String) or still as the raw Map, depending on the dio transformer stage.
/// Normalise to a Map either way.
Map<String, dynamic> _decodeBody(Object? body) {
  if (body is String) return jsonDecode(body) as Map<String, dynamic>;
  if (body is Map) return Map<String, dynamic>.from(body);
  throw StateError('unexpected body type: ${body.runtimeType}');
}

const String _baseUrl = 'https://example.test';

void main() {
  // ----------------------------------------------------------------------
  // 1. Model — forgiving parse
  // ----------------------------------------------------------------------
  group('ProjectSettings.fromJson — forgiving parse', () {
    test('full §3 blob parses every field', () {
      final s = ProjectSettings.fromJson(<String, dynamic>{
        'version': 1,
        'llm': {
          'default_profile': 'gpt',
          'default_autopilot_profile': 'opus',
          'autopilot_oracle_profile': 'oracle',
          'autopilot_oracle_prime_profile': 'prime',
          'sentinel_review_profile': 'sent',
        },
        'git_publish': {
          'default_branch': 'dev',
          'mode': 'create_pr',
          'auto_on_finish': true,
          'allow_protected_branch': true,
        },
        'notify': {
          'auto_push': {'enabled': true, 'default_branch': 'main'},
        },
        'push': {
          'autopilot_finished': false,
          'autopilot_halted': false,
          'autopilot_question': false,
          'chat_reply': false,
          'quiet_hours': {
            'start': '22:00',
            'end': '06:30',
            'tz': 'Europe/London',
          },
        },
      });

      expect(s.version, 1);
      expect(s.llm.defaultProfile, 'gpt');
      expect(s.llm.defaultAutopilotProfile, 'opus');
      expect(s.llm.autopilotOracleProfile, 'oracle');
      expect(s.llm.autopilotOraclePrimeProfile, 'prime');
      expect(s.llm.sentinelReviewProfile, 'sent');
      expect(s.gitPublish.defaultBranch, 'dev');
      expect(s.gitPublish.mode, GitPublishMode.createPr);
      expect(s.gitPublish.autoOnFinish, true);
      expect(s.gitPublish.allowProtectedBranch, true);
      // notify is reused from notify_settings.dart (not forked).
      expect(s.notify.autoPush.enabled, true);
      expect(s.notify.autoPush.defaultBranch, 'main');
      expect(s.push.autopilotFinished, false);
      expect(s.push.chatReply, false);
      expect(s.push.quietHours, isNotNull);
      expect(s.push.quietHours!.start, '22:00');
      expect(s.push.quietHours!.tz, 'Europe/London');
    });

    test('empty object falls back to all §3.1 defaults', () {
      final s = ProjectSettings.fromJson(const <String, dynamic>{});
      expect(s.version, kProjectSettingsVersion);
      // All LLM overrides inherit (null).
      expect(s.llm.defaultProfile, isNull);
      expect(s.llm.defaultAutopilotProfile, isNull);
      expect(s.llm.sentinelReviewProfile, isNull);
      // git_publish default posture: Create-PR OFF, auto-publish OFF, guard OFF.
      expect(s.gitPublish.defaultBranch, isNull);
      expect(s.gitPublish.mode, GitPublishMode.mergePush);
      expect(s.gitPublish.autoOnFinish, false);
      expect(s.gitPublish.allowProtectedBranch, false);
      // push toggles all ON, no quiet hours.
      expect(s.push.autopilotFinished, true);
      expect(s.push.autopilotHalted, true);
      expect(s.push.autopilotQuestion, true);
      expect(s.push.chatReply, true);
      expect(s.push.quietHours, isNull);
      // notify defaults.
      expect(s.notify.autoPush.enabled, false);
    });

    test('defaults() matches the empty-blob parse', () {
      final d = ProjectSettings.defaults();
      expect(d.gitPublish.mode, GitPublishMode.mergePush);
      expect(d.gitPublish.autoOnFinish, false);
      expect(d.push.chatReply, true);
      expect(d.push.quietHours, isNull);
      expect(d.llm.defaultProfile, isNull);
    });

    test('non-Map input (null / list / string) → defaults, no throw', () {
      expect(ProjectSettings.fromJson(null).gitPublish.mode,
          GitPublishMode.mergePush);
      expect(ProjectSettings.fromJson(const <int>[1, 2]).version,
          kProjectSettingsVersion);
      expect(ProjectSettings.fromJson('garbage').push.chatReply, true);
    });

    test('wrong-typed fields fall back to defaults rather than throwing', () {
      final s = ProjectSettings.fromJson(<String, dynamic>{
        'version': 'not-an-int',
        'llm': 'not-a-map',
        'git_publish': {
          'mode': 'bogus-mode', // unknown enum → default merge_push
          'auto_on_finish': 'yes', // not a bool → default false
          'default_branch': 42, // not a string → null
        },
        'push': {
          'autopilot_finished': 'nope', // not a bool → default true
          'quiet_hours': 7, // not a map → null
        },
      });
      expect(s.version, kProjectSettingsVersion);
      expect(s.llm.defaultProfile, isNull);
      expect(s.gitPublish.mode, GitPublishMode.mergePush);
      expect(s.gitPublish.autoOnFinish, false);
      expect(s.gitPublish.defaultBranch, isNull);
      expect(s.push.autopilotFinished, true);
      expect(s.push.quietHours, isNull);
    });

    test('partial blob keeps supplied keys, defaults the rest', () {
      final s = ProjectSettings.fromJson(<String, dynamic>{
        'git_publish': {'mode': 'create_pr'},
      });
      expect(s.gitPublish.mode, GitPublishMode.createPr);
      expect(s.gitPublish.autoOnFinish, false); // untouched → default
      expect(s.gitPublish.allowProtectedBranch, false);
      expect(s.push.chatReply, true); // untouched section → default
      expect(s.llm.defaultProfile, isNull);
    });

    test('toJson round-trips back through fromJson identically', () {
      final original = ProjectSettings.fromJson(<String, dynamic>{
        'git_publish': {'default_branch': 'main', 'auto_on_finish': true},
        'push': {
          'chat_reply': false,
          'quiet_hours': {'start': '01:00', 'end': '02:00', 'tz': 'UTC'},
        },
        'llm': {'default_profile': 'p'},
        'notify': {
          'auto_push': {'enabled': true}
        },
      });
      final round = ProjectSettings.fromJson(original.toJson());
      expect(round.gitPublish.defaultBranch, 'main');
      expect(round.gitPublish.autoOnFinish, true);
      expect(round.push.chatReply, false);
      expect(round.push.quietHours!.start, '01:00');
      expect(round.push.quietHours!.tz, 'UTC');
      expect(round.llm.defaultProfile, 'p');
      expect(round.notify.autoPush.enabled, true);
    });

    test('copyWith with clear flags nulls out optional fields', () {
      final s = ProjectSettings.fromJson(<String, dynamic>{
        'git_publish': {'default_branch': 'dev'},
        'push': {
          'quiet_hours': {'start': '01:00', 'end': '02:00', 'tz': 'UTC'},
        },
      });
      final cleared = s.copyWith(
        gitPublish: s.gitPublish.copyWith(clearDefaultBranch: true),
        push: s.push.copyWith(clearQuietHours: true),
      );
      expect(cleared.gitPublish.defaultBranch, isNull);
      expect(cleared.push.quietHours, isNull);
    });
  });

  // ----------------------------------------------------------------------
  // 2. Envelope parse — inherit-vs-override flags
  // ----------------------------------------------------------------------
  group('EffectiveProjectSettings.fromJson — overridden flags', () {
    test('parses effective blob + overridden dotted paths', () {
      final e = EffectiveProjectSettings.fromJson(<String, dynamic>{
        'settings': {
          'git_publish': {'mode': 'create_pr', 'default_branch': 'dev'},
        },
        'overridden': [
          'git_publish.mode',
          'git_publish.default_branch',
          'notify.auto_push.enabled',
        ],
        'repo_key': 'github.com/acme/app',
        'updated_at': '2026-06-03T01:00:00Z',
        'updated_by': 'cli:MacBook',
      });
      expect(e.settings.gitPublish.mode, GitPublishMode.createPr);
      expect(e.repoKey, 'github.com/acme/app');
      expect(e.updatedBy, 'cli:MacBook');
      // inherit-vs-override flags.
      expect(e.isOverridden('git_publish.mode'), true);
      expect(e.isOverridden('git_publish.default_branch'), true);
      expect(e.isOverridden('notify.auto_push.enabled'), true);
      expect(e.isOverridden('git_publish.auto_on_finish'), false); // inherited
      expect(e.isOverridden('push.chat_reply'), false); // inherited
    });

    test('missing/garbage overridden field → empty set, nothing overridden', () {
      final e = EffectiveProjectSettings.fromJson(<String, dynamic>{
        'settings': const <String, dynamic>{},
        'overridden': 'not-a-list',
      });
      expect(e.overridden, isEmpty);
      expect(e.isOverridden('git_publish.mode'), false);
      expect(e.settings.gitPublish.mode, GitPublishMode.mergePush);
    });

    test('global envelope parses settings + metadata', () {
      final g = GlobalProjectSettings.fromJson(<String, dynamic>{
        'settings': {
          'git_publish': {'mode': 'create_pr'},
        },
        'updated_at': '2026-06-03T02:00:00Z',
        'updated_by': 'app',
      });
      expect(g.settings.gitPublish.mode, GitPublishMode.createPr);
      expect(g.updatedBy, 'app');
      expect(g.updatedAt, isNotNull);
    });

    test('override row parses raw overrides map', () {
      final o = ProjectSettingsOverride.fromJson(<String, dynamic>{
        'repo_key': 'github.com/acme/app',
        'repo_label': 'acme/app',
        'overrides': {
          'git_publish': {'mode': 'create_pr'},
        },
        'updated_by': 'app',
      });
      expect(o.repoKey, 'github.com/acme/app');
      expect(o.repoLabel, 'acme/app');
      expect((o.overrides['git_publish'] as Map)['mode'], 'create_pr');
    });
  });

  // ----------------------------------------------------------------------
  // 3. Service — reads, partial writes, status branches
  // ----------------------------------------------------------------------
  group('ProjectSettingsService.getEffectiveSettings', () {
    test('passes repo_key and parses the effective envelope', () async {
      final adapter = _CapturingAdapter((options) async => _json({
            'settings': {
              'git_publish': {'mode': 'create_pr'}
            },
            'overridden': ['git_publish.mode'],
            'repo_key': 'k',
          }));
      final service = ProjectSettingsService(dio: _buildDio(adapter));

      final res = await service.getEffectiveSettings(
        baseUrl: _baseUrl,
        repoKey: 'k',
      );

      expect(res, isA<EffectiveSettingsLoadOk>());
      final ok = res as EffectiveSettingsLoadOk;
      expect(ok.result.settings.gitPublish.mode, GitPublishMode.createPr);
      expect(ok.result.isOverridden('git_publish.mode'), true);
      // The repo_key reached the wire as a query param.
      expect(adapter.allOptions.single.uri.queryParameters['repo_key'], 'k');
      expect(adapter.allOptions.single.uri.path,
          endsWith('/api/v1/project-settings'));
    });

    test('401 → Unauthorized', () async {
      final adapter = _CapturingAdapter(
        (options) async => _json({'detail': 'nope'}, status: 401),
      );
      final service = ProjectSettingsService(dio: _buildDio(adapter));
      final res = await service.getEffectiveSettings(baseUrl: _baseUrl);
      expect(res, isA<EffectiveSettingsLoadUnauthorized>());
    });

    test('500 → Error surfaces server detail', () async {
      final adapter = _CapturingAdapter(
        (options) async => _json({'detail': 'boom'}, status: 500),
      );
      final service = ProjectSettingsService(dio: _buildDio(adapter));
      final res = await service.getEffectiveSettings(baseUrl: _baseUrl);
      expect(res, isA<EffectiveSettingsLoadError>());
      expect((res as EffectiveSettingsLoadError).message, 'boom');
    });
  });

  group('ProjectSettingsService — partial writes', () {
    test('updateGlobalSettings sends only the supplied diff under settings',
        () async {
      final adapter = _CapturingAdapter((options) async => _json({
            'settings': {
              'git_publish': {'mode': 'create_pr'}
            },
            'updated_by': 'app',
          }));
      final service = ProjectSettingsService(dio: _buildDio(adapter));

      final res = await service.updateGlobalSettings(
        baseUrl: _baseUrl,
        diff: <String, dynamic>{
          'git_publish': {'mode': 'create_pr'},
        },
      );

      expect(res, isA<GlobalSettingsLoadOk>());
      final sent = _decodeBody(adapter.allBodies.single);
      // PARTIAL: only the touched key travels, wrapped under `settings`.
      expect(sent['settings'], {
        'git_publish': {'mode': 'create_pr'},
      });
      expect(sent['updated_by'], 'app');
      expect(adapter.allOptions.single.method, 'PUT');
      expect(adapter.allOptions.single.uri.path,
          endsWith('/api/v1/project-settings/global'));
    });

    test('putProjectOverride sends only the diff under overrides + repo_label',
        () async {
      final adapter = _CapturingAdapter((options) async => _json({
            'repo_key': 'k',
            'repo_label': 'acme/app',
            'overrides': {
              'git_publish': {'auto_on_finish': true}
            },
          }));
      final service = ProjectSettingsService(dio: _buildDio(adapter));

      final res = await service.putProjectOverride(
        baseUrl: _baseUrl,
        repoKey: 'k',
        overrides: <String, dynamic>{
          'git_publish': {'auto_on_finish': true},
        },
        repoLabel: 'acme/app',
      );

      expect(res, isA<ProjectSettingsOverrideWriteOk>());
      final ok = res as ProjectSettingsOverrideWriteOk;
      expect(ok.override.repoLabel, 'acme/app');
      final sent = _decodeBody(adapter.allBodies.single);
      expect(sent['overrides'], {
        'git_publish': {'auto_on_finish': true},
      });
      expect(sent['repo_label'], 'acme/app');
      expect(adapter.allOptions.single.uri.path,
          endsWith('/api/v1/project-settings/projects/k'));
    });

    test('putProjectOverride with empty repoKey fails fast (no request)',
        () async {
      final adapter = _CapturingAdapter((options) async => _json({}));
      final service = ProjectSettingsService(dio: _buildDio(adapter));
      final res = await service.putProjectOverride(
        baseUrl: _baseUrl,
        repoKey: '',
        overrides: const <String, dynamic>{},
      );
      expect(res, isA<ProjectSettingsOverrideWriteError>());
      expect(adapter.allOptions, isEmpty);
    });

    test('422 from a bad-enum write surfaces the server detail', () async {
      final adapter = _CapturingAdapter(
        (options) async => _json(
          {'detail': 'git_publish.mode must be one of ...'},
          status: 422,
        ),
      );
      final service = ProjectSettingsService(dio: _buildDio(adapter));
      final res = await service.updateGlobalSettings(
        baseUrl: _baseUrl,
        diff: <String, dynamic>{
          'git_publish': {'mode': 'bad'},
        },
      );
      expect(res, isA<GlobalSettingsLoadError>());
      expect((res as GlobalSettingsLoadError).message, contains('must be one'));
    });
  });

  group('ProjectSettingsService — list + delete', () {
    test('listProjectOverrides accepts a bare array', () async {
      final adapter = _CapturingAdapter((options) async => _json([
            {
              'repo_key': 'a',
              'repo_label': 'x/a',
              'overrides': {
                'git_publish': {'mode': 'create_pr'}
              },
            },
            {'repo_key': 'b', 'repo_label': 'x/b', 'overrides': {}},
          ]));
      final service = ProjectSettingsService(dio: _buildDio(adapter));
      final res = await service.listProjectOverrides(baseUrl: _baseUrl);
      expect(res, isA<ProjectSettingsOverridesLoadOk>());
      final ok = res as ProjectSettingsOverridesLoadOk;
      expect(ok.overrides.length, 2);
      expect(ok.overrides.first.repoKey, 'a');
    });

    test('listProjectOverrides accepts a {projects:[...]} envelope', () async {
      final adapter = _CapturingAdapter((options) async => _json({
            'projects': [
              {'repo_key': 'a', 'repo_label': 'x/a', 'overrides': {}},
            ],
          }));
      final service = ProjectSettingsService(dio: _buildDio(adapter));
      final res = await service.listProjectOverrides(baseUrl: _baseUrl);
      expect(res, isA<ProjectSettingsOverridesLoadOk>());
      expect((res as ProjectSettingsOverridesLoadOk).overrides.single.repoKey,
          'a');
    });

    test('deleteProjectOverride treats 404 as success (idempotent revert)',
        () async {
      final adapter = _CapturingAdapter(
        (options) async => _json({'detail': 'not found'}, status: 404),
      );
      final service = ProjectSettingsService(dio: _buildDio(adapter));
      final res = await service.deleteProjectOverride(
        baseUrl: _baseUrl,
        repoKey: 'k',
      );
      expect(res, isA<ProjectSettingsOverrideDeleteOk>());
    });

    test('deleteProjectOverride 200 → Ok', () async {
      final adapter =
          _CapturingAdapter((options) async => _json({'ok': true}));
      final service = ProjectSettingsService(dio: _buildDio(adapter));
      final res = await service.deleteProjectOverride(
        baseUrl: _baseUrl,
        repoKey: 'k',
      );
      expect(res, isA<ProjectSettingsOverrideDeleteOk>());
    });
  });

  // A guard so the `NotifySettings` reuse import is exercised directly: the
  // project blob's notify slot is the SAME type the Notify feature owns.
  test('notify sub-object is the reused NotifySettings type (not forked)', () {
    final s = ProjectSettings.fromJson(<String, dynamic>{
      'notify': {
        'auto_push': {'enabled': true},
      },
    });
    expect(s.notify, isA<NotifySettings>());
    expect(s.notify.autoPush.enabled, true);
  });
}
