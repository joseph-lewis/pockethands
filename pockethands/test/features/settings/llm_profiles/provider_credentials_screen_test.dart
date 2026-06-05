// Widget tests for ProviderCredentialsScreen (PRD POCKETHANDS LLM Profiles
// overhaul, T-LP-7 / AC-2 / AC-4 / AC-5).
//
// Covers what the tracker line requires:
//   - Happy path: Connect → discovery Ok → the discovered models are handed
//     onward (via the injected [onModelsDiscovered] seam, since the T-LP-8
//     multi-select route isn't registered yet).
//   - Fall-back path (AC-5): discovery Unsupported/Error → the manual
//     model-id banner + field appear so the user is never blocked.
// Plus AC coverage: base URL prefilled for OpenAI / hidden for Anthropic,
// and the 401 → snackbar (form-stays) branch.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/llm_profiles/anthropic_oauth_flag.dart';
import 'package:pockethands/features/settings/llm_profiles/llm_provider.dart';
import 'package:pockethands/features/settings/llm_profiles/model_discovery_service.dart';
import 'package:pockethands/features/settings/llm_profiles/provider_credentials_screen.dart';

/// Returns a fixed [ModelDiscoveryResult] without touching the network.
class _FakeDiscovery extends ModelDiscoveryService {
  _FakeDiscovery(this.result) : super(dio: Dio());
  final ModelDiscoveryResult result;

  @override
  Future<ModelDiscoveryResult> discover({
    required LlmProvider provider,
    required String baseUrl,
    required String apiKey,
    CancelToken? cancelToken,
  }) async =>
      result;
}

