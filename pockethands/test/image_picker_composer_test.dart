// Tests for the chat composer's "+ button → image picker → image
// inline in chat (uses `ImageContent` part)" tracker line
// (PRD §6.1 + §7.4 + §4.2).
//
// Covers (mirroring the layered pattern in composer_test.dart and
// optimistic_ui_test.dart):
//   - `PickedAttachment.toDataUrl()` encodes the bytes into a
//     `data:<mime>;base64,<b64>` URL (the exact shape the OpenAI
//     vision API and LiteLLM accept).
//   - `ConversationEvent.fromJson` extracts `image_url` parts out
//     of the `content` array (string + nested-object forms) and
//     leaves the text intact; an image-only event is renderable
//     even with empty text.
//   - `MessageBubble` renders an `Image.memory` for a data-URL
//     attachment and tolerates an empty text body.
//   - `SendMessageService.send(attachments:)` appends one
//     `{type:"image", image_url:"..."}` content part per
//     attachment after the text part, and allows an
//     attachment-only send (no text).
//   - `Composer` widget shows the + button, opens the bottom
//     sheet, picks an image via an injected fake
//     [ImageAttachmentService], shows a preview thumbnail with an
//     × button, enables Send even when the text field is empty,
//     POSTs the image as an `image` content part, drops an
//     optimistic bubble with the image, and clears state on success.
//   - The × button on the preview thumbnail removes the
//     attachment and (when no text remains) disables Send again.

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
import 'package:pockethands/features/conversations/event.dart';
import 'package:pockethands/features/conversations/events_service.dart';
import 'package:pockethands/features/conversations/message_bubble.dart';
import 'package:pockethands/features/conversations/send_message_service.dart';
import 'package:pockethands/services/image_attachment_service.dart';

