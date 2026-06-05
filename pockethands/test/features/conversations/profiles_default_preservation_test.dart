// Free Cloud Models BYO-key PRD — Definition-of-Done invariant:
//   "Saved defaults (active/Autopilot/Sentinel) are preserved."
//   (PRD §3 G6 / §6 guardrail 4 / §8 "Default-preservation test: adding a free
//    profile does not change an existing active/Autopilot/Sentinel selection.")
//
// The user's three "saved defaults" live behind THREE distinct server
// endpoints, all SEPARATE from the create-a-profile path:
//   • active profile          → POST /api/v1/settings/profiles/{name}/activate
//   • Autopilot default model  → field `default_ralph_runner_profile`
//   • Sentinel review model    → field `default_sentinel_review_profile`
//   • (Ralph oracle default)   → field `default_ralph_oracle_profile`
//     …the last three all written via POST /api/v1/settings.
//
// Adding a free provider profile (the BYO-key wizard, T-F3) goes through
// [ProfilesService.saveProfile] → POST /api/v1/settings/profiles/{name}. For
// the defaults to be preserved, that save MUST touch ONLY the profile-save
// endpoint — it must NEVER hit `/activate` (which would steal the active
// pointer) and NEVER hit the bare `/api/v1/settings` defaults document (which
// would clobber Autopilot/Sentinel/Oracle selections).
//
// This test pins that HTTP-surface invariant for EVERY provider in
// `kBuiltInProviders`, so a future provider template that "helpfully"
// auto-activated itself or wrote a default on save would fail here.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/settings/llm_profiles/llm_provider.dart';
import 'package:pockethands/features/settings/system_prompt/settings_service.dart';

// ─── Fake HTTP adapter: records the path of every outgoing request ──────

class _PathCaptureAdapter implements HttpClientAdapter {
  /// The `uri.path` of every request that went out, in order.
  final List<String> paths = <String>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    paths.add(options.uri.path);
    // Drain the body so dio doesn't hang on the stream.
    if (requestStream != null) {
      await for (final _ in requestStream) {}
    }
    return ResponseBody.fromBytes(
      utf8.encode(jsonEncode(const <String, Object>{})),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

const String _server = 'https://server.example.com';
const String _secret = 'sk-default-preservation-secret-0987654321';

// The endpoints that, if hit, would MUTATE a saved default.
const String _settingsDefaultsPath = '/api/v1/settings';
bool _isActivatePath(String path) => path.endsWith('/activate');
bool _isSettingsDefaultsPath(String path) => path == _settingsDefaultsPath;

ProfilesService _profilesServiceWith(_PathCaptureAdapter adapter) {
  final dio = Dio(BaseOptions(baseUrl: _server));
  dio.httpClientAdapter = adapter;
  return ProfilesService(dio: dio);
}

SettingsService _settingsServiceWith(_PathCaptureAdapter adapter) {
  final dio = Dio(BaseOptions(baseUrl: _server));
  dio.httpClientAdapter = adapter;
  return SettingsService(dio: dio);
}

void main() {
  group('Default-preservation: adding a profile never touches active / '
      'Autopilot / Sentinel defaults — for EVERY provider', () {
    for (final template in kBuiltInProviders) {
      test('${template.displayName}: saveProfile hits ONLY the profile-save '
          'endpoint (no /activate, no /api/v1/settings)', () async {
        final adapter = _PathCaptureAdapter();
        final service = _profilesServiceWith(adapter);

        final model = template.defaultModelId.isNotEmpty
            ? template.defaultModelId
            : 'some-model';
        final profileBaseUrl = template.defaultBaseUrl.isNotEmpty
            ? template.defaultBaseUrl
            : 'http://192.168.1.50:11434/v1';
        final name = template.provider.routeId;

        final result = await service.saveProfile(
          baseUrl: _server,
          name: name,
          model: model,
          profileBaseUrl: profileBaseUrl,
          apiKey: _secret,
        );
        expect(result, isA<SaveProfileOk>());

        // Exactly ONE request, and it is the profile-save POST.
        expect(adapter.paths, hasLength(1),
            reason: 'saving a profile must be a single POST — any extra '
                'request risks mutating a saved default');
        final path = adapter.paths.single;
        expect(path, '/api/v1/settings/profiles/${Uri.encodeComponent(name)}',
            reason: 'save must target the per-name profile endpoint');

        // The two mutation paths must NOT have been touched.
        expect(adapter.paths.where(_isActivatePath), isEmpty,
            reason: 'saving ${template.displayName} must NOT activate it — '
                'the active-profile pointer is a saved default and stays put');
        expect(adapter.paths.where(_isSettingsDefaultsPath), isEmpty,
            reason: 'saving ${template.displayName} must NOT POST '
                '/api/v1/settings — Autopilot/Sentinel/Oracle defaults stay put');
      });
    }
  });

  group('The mutation endpoints are genuinely distinct (positive controls)',
      () {
    test('activateProfile DOES hit /activate (so the guard above is real)',
        () async {
      final adapter = _PathCaptureAdapter();
      final service = _profilesServiceWith(adapter);

      await service.activateProfile(baseUrl: _server, name: 'groq');

      expect(adapter.paths.single, endsWith('/activate'));
      expect(_isActivatePath(adapter.paths.single), isTrue);
      // And it is NOT the same path saveProfile uses.
      expect(adapter.paths.single,
          isNot('/api/v1/settings/profiles/groq'));
    });

    test('updating the Autopilot default DOES hit /api/v1/settings', () async {
      final adapter = _PathCaptureAdapter();
      final service = _settingsServiceWith(adapter);

      await service.updateField(
        'default_ralph_runner_profile',
        'groq',
        baseUrl: _server,
      );

      expect(adapter.paths.single, _settingsDefaultsPath);
      expect(_isSettingsDefaultsPath(adapter.paths.single), isTrue);
    });

    test('updating the Sentinel default DOES hit /api/v1/settings', () async {
      final adapter = _PathCaptureAdapter();
      final service = _settingsServiceWith(adapter);

      await service.updateField(
        'default_sentinel_review_profile',
        'groq',
        baseUrl: _server,
      );

      expect(adapter.paths.single, _settingsDefaultsPath);
    });
  });

  group('UserSettings parse preserves existing defaults regardless of which '
      'profiles exist', () {
    test('a settings doc carrying active+Autopilot+Sentinel+Oracle defaults '
        'round-trips them unchanged', () {
      // Simulate the server settings document AFTER the user set all their
      // defaults. Adding a profile does not rewrite this document (proven by
      // the HTTP-surface tests above); here we just assert the model reads
      // every default field faithfully so a "preserved" value is observable.
      final settings = UserSettings.fromJson(<String, Object?>{
        'default_ralph_runner_profile': 'my-autopilot',
        'default_ralph_oracle_profile': 'my-oracle',
        'default_sentinel_review_profile': 'my-sentinel',
      });

      expect(settings.defaultRalphRunnerProfile, 'my-autopilot');
      expect(settings.defaultRalphOracleProfile, 'my-oracle');
      expect(settings.defaultSentinelReviewProfile, 'my-sentinel');
    });

    test('a doc that omits the default fields reads them as null '
        '(only-fill-when-none, never overwrite)', () {
      final settings = UserSettings.fromJson(const <String, Object?>{});
      expect(settings.defaultRalphRunnerProfile, isNull);
      expect(settings.defaultRalphOracleProfile, isNull);
      expect(settings.defaultSentinelReviewProfile, isNull);
    });
  });
}
