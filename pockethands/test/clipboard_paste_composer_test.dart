// Tests for the chat composer's "Clipboard image paste (see §7.8)"
// tracker line (PRD §6.1 + §7.4 + §7.8 + §4.2).
//
// Covers (mirroring the layered pattern in
// image_picker_composer_test.dart and file_picker_composer_test.dart):
//   - [SystemClipboardImageService] is registered by default via
//     [clipboardImageServiceProvider] and reports an empty
//     clipboard (the deliberate no-op stub documented in the
//     service header — see the file-header comment for why).
//   - [PickedAttachment] returned by the clipboard route is the
//     same value type the camera / gallery routes produce, so the
//     existing [SendMessageService] image-part path picks it up
//     unchanged.
//   - `Composer` widget:
//     - The + button's bottom sheet exposes a "Paste image from
//       clipboard" row alongside the existing camera / gallery /
//       file rows.
//     - Tapping the row when the clipboard holds an image stages a
//       preview thumbnail (`composer-attachment-row` + the
//       per-index image cell) and enables Send (attachment-only
//       sends are valid per the image-picker tracker line).
//     - Tapping the row when the clipboard is empty surfaces a
//       SnackBar ("Clipboard is empty…") and leaves composer
//       state untouched (no preview row, Send still disabled).
//     - When the service throws a [ClipboardImageException], the
//       composer renders the error message in a SnackBar and
//       leaves composer state intact.
//     - Sending an image-only paste POSTs an `{type:"image",
//       image_url:"data:image/...;base64,..."}` content part —
//       identical to the gallery-route POST, proving the two
//       sources share the same downstream code path.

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
import 'package:pockethands/services/clipboard_image_service.dart';
import 'package:pockethands/services/image_attachment_service.dart';

// A 1x1 transparent PNG (minimal valid image bytes) so the bubble's
// Image.memory renders without a fixture file.
final Uint8List _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYGBgAAAABQABh6FO1AAAAABJRU5ErkJggg==',
);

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

/// Test-only impl of [ClipboardImageService]. Returns `next` (or
/// null), or throws `error` when set, and bumps a call counter so
/// tests can assert the composer drove the clipboard route.
class _FakeClipboardImageService implements ClipboardImageService {
  _FakeClipboardImageService({this.next, this.error});

  PickedAttachment? next;
  ClipboardImageException? error;
  int calls = 0;

  @override
  Future<PickedAttachment?> readImage() async {
    calls++;
    final err = error;
    if (err != null) throw err;
    return next;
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

ProviderScope _harness({
  required AccountStore store,
  required _FakeAdapter adapter,
  required _FakeClipboardImageService clipboard,
  required String conversationId,
  Duration pollInterval = const Duration(days: 1),
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(_StubApiClient()),
      authenticatedDioProvider.overrideWithValue(_fakeDio(adapter)),
      githubOAuthServiceProvider
          .overrideWithValue(_StubGitHubOAuthService()),
      chatEventsPollIntervalProvider.overrideWithValue(pollInterval),
      clipboardImageServiceProvider.overrideWithValue(clipboard),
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
    child: const PocketHandsApp(),
  );
}

void main() {
  group('SystemClipboardImageService (stub)', () {
    test('readImage returns null (no Rust toolchain in sandbox)', () async {
      const svc = SystemClipboardImageService();
      expect(await svc.readImage(), isNull);
    });
  });

  group('clipboardImageServiceProvider default wiring', () {
    test('resolves to SystemClipboardImageService by default', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final svc = container.read(clipboardImageServiceProvider);
      expect(svc, isA<SystemClipboardImageService>());
    });
  });

  group('Composer widget — + button → paste from clipboard', () {
    testWidgets(
        'bottom sheet exposes a "Paste image from clipboard" row',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      final clipboard = _FakeClipboardImageService();

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        clipboard: clipboard,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('composer-attach-button')));
      await tester.pumpAndSettle();

      // All four rows present: camera, gallery, file, clipboard.
      expect(find.byKey(const ValueKey('composer-attach-camera')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('composer-attach-gallery')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('composer-attach-file')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('composer-attach-clipboard')),
          findsOneWidget);
    });

    testWidgets(
        'paste-from-clipboard stages a preview and enables Send',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      final clipboard = _FakeClipboardImageService(
        next: PickedAttachment(
          bytes: _pngBytes,
          mimeType: 'image/png',
          name: 'clipboard',
        ),
      );

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        clipboard: clipboard,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      // Send disabled with nothing staged.
      final sendBtnFinder =
          find.byKey(const ValueKey('composer-send-button'));
      expect(tester.widget<IconButton>(sendBtnFinder).onPressed, isNull);

      // Open + → tap clipboard row.
      await tester.tap(find.byKey(const ValueKey('composer-attach-button')));
      await tester.pumpAndSettle();
      await tester.tap(
          find.byKey(const ValueKey('composer-attach-clipboard')));
      await tester.pumpAndSettle();

      expect(clipboard.calls, 1);
      // Preview row and the first thumbnail render.
      expect(find.byKey(const ValueKey('composer-attachment-row')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('composer-attachment-0')),
          findsOneWidget);
      // Send is now enabled (attachment-only is a valid send).
      expect(tester.widget<IconButton>(sendBtnFinder).onPressed, isNotNull);
    });

    testWidgets(
        'empty clipboard shows a SnackBar and leaves state untouched',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      // next == null → empty clipboard.
      final clipboard = _FakeClipboardImageService();

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        clipboard: clipboard,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('composer-attach-button')));
      await tester.pumpAndSettle();
      await tester.tap(
          find.byKey(const ValueKey('composer-attach-clipboard')));
      // Use pump rather than pumpAndSettle so the SnackBar's
      // dismiss timer doesn't run out before we assert on it.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(clipboard.calls, 1);
      // No preview row created.
      expect(find.byKey(const ValueKey('composer-attachment-row')),
          findsNothing);
      // SnackBar with the "empty clipboard" message.
      expect(
        find.text('Clipboard is empty — copy an image first.'),
        findsOneWidget,
      );
      // Send remains disabled.
      final sendBtn = tester.widget<IconButton>(
          find.byKey(const ValueKey('composer-send-button')));
      expect(sendBtn.onPressed, isNull);
    });

    testWidgets(
        'service exception surfaces in a SnackBar and leaves state untouched',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      final clipboard = _FakeClipboardImageService(
        error: ClipboardImageException('Pasteboard unreachable'),
      );

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        clipboard: clipboard,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('composer-attach-button')));
      await tester.pumpAndSettle();
      await tester.tap(
          find.byKey(const ValueKey('composer-attach-clipboard')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(clipboard.calls, 1);
      expect(find.byKey(const ValueKey('composer-attachment-row')),
          findsNothing);
      expect(find.text('Pasteboard unreachable'), findsOneWidget);
    });

    testWidgets(
        'sending a paste-staged image POSTs an image content part',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/send-message', 200, {'ok': true});
      final clipboard = _FakeClipboardImageService(
        next: PickedAttachment(
          bytes: _pngBytes,
          mimeType: 'image/png',
          name: 'clipboard',
        ),
      );

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        clipboard: clipboard,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('composer-attach-button')));
      await tester.pumpAndSettle();
      await tester.tap(
          find.byKey(const ValueKey('composer-attach-clipboard')));
      await tester.pumpAndSettle();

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

      // Preview row cleared on success.
      expect(find.byKey(const ValueKey('composer-attachment-row')),
          findsNothing);
    });
  });
}