void main() {
  Widget harness(
    ModelDiscoveryResult result, {
    required LlmProvider provider,
    void Function(List<DiscoveredModel>, String, String)? onModels,
  }) {
    return ProviderScope(
      overrides: [
        modelDiscoveryServiceProvider
            .overrideWith((ref) => _FakeDiscovery(result)),
      ],
      child: MaterialApp(
        home: ProviderCredentialsScreen(
          provider: provider,
          onModelsDiscovered: onModels,
        ),
      ),
    );
  }

  group('ProviderCredentialsScreen', () {
    testWidgets('OpenAI prefills the Base URL and shows the API key field',
        (tester) async {
      await tester.pumpWidget(
        harness(const ModelDiscoveryOk(<DiscoveredModel>[]),
            provider: LlmProvider.openai),
      );
      await tester.pumpAndSettle();

      expect(find.widgetWithText(AppBar, 'Add OpenAI key'), findsOneWidget);
      final baseUrl = tester.widget<TextField>(
        find.byKey(const ValueKey('provider-credentials-base-url')),
      );
      expect(baseUrl.controller!.text, 'https://api.openai.com/v1');
      expect(find.byKey(const ValueKey('provider-credentials-api-key')),
          findsOneWidget);
    });

    testWidgets('Anthropic hides the Base URL field (fixed host)',
        (tester) async {
      await tester.pumpWidget(
        harness(const ModelDiscoveryOk(<DiscoveredModel>[]),
            provider: LlmProvider.anthropic),
      );
      await tester.pumpAndSettle();

      expect(find.widgetWithText(AppBar, 'Add Anthropic key'), findsOneWidget);
      expect(find.byKey(const ValueKey('provider-credentials-base-url')),
          findsNothing);
      expect(find.byKey(const ValueKey('provider-credentials-api-key')),
          findsOneWidget);
    });

    testWidgets(
        'Anthropic flag-off: only "Paste API key", no Console OAuth button '
        '(T-LP-10 / AC-9)', (tester) async {
      // Pins the shipping default. If a maintainer enables the OAuth flow by
      // flipping the flag, this test must be revisited (the button appears).
      expect(kAnthropicConsoleOauthEnabled, isFalse,
          reason: 'T-LP-10 asserts the flag-off default; update when enabling.');

      await tester.pumpWidget(
        harness(const ModelDiscoveryOk(<DiscoveredModel>[]),
            provider: LlmProvider.anthropic),
      );
      await tester.pumpAndSettle();

      // OAuth sub-option hidden …
      expect(
        find.byKey(const ValueKey('provider-credentials-anthropic-oauth')),
        findsNothing,
      );
      expect(find.text('Sign in with Anthropic Console'), findsNothing);
      // … and the "Paste API key" path is the only one offered.
      expect(find.byKey(const ValueKey('provider-credentials-api-key')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('provider-credentials-connect')),
          findsOneWidget);
    });

    testWidgets('happy path: Connect → Ok hands the models onward',
        (tester) async {
      final captured = <List<DiscoveredModel>>[];
      await tester.pumpWidget(
        harness(
          const ModelDiscoveryOk(<DiscoveredModel>[
            DiscoveredModel(id: 'gpt-5'),
            DiscoveredModel(id: 'gpt-4o'),
          ]),
          provider: LlmProvider.openai,
          onModels: (m, _, _) => captured.add(m),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('provider-credentials-api-key')),
        'sk-test',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('provider-credentials-connect')));
      await tester.pumpAndSettle();

      expect(captured, hasLength(1));
      expect(captured.single.map((m) => m.id), ['gpt-5', 'gpt-4o']);
    });

    testWidgets(
        'API key is OPTIONAL: Connect is enabled and works with a blank key '
        '(keyless endpoints)', (tester) async {
      final captured = <List<DiscoveredModel>>[];
      final capturedKeys = <String>[];
      await tester.pumpWidget(
        harness(
          const ModelDiscoveryOk(<DiscoveredModel>[
            DiscoveredModel(id: 'llama3'),
          ]),
          provider: LlmProvider.openai,
          onModels: (m, _, key) {
            captured.add(m);
            capturedKeys.add(key);
          },
        ),
      );
      await tester.pumpAndSettle();

      // Connect must be ENABLED without entering any API key (the field is
      // left blank — a valid prefilled Base URL is the only requirement).
      final connect = tester.widget<FilledButton>(
        find.byKey(const ValueKey('provider-credentials-connect')),
      );
      expect(connect.onPressed, isNotNull,
          reason: 'Connect must not be gated on a non-empty API key.');

      await tester.tap(find.byKey(const ValueKey('provider-credentials-connect')));
      await tester.pumpAndSettle();

      // Discovery ran and received an empty key.
      expect(captured, hasLength(1));
      expect(capturedKeys.single, '');
    });

    testWidgets('fall-back: Unsupported → manual model field appears (AC-5)',
        (tester) async {
      await tester.pumpWidget(
        harness(
          const ModelDiscoveryUnsupported('nope'),
          provider: LlmProvider.openai,
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('provider-credentials-api-key')),
        'sk-test',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('provider-credentials-connect')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('provider-credentials-fallback-banner')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('provider-credentials-manual-model')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('provider-credentials-create')),
        findsOneWidget,
      );
    });

    // ─── T-F5: OpenAI-compatible / local-network http:// endpoint ──────────

    testWidgets(
        'otherCompatible: https:// base URL hides the insecure ack and '
        'Connect is enabled (key optional)', (tester) async {
      await tester.pumpWidget(
        harness(const ModelDiscoveryOk(<DiscoveredModel>[]),
            provider: LlmProvider.otherCompatible),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('provider-credentials-base-url')),
        'https://lan.example/v1',
      );
      await tester.pumpAndSettle();

      // No insecure ack for an https endpoint.
      expect(
        find.byKey(const ValueKey('provider-credentials-insecure-http-ack')),
        findsNothing,
      );
      // Connect enabled with a blank key (key optional).
      final connect = tester.widget<FilledButton>(
        find.byKey(const ValueKey('provider-credentials-connect')),
      );
      expect(connect.onPressed, isNotNull);
    });

    testWidgets(
        'otherCompatible: http:// LAN URL is gated — Connect disabled until '
        'the insecure ack is ticked (T-F5)', (tester) async {
      await tester.pumpWidget(
        harness(const ModelDiscoveryOk(<DiscoveredModel>[]),
            provider: LlmProvider.otherCompatible),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('provider-credentials-base-url')),
        'http://192.168.1.50:11434/v1',
      );
      await tester.pumpAndSettle();

      // The ack checkbox appears for a plain-http URL …
      final ackFinder =
          find.byKey(const ValueKey('provider-credentials-insecure-http-ack'));
      expect(ackFinder, findsOneWidget);
      // … and Connect is BLOCKED until it's ticked.
      FilledButton connect() => tester.widget<FilledButton>(
            find.byKey(const ValueKey('provider-credentials-connect')),
          );
      expect(connect().onPressed, isNull,
          reason: 'plain http:// must be gated on the insecure ack');

      await tester.tap(ackFinder);
      await tester.pumpAndSettle();

      expect(connect().onPressed, isNotNull,
          reason: 'ticking the ack unlocks the http:// LAN endpoint');
    });

    testWidgets(
        'otherCompatible: acked http:// connects with the http base URL and a '
        'blank key (saved triple = {model, base_url(http), api_key:null}) '
        '(T-F5)', (tester) async {
      final capturedBaseUrls = <String>[];
      final capturedKeys = <String>[];
      await tester.pumpWidget(
        harness(
          const ModelDiscoveryOk(<DiscoveredModel>[DiscoveredModel(id: 'qwen')]),
          provider: LlmProvider.otherCompatible,
          onModels: (m, baseUrl, key) {
            capturedBaseUrls.add(baseUrl);
            capturedKeys.add(key);
          },
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('provider-credentials-base-url')),
        'http://localhost:1234/v1',
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('provider-credentials-insecure-http-ack')),
      );
      await tester.pumpAndSettle();
      // No key entered — keyless LAN endpoint.
      await tester
          .tap(find.byKey(const ValueKey('provider-credentials-connect')));
      await tester.pumpAndSettle();

      expect(capturedBaseUrls.single, 'http://localhost:1234/v1');
      expect(capturedKeys.single, '',
          reason: 'key is optional for a keyless LAN endpoint');
    });

    testWidgets(
        'otherCompatible: switching http:// → https:// clears the ack gate '
        '(T-F5)', (tester) async {
      await tester.pumpWidget(
        harness(const ModelDiscoveryOk(<DiscoveredModel>[]),
            provider: LlmProvider.otherCompatible),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('provider-credentials-base-url')),
        'http://lan.local/v1',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('provider-credentials-insecure-http-ack')),
        findsOneWidget,
      );

      await tester.enterText(
        find.byKey(const ValueKey('provider-credentials-base-url')),
        'https://lan.local/v1',
      );
      await tester.pumpAndSettle();
      // Ack gone, and Connect is enabled for the secure URL.
      expect(
        find.byKey(const ValueKey('provider-credentials-insecure-http-ack')),
        findsNothing,
      );
      final connect = tester.widget<FilledButton>(
        find.byKey(const ValueKey('provider-credentials-connect')),
      );
      expect(connect.onPressed, isNotNull);
    });

    testWidgets('401: Unauthorized shows a snackbar and keeps the form',
        (tester) async {
      await tester.pumpWidget(
        harness(
          const ModelDiscoveryUnauthorized('API key rejected.'),
          provider: LlmProvider.openai,
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('provider-credentials-api-key')),
        'sk-bad',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('provider-credentials-connect')));
      await tester.pump(); // let the snackbar appear

      expect(find.text('API key rejected.'), findsOneWidget);
      // Form stays — Connect button still present, no manual fallback.
      expect(find.byKey(const ValueKey('provider-credentials-connect')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('provider-credentials-manual-model')),
          findsNothing);
    });
  });
}
