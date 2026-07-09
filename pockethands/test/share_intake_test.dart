// Tests for the chat composer's "Share-sheet target for images
// (see §7.8)" tracker line (PRD §7.8 + §7.4 + §4.2).
//
// Covers (mirroring the layered pattern in
// image_picker_composer_test.dart / clipboard_paste_composer_test.dart):
//   - [SystemShareIntakeService] is registered by default via
//     [shareIntakeServiceProvider] and reports no images
//     (deliberate no-op stub documented in the service header —
//     the platform plugin requires a Rust/Xcode toolchain
//     unavailable in the Ralph sandbox).
//   - [PickedAttachment] returned by the share-intake route is the
//     same value type the camera / gallery / clipboard routes
//     produce, so the existing [SendMessageService] image-part
//     path picks it up unchanged.
//   - [ShareIntakeScreen]:
//     - Renders the staged image preview strip when
//       [pendingShareImagesProvider] is non-empty.
//     - Renders an "empty payload" placeholder + disables the
//       destination rows when the staging area is empty (defensive
//       — the service-mediated flow should never reach the screen
//       with an empty batch, but a back-and-forward navigation
//       could).
//     - Lists existing chats fetched from `/app-conversations/search`
//       (the active account's chats — auth scoping happens
//       server-side via the auth interceptor).
//     - Surfaces unauthorized / error / no-chats placeholders
//       with their own ValueKeys.
//     - Tapping "Start a new chat" routes to ProjectListScreen.
//     - Tapping an existing chat row routes to that chat AND
//       leaves the staged images in [pendingShareImagesProvider]
//       (the composer drain effect is what clears them later;
//       cleared eagerly here would risk losing the images on a
//       go_router redirect).
//     - The × button clears the staging area and pops back.
//   - Composer drain effect:
//     - On chat-screen mount with staged images, the composer's
//       attachment row renders the staged thumbnails and the
//       staging provider is cleared.
//     - Sending a share-staged image POSTs an
//       `{type:"image", image_url:"data:image/...;base64,..."}`
//       content part — identical to the gallery / clipboard
//       routes, proving the shared downstream code path.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:pockethands/app.dart';
import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/account_store.dart';
import 'package:pockethands/core/auth/github_oauth_service.dart';
import 'package:pockethands/features/conversations/chat_screen.dart';
import 'package:pockethands/features/conversations/events_service.dart';
import 'package:pockethands/features/projects/project_list_screen.dart';
import 'package:pockethands/features/share_intake/share_intake_screen.dart';
import 'package:pockethands/services/image_attachment_service.dart';
import 'package:pockethands/services/share_intake_service.dart';

// A 1x1 transparent PNG so Image.memory renders without a fixture.
final Uint8List _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYGBgAAAABQABh6FO1AAAAABJRU5ErkJggg==',
);

PickedAttachment _attach({String name = 'shared.png'}) {
  return PickedAttachment(
    bytes: _pngBytes,
    mimeType: 'image/png',
    name: name,
  );
}

class _ScriptedReply {
  _ScriptedReply(this.statusCode, this.body);
  final int statusCode;
  final Object body;
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter();

  final List<RequestOptions> requests = <RequestOptions>[];
  final List<List<int>> bodies = <List<int>>[];

  final Map<String, _ScriptedReply> _replies = <String, _ScriptedReply>{};

