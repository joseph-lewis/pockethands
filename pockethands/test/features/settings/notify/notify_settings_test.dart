// Tests for the Notify settings model + service (GOCODE_NOTIFY_ENHANCEMENT
// PRD §3.3 / §3.4 / T-A1).
//
// Two contracts under test:
//   1. FORGIVING PARSE — a missing / null / wrong-typed field falls back to the
//      §3.4 default rather than throwing, so an old app build (or a future
//      server that adds a key) never crashes the settings screen.
//   2. PARTIAL WRITES — PUT sends only the supplied diff (under `settings` /
//      `overrides`), so two editors touching different fields don't clobber
//      each other; the service surfaces Ok / Unauthorized / Error cleanly.
//
// Strategy mirrors `settings_service_test.dart`: install an [HttpClientAdapter]
// under a fresh [Dio] so the service's real `validateStatus` / JSON-decode /
// status branches all run (mocking at the adapter layer, not subclassing).

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/settings/notify/notify_settings.dart';
import 'package:pockethands/features/settings/notify/notify_settings_service.dart';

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

const String _baseUrl = 'https://example.test';

void main() {
  // ----------------------------------------------------------------------
  // 1. Model — forgiving parse
  // ----------------------------------------------------------------------
  group('NotifySettings.fromJson — forgiving parse', () {
    test('full §3.4 blob parses every field', () {
      final s = NotifySettings.fromJson(<String, dynamic>{
        'version': 1,
        'kinds': {
          'finished': false,
          'error': true,
          'awaiting_input': false,
          'loop_completed': false,
          'loop_halted': true,
        },
        'min_duration_seconds': 30,
        'quiet_hours': {
          'enabled': true,
          'start': '22:00',
          'end': '06:30',
          'tz': 'Europe/London',
        },
        'auto_push': {
          'enabled': true,
          'default_branch': 'dev',
          'allow_protected': true,
          'remote': 'upstream',
          'skip_git_hooks': true,
        },
        'commit_message': {
          'mode': 'ai',
          'command': 'claude -p',
          'max_diff_bytes': 12345,
        },
      });

      expect(s.version, 1);
      expect(s.kinds.finished, false);
      expect(s.kinds.error, true);
      expect(s.kinds.awaitingInput, false);
      expect(s.kinds.loopHalted, true);
      expect(s.minDurationSeconds, 30);
      expect(s.quietHours.enabled, true);
      expect(s.quietHours.start, '22:00');
      expect(s.quietHours.end, '06:30');
      expect(s.quietHours.tz, 'Europe/London');
      expect(s.autoPush.enabled, true);
      expect(s.autoPush.defaultBranch, 'dev');
      expect(s.autoPush.allowProtected, true);
      expect(s.autoPush.remote, 'upstream');
      expect(s.autoPush.skipGitHooks, true);
      expect(s.commitMessage.mode, CommitMessageMode.ai);
      expect(s.commitMessage.command, 'claude -p');
      expect(s.commitMessage.maxDiffBytes, 12345);
    });

    test('empty object falls back to all §3.4 defaults', () {
      final s = NotifySettings.fromJson(const <String, dynamic>{});
      final d = NotifySettings.defaults();
      expect(s.version, kNotifySettingsVersion);
      expect(s.kinds.finished, true);
      expect(s.kinds.error, true);
      expect(s.kinds.awaitingInput, true);
      expect(s.kinds.loopCompleted, true);
      expect(s.kinds.loopHalted, true);
      expect(s.minDurationSeconds, 0);
      expect(s.quietHours.enabled, false);
      expect(s.quietHours.start, '23:00');
      expect(s.quietHours.end, '07:00');
      expect(s.autoPush.enabled, false); // OFF by default (D4)
      expect(s.autoPush.defaultBranch, isNull);
      expect(s.autoPush.allowProtected, false); // branch guard ON
      expect(s.autoPush.remote, 'origin');
      expect(s.commitMessage.mode, CommitMessageMode.auto);
      expect(s.commitMessage.maxDiffBytes, d.commitMessage.maxDiffBytes);
    });

    test('non-Map input (null / list / string) → defaults, no throw', () {
      expect(NotifySettings.fromJson(null).autoPush.enabled, false);
      expect(NotifySettings.fromJson(const <int>[1, 2]).version,
          kNotifySettingsVersion);
      expect(NotifySettings.fromJson('garbage').kinds.finished, true);
    });

    test('wrong-typed fields fall back to defaults rather than throwing', () {
      final s = NotifySettings.fromJson(<String, dynamic>{
        'version': 'not-an-int',
        'kinds': 'not-a-map',
        'min_duration_seconds': '45', // string-encoded int is coerced
        'quiet_hours': 7,
        'auto_push': {
          'enabled': 'yes', // not a real bool → default false
          'default_branch': 42, // not a string → null
        },
        'commit_message': {'mode': 'bogus-mode'},
      });
      expect(s.version, kNotifySettingsVersion);
      expect(s.kinds.finished, true);
      expect(s.minDurationSeconds, 45);
      expect(s.quietHours.enabled, false);
      expect(s.autoPush.enabled, false);
      expect(s.autoPush.defaultBranch, isNull);
      expect(s.commitMessage.mode, CommitMessageMode.auto);
    });

    test('partial blob keeps supplied keys, defaults the rest', () {
      final s = NotifySettings.fromJson(<String, dynamic>{
        'auto_push': {'enabled': true},
      });
      expect(s.autoPush.enabled, true);
      expect(s.autoPush.remote, 'origin'); // untouched → default
      expect(s.kinds.finished, true);
      expect(s.minDurationSeconds, 0);
    });

    test('toJson round-trips back through fromJson identically', () {
      final original = NotifySettings.fromJson(<String, dynamic>{
        'min_duration_seconds': 60,
        'auto_push': {'enabled': true, 'default_branch': 'main'},
        'commit_message': {'mode': 'deterministic'},
      });
      final round = NotifySettings.fromJson(original.toJson());
      expect(round.minDurationSeconds, 60);
      expect(round.autoPush.enabled, true);
      expect(round.autoPush.defaultBranch, 'main');
      expect(round.commitMessage.mode, CommitMessageMode.deterministic);
    });

    test('desktop settings: ON by default, parses + round-trips', () {
      // Absent key → defaults ON (GOCODE_NOTIFY_DESKTOP PRD §3).
      final d = NotifySettings.fromJson(<String, dynamic>{}).desktop;
      expect(d.enabled, true);
      expect(d.sound, true);
      // Explicit values parse and round-trip through toJson/fromJson.
      final parsed = NotifySettings.fromJson(<String, dynamic>{
        'desktop': {'enabled': false, 'sound': false},
      });
      expect(parsed.desktop.enabled, false);
      expect(parsed.desktop.sound, false);
      final round = NotifySettings.fromJson(parsed.toJson());
      expect(round.desktop.enabled, false);
      expect(round.desktop.sound, false);
      // toJson emits the desktop block.
      expect(parsed.toJson()['desktop'],
          <String, dynamic>{'enabled': false, 'sound': false});
    });
  });

  group('NotifySettingsResult / NotifyProjectOverride / NotifyKey parse', () {
    test('result envelope parses settings + updated metadata', () {
      final r = NotifySettingsResult.fromJson(<String, dynamic>{
        'settings': {'auto_push': {'enabled': true}},
        'updated_at': '2026-06-03T01:00:00Z',
        'updated_by': 'cli:MacBook',
      });
      expect(r.settings.autoPush.enabled, true);
      expect(r.updatedBy, 'cli:MacBook');
      expect(r.updatedAt, isNotNull);
    });

    test('result envelope with no metadata still parses defaults', () {
      final r = NotifySettingsResult.fromJson(const <String, dynamic>{});
      expect(r.settings.autoPush.enabled, false);
      expect(r.updatedBy, '');
      expect(r.updatedAt, isNull);
    });

    test('project override exposes auto_push enabled/branch convenience getters',
        () {
      final o = NotifyProjectOverride.fromJson(<String, dynamic>{
        'repo_key': 'abc123',
        'repo_label': 'owner/repo',
        'overrides': {
          'auto_push': {'enabled': true, 'default_branch': 'dev'},
        },
      });
      expect(o.repoKey, 'abc123');
      expect(o.repoLabel, 'owner/repo');
      expect(o.autoPushEnabled, true);
      expect(o.branch, 'dev');
    });

    test('project override with untouched auto_push keys → null getters', () {
      final o = NotifyProjectOverride.fromJson(<String, dynamic>{
        'repo_key': 'k',
        'repo_label': 'l',
        'overrides': {'min_duration_seconds': 30},
      });
      expect(o.autoPushEnabled, isNull); // doesn't override enabled
      expect(o.branch, isNull);
    });

    test('NotifyKey parse is forgiving about missing fields', () {
      final k = NotifyKey.fromJson(<String, dynamic>{'id': 'k1'});
      expect(k.id, 'k1');
      expect(k.label, 'Connected device');
      expect(k.createdAt, isNull);
    });
  });

  // ----------------------------------------------------------------------
  // 2. Service — GET / PUT / projects / rename
  // ----------------------------------------------------------------------
  group('NotifySettingsService.getSettings', () {
    test('GETs the merged blob and passes repo_key/repo_label as query', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object?>{
          'settings': {'auto_push': {'enabled': true}},
          'updated_by': 'app',
        }),
      );
      final svc = NotifySettingsService(dio: _buildDio(adapter));

      final r = await svc.getSettings(
        baseUrl: _baseUrl,
        repoKey: 'abc123',
        repoLabel: 'owner/repo',
      );

      expect(r, isA<NotifySettingsLoadOk>());
      final ok = r as NotifySettingsLoadOk;
      expect(ok.result.settings.autoPush.enabled, true);
      final opts = adapter.allOptions.single;
      expect(opts.method, 'GET');
      expect(opts.uri.path, '/api/v1/notify/settings');
      expect(opts.uri.queryParameters['repo_key'], 'abc123');
      expect(opts.uri.queryParameters['repo_label'], 'owner/repo');
    });

    test('omits repo query params when not supplied', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object?>{'settings': {}}),
      );
      final svc = NotifySettingsService(dio: _buildDio(adapter));

      await svc.getSettings(baseUrl: _baseUrl);
      expect(adapter.allOptions.single.uri.queryParameters.containsKey('repo_key'),
          false);
    });

    test('401 → Unauthorized', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(const {'detail': 'nope'}, status: 401),
      );
      final svc = NotifySettingsService(dio: _buildDio(adapter));
      final r = await svc.getSettings(baseUrl: _baseUrl);
      expect(r, isA<NotifySettingsLoadUnauthorized>());
    });

    test('5xx surfaces the server detail message', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(const {'detail': 'boom'}, status: 500),
      );
      final svc = NotifySettingsService(dio: _buildDio(adapter));
      final r = await svc.getSettings(baseUrl: _baseUrl);
      expect(r, isA<NotifySettingsLoadError>());
      expect((r as NotifySettingsLoadError).message, 'boom');
    });

    test('unconfigured base URL fails before touching the wire', () async {
      final adapter = _CapturingAdapter((opts) async => _json(const {}));
      final svc = NotifySettingsService(dio: _buildDio(adapter));
      final r = await svc.getSettings(baseUrl: '   ');
      expect(r, isA<NotifySettingsLoadError>());
      expect(adapter.allOptions, isEmpty);
    });
  });

  group('NotifySettingsService.updateSettings — PARTIAL writes', () {
    test('PUTs only the supplied diff under `settings`, with updated_by',
        () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object?>{
          'settings': {'auto_push': {'enabled': true}},
          'updated_by': 'app',
        }),
      );
      final svc = NotifySettingsService(dio: _buildDio(adapter));

      final r = await svc.updateSettings(
        baseUrl: _baseUrl,
        diff: <String, dynamic>{
          'auto_push': {'enabled': true},
        },
      );

      expect(r, isA<NotifySettingsLoadOk>());
      final opts = adapter.allOptions.single;
      expect(opts.method, 'PUT');
      expect(opts.uri.path, '/api/v1/notify/settings');
      final body = adapter.allBodies.single as Map;
      // Only the diff is sent — NOT the whole blob (no clobbering).
      expect(body['settings'], <String, dynamic>{
        'auto_push': {'enabled': true},
      });
      expect(body['updated_by'], 'app');
    });

    test('422 (bad enum / unknown key) surfaces as Error', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(const {'detail': 'unknown key: foo'}, status: 422),
      );
      final svc = NotifySettingsService(dio: _buildDio(adapter));
      final r = await svc.updateSettings(
        baseUrl: _baseUrl,
        diff: const {'foo': 1},
      );
      expect(r, isA<NotifySettingsLoadError>());
      expect((r as NotifySettingsLoadError).message, 'unknown key: foo');
    });
  });

  group('NotifySettingsService — project overrides', () {
    test('listProjectOverrides parses a bare array', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<Object>[
          {
            'repo_key': 'k1',
            'repo_label': 'owner/one',
            'overrides': {'auto_push': {'enabled': true}},
          },
          {'repo_key': 'k2', 'repo_label': 'owner/two', 'overrides': {}},
        ]),
      );
      final svc = NotifySettingsService(dio: _buildDio(adapter));
      final r = await svc.listProjectOverrides(baseUrl: _baseUrl);
      expect(r, isA<ProjectOverridesLoadOk>());
      final list = (r as ProjectOverridesLoadOk).overrides;
      expect(list, hasLength(2));
      expect(list.first.repoKey, 'k1');
      expect(list.first.autoPushEnabled, true);
    });

    test('listProjectOverrides also accepts a {projects:[...]} envelope',
        () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object?>{
          'projects': [
            {'repo_key': 'k', 'repo_label': 'l', 'overrides': {}},
          ],
        }),
      );
      final svc = NotifySettingsService(dio: _buildDio(adapter));
      final r = await svc.listProjectOverrides(baseUrl: _baseUrl);
      expect((r as ProjectOverridesLoadOk).overrides, hasLength(1));
    });

    test('putProjectOverride PUTs partial overrides to the repo_key path',
        () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object?>{
          'repo_key': 'abc',
          'repo_label': 'owner/repo',
          'overrides': {'auto_push': {'enabled': true}},
        }),
      );
      final svc = NotifySettingsService(dio: _buildDio(adapter));
      final r = await svc.putProjectOverride(
        baseUrl: _baseUrl,
        repoKey: 'abc',
        repoLabel: 'owner/repo',
        overrides: <String, dynamic>{
          'auto_push': {'enabled': true},
        },
      );
      expect(r, isA<ProjectOverrideWriteOk>());
      final opts = adapter.allOptions.single;
      expect(opts.method, 'PUT');
      expect(opts.uri.path, '/api/v1/notify/settings/projects/abc');
      final body = adapter.allBodies.single as Map;
      expect(body['overrides'], {'auto_push': {'enabled': true}});
      expect(body['repo_label'], 'owner/repo');
    });

    test('putProjectOverride rejects an empty repo key before the wire',
        () async {
      final adapter = _CapturingAdapter((opts) async => _json(const {}));
      final svc = NotifySettingsService(dio: _buildDio(adapter));
      final r = await svc.putProjectOverride(
        baseUrl: _baseUrl,
        repoKey: '',
        overrides: const {},
      );
      expect(r, isA<ProjectOverrideWriteError>());
      expect(adapter.allOptions, isEmpty);
    });

    test('deleteProjectOverride treats 404 as success (revert idempotent)',
        () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(const {'detail': 'override not found'}, status: 404),
      );
      final svc = NotifySettingsService(dio: _buildDio(adapter));
      final r = await svc.deleteProjectOverride(baseUrl: _baseUrl, repoKey: 'x');
      expect(r, isA<ProjectOverrideDeleteOk>());
      expect(adapter.allOptions.single.method, 'DELETE');
    });
  });

  group('NotifySettingsService.renameKey', () {
    test('PATCHes the trimmed label and parses the returned KeyInfo', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(<String, Object?>{
          'id': 'k1',
          'label': 'My MacBook',
          'created_at': '2026-06-01T00:00:00Z',
        }),
      );
      final svc = NotifySettingsService(dio: _buildDio(adapter));
      final r = await svc.renameKey(
        baseUrl: _baseUrl,
        id: 'k1',
        label: '  My MacBook  ',
      );
      expect(r, isA<RenameKeyOk>());
      expect((r as RenameKeyOk).key.label, 'My MacBook');
      final opts = adapter.allOptions.single;
      expect(opts.method, 'PATCH');
      expect(opts.uri.path, '/api/v1/notify/keys/k1');
      expect((adapter.allBodies.single as Map)['label'], 'My MacBook');
    });

    test('empty label is rejected before the wire', () async {
      final adapter = _CapturingAdapter((opts) async => _json(const {}));
      final svc = NotifySettingsService(dio: _buildDio(adapter));
      final r = await svc.renameKey(baseUrl: _baseUrl, id: 'k1', label: '   ');
      expect(r, isA<RenameKeyError>());
      expect(adapter.allOptions, isEmpty);
    });

    test("404 → NotFound (another user's key is invisible)", () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(const {'detail': 'not found'}, status: 404),
      );
      final svc = NotifySettingsService(dio: _buildDio(adapter));
      final r = await svc.renameKey(baseUrl: _baseUrl, id: 'k9', label: 'x');
      expect(r, isA<RenameKeyNotFound>());
    });

    test('401 → Unauthorized', () async {
      final adapter = _CapturingAdapter(
        (opts) async => _json(const {'detail': 'nope'}, status: 401),
      );
      final svc = NotifySettingsService(dio: _buildDio(adapter));
      final r = await svc.renameKey(baseUrl: _baseUrl, id: 'k9', label: 'x');
      expect(r, isA<RenameKeyUnauthorized>());
    });
  });
}
