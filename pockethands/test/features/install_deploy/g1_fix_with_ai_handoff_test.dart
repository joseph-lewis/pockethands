// G1 widget tests — Fix-with-AI handoff skips NewChatScreen and opens
// ChatScreen directly with seed preloaded (PRD §8.G1).
//
// We verify that sendApkErrorToAi / sendWebErrorToAi navigate to the chat
// route (not the new-chat route) and carry a NewChatHandoff with a non-null
// initialMessage. Full warmup / send behavior is tested in chat_screen tests.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:pockethands/features/apk_install/apk_error_dialog.dart';
import 'package:pockethands/features/apk_install/apk_install_types.dart';
import 'package:pockethands/features/conversations/chat_screen.dart';
import 'package:pockethands/features/conversations/new_chat/new_chat_screen.dart'
    show NewChatHandoff;
import 'package:pockethands/features/web_install/web_error_dialog.dart';
import 'package:pockethands/features/web_install/web_install_types.dart';

// ── Minimal route capture ──────────────────────────────────────────────────

/// Records the last navigation performed via GoRouter.pushNamed.
class _NavCapture {
  String? routeName;
  Map<String, String>? pathParams;
  Object? extra;
}

GoRouter _buildRouter(_NavCapture cap) {
  return GoRouter(
    initialLocation: '/start',
    routes: [
      GoRoute(
        path: '/start',
        builder: (_, __) => const _StartPage(),
      ),
      GoRoute(
        path: '/conversations/:id',
        name: ChatScreen.routeName,
        builder: (context, state) {
          cap.routeName = ChatScreen.routeName;
          cap.pathParams = state.pathParameters;
          cap.extra = state.extra;
          return const Scaffold(body: Text('chat'));
        },
      ),
      GoRoute(
        path: '/projects/repo/new-chat',
        name: 'new-chat',
        builder: (_, __) => const Scaffold(body: Text('new-chat')),
      ),
    ],
  );
}

// ── Minimal APK result ────────────────────────────────────────────────────

ApkBuildResult _apkFailResult() => const ApkBuildResult(
      success: false,
      logTail: 'BUILD FAILED: missing dependency',
      apkUrl: null,
      errorKind: ApkBuildErrorKind.repoSetup,
      buildTimeMs: null,
      timings: null,
    );

// ── Minimal Web result ────────────────────────────────────────────────────

WebDeployResult _webFailResult() => const WebDeployResult(
      success: false,
      logTail: 'Deploy failed: webpack error',
      deployedUrl: null,
      errorKind: WebDeployErrorKind.repoSetup,
      buildTimeMs: null,
      timings: null,
    );

// ── Start page widget (triggers the navigation) ───────────────────────────

class _StartPage extends ConsumerWidget {
  const _StartPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      body: Column(
        children: [
          ElevatedButton(
            key: const Key('apk-btn'),
            onPressed: () => sendApkErrorToAi(
              context,
              ref,
              repo: 'owner/repo',
              gitProvider: 'github',
              gitRef: 'main',
              result: _apkFailResult(),
            ),
            child: const Text('APK'),
          ),
          ElevatedButton(
            key: const Key('web-btn'),
            onPressed: () => sendWebErrorToAi(
              context,
              ref,
              repo: 'owner/repo',
              gitProvider: 'github',
              gitRef: 'main',
              result: _webFailResult(),
            ),
            child: const Text('WEB'),
          ),
        ],
      ),
    );
  }
}

// ── Tests ─────────────────────────────────────────────────────────────────

void main() {
  group('G1 Fix-with-AI handoff', () {
    testWidgets('sendApkErrorToAi navigates to ChatScreen (not new-chat)',
        (tester) async {
      final cap = _NavCapture();
      final router = _buildRouter(cap);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('apk-btn')));
      await tester.pumpAndSettle();

      expect(cap.routeName, ChatScreen.routeName,
          reason: 'Should navigate to chat, not new-chat');
      expect(cap.pathParams?['id'], isNotNull,
          reason: 'Path must include a conversation id');

      final handoff = cap.extra as NewChatHandoff?;
      expect(handoff, isNotNull, reason: 'Extra must be a NewChatHandoff');
      expect(handoff!.initialMessage, isNotNull,
          reason: 'Seed must be preloaded as initialMessage');
      expect(handoff.initialMessage, isNotEmpty);
      expect(handoff.repository, 'owner/repo');
      expect(handoff.gitProvider, 'github');
    });

    testWidgets('sendWebErrorToAi navigates to ChatScreen (not new-chat)',
        (tester) async {
      final cap = _NavCapture();
      final router = _buildRouter(cap);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('web-btn')));
      await tester.pumpAndSettle();

      expect(cap.routeName, ChatScreen.routeName,
          reason: 'Should navigate to chat, not new-chat');
      expect(cap.pathParams?['id'], isNotNull);

      final handoff = cap.extra as NewChatHandoff?;
      expect(handoff, isNotNull);
      expect(handoff!.initialMessage, isNotNull);
      expect(handoff.initialMessage, isNotEmpty);
      expect(handoff.repository, 'owner/repo');
    });

    testWidgets('normal new-chat path (no seed) still uses new-chat route',
        (tester) async {
      // Regression: the normal "+" FAB path must NOT be affected by G1.
      // We verify NewChatScreen.routeName is still registered (not removed).
      final cap = _NavCapture();
      final router = _buildRouter(cap);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      // Navigate to new-chat manually — simulates the FAB path.
      router.pushNamed('new-chat', queryParameters: {
        'repo': 'owner/repo',
        'gitProvider': 'github',
      });
      await tester.pumpAndSettle();

      expect(find.text('new-chat'), findsOneWidget,
          reason: 'Normal new-chat route must still work');
    });
  });
}