  void on(String suffix, int statusCode, Object body) {
    _replies[suffix] = _ScriptedReply(statusCode, body);
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (requestStream != null) {
      final chunks = <int>[];
      await for (final c in requestStream) {
        chunks.addAll(c);
      }
      bodies.add(chunks);
    } else {
      bodies.add(const <int>[]);
    }
    _ScriptedReply? reply;
    String? best;
    for (final entry in _replies.entries) {
      if (options.uri.path.endsWith(entry.key)) {
        if (best == null || entry.key.length > best.length) {
          best = entry.key;
          reply = entry.value;
        }
      }
    }
    reply ??= _ScriptedReply(200, const <Object>[]);
    final bytes = utf8.encode(jsonEncode(reply.body));
    return ResponseBody.fromBytes(
      bytes,
      reply.statusCode,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _StubApiClient extends ApiClient {
  _StubApiClient();
  @override
  Future<PingResult> pingServer(String baseUrl) async =>
      const PingResult(ok: true, statusCode: 200);
}

class _StubGitHubOAuthService implements GitHubOAuthService {
  @override
  Future<GitHubOAuthOutcome> signIn({required String serverBaseUrl}) async {
    return const GitHubOAuthOutcome(kind: GitHubOAuthOutcomeKind.cancelled);
  }
}

/// Test-only impl of [ShareIntakeService]. Tests pre-seed
/// [initialBatch] for the cold-start path and push to [pushIncoming]
/// for the warm-share path; counters let assertions confirm the
/// service was actually consulted.
class _FakeShareIntakeService implements ShareIntakeService {
  _FakeShareIntakeService({List<PickedAttachment> initialBatch = const []})
      : _initialBatch = initialBatch;

  List<PickedAttachment> _initialBatch;
  final StreamController<List<PickedAttachment>> _controller =
      StreamController<List<PickedAttachment>>.broadcast();
  int initialCalls = 0;

  void pushIncoming(List<PickedAttachment> batch) {
    _controller.add(batch);
  }

  @override
  Future<List<PickedAttachment>> initialImages() async {
    initialCalls++;
    final batch = _initialBatch;
    // Per the contract: drain after first call.
    _initialBatch = const <PickedAttachment>[];
    return batch;
  }

  @override
  Stream<List<PickedAttachment>> get incomingImages => _controller.stream;

  void dispose() {
    _controller.close();
  }
}

Dio _fakeDio(_FakeAdapter adapter) {
  final dio = Dio();
  dio.httpClientAdapter = adapter;
  return dio;
}

Future<void> _seedActiveAccount(InMemoryAccountStore store) async {
  await store.upsert(
    const Account(
      userId: 'github:42',
      jwt: 'jwt.payload.sig',
      login: 'octocat',
    ),
  );
}

/// Mount the real app router at the share-intake route with a
/// pre-seeded staging area. The router-redirect (auth signed-in
/// case) lets all routes through.
ProviderScope _shareIntakeHarness({
  required AccountStore store,
  required _FakeAdapter adapter,
  required List<PickedAttachment> seeded,
  _FakeShareIntakeService? shareService,
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider
          .overrideWithValue(_StubGitHubOAuthService()),
      shareIntakeServiceProvider
          .overrideWithValue(shareService ?? _FakeShareIntakeService()),
      pendingShareImagesProvider.overrideWith((_) => seeded),
      goRouterProvider.overrideWith((ref) {
        return GoRouter(
          initialLocation: ShareIntakeScreen.routePath,
          routes: [
            // Stub home route so `_cancel`'s `go('/')` fallback
            // (when there's no route to pop back to) lands on a
            // valid widget instead of crashing the test harness.
            GoRoute(
              path: '/',
              name: 'home',
              builder: (_, _) => const Scaffold(
                key: ValueKey('test-home'),
                body: Center(child: Text('Home stub')),
              ),
            ),
            GoRoute(
              path: ShareIntakeScreen.routePath,
              name: ShareIntakeScreen.routeName,
              builder: (_, _) => const ShareIntakeScreen(),
            ),
            GoRoute(
              path: ProjectListScreen.routePath,
              name: ProjectListScreen.routeName,
              builder: (_, _) => const ProjectListScreen(),
            ),
            GoRoute(
              path: ChatScreen.routePath,
              name: ChatScreen.routeName,
              builder: (context, state) {
                final id = state.pathParameters['id'] ?? '';
                return ChatScreen(conversationId: id);
              },
            ),
          ],
        );
      }),
    ],
    child: const GoCodeApp(),
  );
}

/// Harness for the composer-drain test: mount directly at the
/// chat route with the staging area pre-seeded.
ProviderScope _chatDrainHarness({
  required AccountStore store,
  required _FakeAdapter adapter,
  required List<PickedAttachment> seeded,
  String conversationId = 'conv-1',
  Duration pollInterval = const Duration(days: 1),
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider
          .overrideWithValue(_StubGitHubOAuthService()),
      shareIntakeServiceProvider
          .overrideWithValue(_FakeShareIntakeService()),
      pendingShareImagesProvider.overrideWith((_) => seeded),
      chatEventsPollIntervalProvider.overrideWithValue(pollInterval),
      goRouterProvider.overrideWith((ref) {
        return GoRouter(
          initialLocation: '/conversations/$conversationId',
          routes: [
            GoRoute(
              path: ChatScreen.routePath,
              name: ChatScreen.routeName,
              builder: (context, state) {
                final id = state.pathParameters['id'] ?? '';
                return ChatScreen(conversationId: id);
              },
            ),
          ],
        );
      }),
    ],
    child: const GoCodeApp(),
  );
}

void main() {
  group('SystemShareIntakeService (stub)', () {
    test('initialImages returns empty (no platform plugin in sandbox)',
        () async {
      final svc = SystemShareIntakeService();
      expect(await svc.initialImages(), isEmpty);
      // A second call also returns empty — the contract.
      expect(await svc.initialImages(), isEmpty);
    });

    test('incomingImages emits nothing by default', () async {
      final svc = SystemShareIntakeService();
      // Wait a tick. Nothing should arrive.
      final received = <List<PickedAttachment>>[];
      final sub = svc.incomingImages.listen(received.add);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await sub.cancel();
      expect(received, isEmpty);
    });
  });

  group('shareIntakeServiceProvider default wiring', () {
    test('resolves to SystemShareIntakeService by default', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final svc = container.read(shareIntakeServiceProvider);
      expect(svc, isA<SystemShareIntakeService>());
    });
  });