// A 1x1 transparent PNG (minimal valid image bytes), used everywhere
// so widget tests don't depend on a checked-in fixture.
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
    for (final entry in _replies.entries) {
      if (options.uri.path.endsWith(entry.key)) {
        reply = entry.value;
        break;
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

/// Test-only impl of [ImageAttachmentService]. Both methods return
/// `next` (or null if next is null) and bump a per-source call
/// counter so tests can assert which path the composer drove.
class _FakeImageAttachmentService implements ImageAttachmentService {
  _FakeImageAttachmentService({this.galleryResult});

  PickedAttachment? cameraResult;
  PickedAttachment? galleryResult;
  int cameraCalls = 0;
  int galleryCalls = 0;

  @override
  Future<PickedAttachment?> pickFromCamera() async {
    cameraCalls++;
    return cameraResult;
  }

  @override
  Future<PickedAttachment?> pickFromGallery() async {
    galleryCalls++;
    return galleryResult;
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
  required _FakeImageAttachmentService pickerService,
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
      imageAttachmentServiceProvider.overrideWithValue(pickerService),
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
  group('PickedAttachment', () {
    test('toDataUrl emits data:<mime>;base64,<b64>', () {
      final att = PickedAttachment(
        bytes: Uint8List.fromList(<int>[1, 2, 3, 4]),
        mimeType: 'image/png',
        name: 'shot.png',
      );
      final url = att.toDataUrl();
      expect(url, startsWith('data:image/png;base64,'));
      final payload = url.substring('data:image/png;base64,'.length);
      expect(base64Decode(payload), equals(<int>[1, 2, 3, 4]));
    });

    test('sizeBytes mirrors bytes length', () {
      final att = PickedAttachment(
        bytes: Uint8List.fromList(<int>[0, 0, 0]),
        mimeType: 'image/jpeg',
        name: 'a.jpg',
      );
      expect(att.sizeBytes, 3);
    });
  });

  group('ConversationEvent.fromJson image parts', () {
    test('extracts image_url (string form) from a content array', () {
      final e = ConversationEvent.fromJson({
        'id': 'evt-1',
        'kind': 'message',
        'role': 'user',
        'content': [
          {'type': 'text', 'text': 'check this out'},
          {'type': 'image', 'image_url': 'data:image/png;base64,AAAA'},
        ],
      });
      expect(e, isNotNull);
      expect(e!.text, 'check this out');
      expect(e.imageUrls, ['data:image/png;base64,AAAA']);
      expect(e.isRenderableMessage, isTrue);
    });

    test('extracts image_url (nested object form) from a content array', () {
      final e = ConversationEvent.fromJson({
        'id': 'evt-2',
        'kind': 'message',
        'role': 'user',
        'content': [
          {
            'type': 'image_url',
            'image_url': {'url': 'https://example.com/p.png', 'detail': 'low'},
          },
        ],
      });
      expect(e, isNotNull);
      expect(e!.text, isNull);
      expect(e.imageUrls, ['https://example.com/p.png']);
      // Image-only message: text is empty but imageUrls is non-empty.
      expect(e.isRenderableMessage, isTrue);
    });

    test('plain-text message yields an empty imageUrls list', () {
      final e = ConversationEvent.fromJson({
        'id': 'evt-3',
        'kind': 'message',
        'role': 'assistant',
        'content': 'just a reply',
      });
      expect(e, isNotNull);
      expect(e!.imageUrls, isEmpty);
    });

    test('a renderable message requires either text OR images', () {
      final blank = ConversationEvent.fromJson({
        'id': 'evt-4',
        'kind': 'message',
        'role': 'user',
        'content': <Object>[],
      });
      expect(blank, isNotNull);
      expect(blank!.text, isNull);
      expect(blank.imageUrls, isEmpty);
      expect(blank.isRenderableMessage, isFalse);
    });
  });

  group('MessageBubble image rendering', () {
    testWidgets('renders an Image.memory for a data-URL attachment',
        (tester) async {
      final dataUrl = 'data:image/png;base64,${base64Encode(_pngBytes)}';
      final event = ConversationEvent.optimisticUserMessage(
        id: 'opt-1',
        text: '',
        imageUrls: [dataUrl],
      );
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: MessageBubble(event: event)),
      ));
      // The bubble exists; an Image widget rendered the bytes.
      expect(find.byType(MessageBubble), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
    });

    testWidgets('renders both text and image when both present',
        (tester) async {
      final dataUrl = 'data:image/png;base64,${base64Encode(_pngBytes)}';
      final event = ConversationEvent.optimisticUserMessage(
        id: 'opt-2',
        text: 'caption text',
        imageUrls: [dataUrl],
      );
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: MessageBubble(event: event)),
      ));
      expect(find.text('caption text'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
    });
  });

  group('SendMessageService.send with attachments', () {
    test('appends an image part after the text part', () async {
      final adapter = _FakeAdapter();
      adapter.on('/send-message', 200, {'ok': true});
      final service = SendMessageService(dio: _fakeDio(adapter));
      final att = PickedAttachment(
        bytes: Uint8List.fromList(<int>[9, 9, 9]),
        mimeType: 'image/jpeg',
        name: 'p.jpg',
      );
      final r = await service.send(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        text: 'look',
        attachments: [att],
      );
      expect(r, isA<SendMessageOk>());
      final body =
          jsonDecode(utf8.decode(adapter.bodies.single)) as Map<String, dynamic>;
      final content = body['content'] as List<dynamic>;
      expect(content, hasLength(2));
      expect((content[0] as Map)['type'], 'text');
      expect((content[0] as Map)['text'], 'look');
      expect((content[1] as Map)['type'], 'image');
      final url = (content[1] as Map)['image_url'] as String;
      expect(url, startsWith('data:image/jpeg;base64,'));
      expect(
        base64Decode(url.substring('data:image/jpeg;base64,'.length)),
        equals(<int>[9, 9, 9]),
      );
    });

    test('omits the text part when only an attachment is sent', () async {
      final adapter = _FakeAdapter();
      adapter.on('/send-message', 200, {'ok': true});
      final service = SendMessageService(dio: _fakeDio(adapter));
      final att = PickedAttachment(
        bytes: Uint8List.fromList(<int>[1, 2]),
        mimeType: 'image/png',
        name: 'a.png',
      );
      final r = await service.send(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        text: '   ',
        attachments: [att],
      );
      expect(r, isA<SendMessageOk>());
      final body =
          jsonDecode(utf8.decode(adapter.bodies.single)) as Map<String, dynamic>;
      final content = body['content'] as List<dynamic>;
      expect(content, hasLength(1));
      expect((content.single as Map)['type'], 'image');
    });

    test('rejects truly-empty send (no text, no attachments)', () async {
      final adapter = _FakeAdapter();
      final service = SendMessageService(dio: _fakeDio(adapter));
      final r = await service.send(
        baseUrl: 'https://example.com',
        conversationId: 'conv-1',
        text: '',
      );
      expect(r, isA<SendMessageError>());
      expect(adapter.requests, isEmpty);
    });
  });

  group('Composer widget — + button → image picker', () {
    testWidgets('+ button opens a bottom sheet with camera + gallery rows',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      final picker = _FakeImageAttachmentService();

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        pickerService: picker,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('composer-attach-button')),
          findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('composer-attach-button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('composer-attach-camera')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('composer-attach-gallery')),
          findsOneWidget);
    });

    testWidgets('picking from the gallery stages a preview and enables send',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      final picker = _FakeImageAttachmentService(
        galleryResult: PickedAttachment(
          bytes: _pngBytes,
          mimeType: 'image/png',
          name: 'shot.png',
        ),
      );

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        pickerService: picker,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      // Send button is disabled with no text and no attachments.
      final sendBtnFinder =
          find.byKey(const ValueKey('composer-send-button'));
      expect(sendBtnFinder, findsOneWidget);
      expect(tester.widget<IconButton>(sendBtnFinder).onPressed, isNull);

      // Open sheet + tap gallery.
      await tester.tap(find.byKey(const ValueKey('composer-attach-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-attach-gallery')));
      await tester.pumpAndSettle();

      expect(picker.galleryCalls, 1);
      // Preview row + thumbnail visible.
      expect(find.byKey(const ValueKey('composer-attachment-row')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('composer-attachment-0')),
          findsOneWidget);

      // Send is now enabled (attachment-only is a valid send).
      expect(tester.widget<IconButton>(sendBtnFinder).onPressed, isNotNull);
    });

    testWidgets('tapping × removes the preview and disables send again',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      final picker = _FakeImageAttachmentService(
        galleryResult: PickedAttachment(
          bytes: _pngBytes,
          mimeType: 'image/png',
          name: 'shot.png',
        ),
      );

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        pickerService: picker,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('composer-attach-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-attach-gallery')));
      await tester.pumpAndSettle();

      // Now remove it.
      await tester.tap(
          find.byKey(const ValueKey('composer-attachment-remove-0')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('composer-attachment-row')),
          findsNothing);

      final sendBtn = tester.widget<IconButton>(
          find.byKey(const ValueKey('composer-send-button')));
      expect(sendBtn.onPressed, isNull);
    });

    testWidgets(
        'sending an image-only message POSTs an image content part '
        'and clears the preview', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final adapter = _FakeAdapter();
      adapter.on('/events/search', 200, const <Object>[]);
      adapter.on('/send-message', 200, {'ok': true});
      final picker = _FakeImageAttachmentService(
        galleryResult: PickedAttachment(
          bytes: _pngBytes,
          mimeType: 'image/png',
          name: 'shot.png',
        ),
      );

      await tester.pumpWidget(_harness(
        store: store,
        adapter: adapter,
        pickerService: picker,
        conversationId: 'conv-1',
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('composer-attach-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('composer-attach-gallery')));
      await tester.pumpAndSettle();

      // Tap Send (no text — attachment-only).
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      // Find the /send-message POST.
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

      // Preview row cleared on success.
      expect(find.byKey(const ValueKey('composer-attachment-row')),
          findsNothing);
    });
  });
}