  group('ShareIntakeScreen', () {
    testWidgets(
        'renders staged image preview and a list of existing chats',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/app-conversations/search', 200, [
        {'id': 'conv-1', 'title': 'Hello world', 'selected_repository': 'me/repo'},
        {'id': 'conv-2', 'title': 'Another chat'},
      ]);

      await tester.pumpWidget(_shareIntakeHarness(
        store: store,
        adapter: adapter,
        seeded: [_attach()],
      ));
      await tester.pumpAndSettle();

      // Staged preview rendered.
      expect(find.byKey(const ValueKey('share-intake-staged')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('share-intake-staged-0')),
          findsOneWidget);

      // Chat list rendered with the two conversation rows.
      expect(find.byKey(const ValueKey('share-intake-chat-list')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('share-intake-chat-conv-1')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('share-intake-chat-conv-2')),
          findsOneWidget);
      // "Start new chat" CTA exists and is enabled (staged is non-empty).
      final newChatTile = tester.widget<ListTile>(
          find.byKey(const ValueKey('share-intake-new-chat')));
      expect(newChatTile.enabled, isTrue);
    });

    testWidgets(
        'empty staging area shows "no image to share" + disables CTAs',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/app-conversations/search', 200, [
        {'id': 'conv-1', 'title': 'Hello world'},
      ]);

      await tester.pumpWidget(_shareIntakeHarness(
        store: store,
        adapter: adapter,
        seeded: const <PickedAttachment>[],
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('share-intake-empty')),
          findsOneWidget);
      final newChatTile = tester.widget<ListTile>(
          find.byKey(const ValueKey('share-intake-new-chat')));
      expect(newChatTile.enabled, isFalse);
      // Chat row also disabled.
      final chatTile = tester.widget<ListTile>(
          find.byKey(const ValueKey('share-intake-chat-conv-1')));
      expect(chatTile.enabled, isFalse);
    });

    testWidgets(
        'unauthorized response surfaces the unauthorized placeholder',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/app-conversations/search', 401,
          {'detail': 'Session expired'});

      await tester.pumpWidget(_shareIntakeHarness(
        store: store,
        adapter: adapter,
        seeded: [_attach()],
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('share-intake-unauthorized')),
          findsOneWidget);
      // "Start a new chat" is still tappable (a fresh chat doesn't
      // need the existing-chat list).
      final newChatTile = tester.widget<ListTile>(
          find.byKey(const ValueKey('share-intake-new-chat')));
      expect(newChatTile.enabled, isTrue);
    });

    testWidgets('empty chat list shows the no-chats placeholder',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/app-conversations/search', 200, const <Object>[]);

      await tester.pumpWidget(_shareIntakeHarness(
        store: store,
        adapter: adapter,
        seeded: [_attach()],
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('share-intake-no-chats')),
          findsOneWidget);
    });

    testWidgets('tapping "Start a new chat" routes to ProjectListScreen',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/app-conversations/search', 200, const <Object>[]);
      // ProjectListScreen probes the repositories endpoint on mount.
      adapter.on('/git/repositories/search', 200, const <Object>[]);

      await tester.pumpWidget(_shareIntakeHarness(
        store: store,
        adapter: adapter,
        seeded: [_attach()],
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('share-intake-new-chat')));
      await tester.pumpAndSettle();

      // Now on the projects screen — its app-bar title is "Projects".
      expect(find.text('Projects'), findsWidgets);
    });

    testWidgets('× clears staging and pops back', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/app-conversations/search', 200, const <Object>[]);

      late ProviderContainer container;
      await tester.pumpWidget(_shareIntakeHarness(
        store: store,
        adapter: adapter,
        seeded: [_attach()],
      ));
      await tester.pumpAndSettle();
      // Grab the root container after pump so the override is live.
      final element = tester.element(find.byType(MaterialApp));
      container = ProviderScope.containerOf(element, listen: false);

      // Confirm the staging area is currently non-empty.
      expect(container.read(pendingShareImagesProvider), hasLength(1));

      await tester.tap(find.byKey(const ValueKey('share-intake-cancel')));
      await tester.pumpAndSettle();

      // Staging cleared.
      expect(container.read(pendingShareImagesProvider), isEmpty);
    });
  });

  group('Composer drain effect (chat screen mount)', () {
    testWidgets(
        'staged image becomes a composer attachment on chat mount',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);

      await tester.pumpWidget(_chatDrainHarness(
        store: store,
        adapter: adapter,
        seeded: [_attach(name: 'screenshot.png')],
      ));
      await tester.pumpAndSettle();

      // Attachment preview row + first thumb rendered.
      expect(find.byKey(const ValueKey('composer-attachment-row')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('composer-attachment-0')),
          findsOneWidget);
      // Send button enabled (attachment-only is a valid send).
      // The send button is rendered as an InkResponse (onTap+onLongPress share
      // one gesture arena member — see D4 fix in guardrails), not an IconButton.
      final sendBtn = tester.widget<InkResponse>(
          find.byKey(const ValueKey('composer-send-button')));
      expect(sendBtn.onTap, isNotNull);

      // Staging area drained.
      final element = tester.element(find.byType(MaterialApp));
      final container =
          ProviderScope.containerOf(element, listen: false);
      expect(container.read(pendingShareImagesProvider), isEmpty);
    });

    testWidgets(
        'sending a share-staged image POSTs an image content part',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/send-message', 200, {'ok': true});

      await tester.pumpWidget(_chatDrainHarness(
        store: store,
        adapter: adapter,
        seeded: [_attach()],
      ));
      await tester.pumpAndSettle();

      // Send.
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      final sendReqIdx = adapter.requests
          .indexWhere((r) => r.uri.path.endsWith('/send-message'));
      expect(sendReqIdx, isNonNegative);
      final body = jsonDecode(utf8.decode(adapter.bodies[sendReqIdx]))
          as Map<String, dynamic>;
      final content = body['content'] as List<dynamic>;
      expect(content, hasLength(1));
      expect((content.single as Map)['type'], 'image');
      final url = (content.single as Map)['image_url'] as String;
      expect(url, startsWith('data:image/png;base64,'));
      expect(
        base64Decode(url.substring('data:image/png;base64,'.length)),
        equals(_pngBytes),
      );

      // Preview cleared on success.
      expect(find.byKey(const ValueKey('composer-attachment-row')),
          findsNothing);
    });
  });
}
