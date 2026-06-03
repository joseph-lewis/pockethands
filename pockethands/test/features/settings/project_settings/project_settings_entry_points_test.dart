// Widget tests for the Project Settings ENTRY POINTS (GoCode Project Settings
// PRD §5.1 / Phase-3 final screen task).
//
// Two entry points must open the Project Settings surface at the RIGHT scope:
//   1. The per-repo "Project settings" action on `project_detail_screen.dart`
//      pushes the route WITH a `repo` query param → per-repo override scope.
//   2. The "Project defaults (global)" row in the Settings Hub pushes the same
//      route WITHOUT a repo → the global defaults scope.
//
// Rather than building the real ProjectSettingsScreen (which fires a network
// load in initState), each test registers a STUB destination at
// `ProjectSettingsScreen.routePath/.routeName` that simply records the `repo`
// query parameter GoRouter received. Asserting on that captured value proves
// each entry point opens the correct scope — which is exactly what the tracker
// line asks for ("opening the right scope").

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:pockethands/features/projects/app_conversation.dart';
import 'package:pockethands/features/projects/app_conversations_service.dart';
import 'package:pockethands/features/projects/project_detail_screen.dart';
import 'package:pockethands/features/settings/project_settings/project_settings_screen.dart';
import 'package:pockethands/features/settings/settings_hub/settings_hub_screen.dart';

void main() {
  // Captured by the stub destination route on each navigation. `null` means
  // "no repo query param" → global scope; a string means per-repo scope.
  String? capturedRepo;
  bool destinationBuilt = false;

  setUp(() {
    capturedRepo = null;
    destinationBuilt = false;
  });

  GoRoute stubDestination() => GoRoute(
        path: ProjectSettingsScreen.routePath,
        name: ProjectSettingsScreen.routeName,
        builder: (context, state) {
          destinationBuilt = true;
          capturedRepo = state.uri.queryParameters['repo'];
          return Scaffold(
            appBar: AppBar(title: const Text('STUB Project Settings')),
            body: Text('repo=${capturedRepo ?? '<global>'}'),
          );
        },
      );

  group('Settings Hub → "Project defaults (global)"', () {
    testWidgets('opens Project Settings with NO repo (global scope)',
        (tester) async {
      final router = GoRouter(
        initialLocation: SettingsHubScreen.routePath,
        routes: [
          GoRoute(
            path: SettingsHubScreen.routePath,
            name: SettingsHubScreen.routeName,
            builder: (context, state) => const SettingsHubScreen(),
          ),
          stubDestination(),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      // The row lives in the AI & Agents section, below the fold on a phone
      // viewport — scroll it into view first.
      await tester.scrollUntilVisible(
        find.text('Project defaults (global)'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Project defaults (global)'), findsOneWidget);

      await tester.tap(find.text('Project defaults (global)'));
      await tester.pumpAndSettle();

      // The stub destination built, with no repo query param → global scope.
      expect(destinationBuilt, isTrue);
      expect(capturedRepo, isNull,
          reason: 'the global entry point must not scope to any repo');
      expect(find.text('repo=<global>'), findsOneWidget);
    });
  });

  group('Project home → "Project settings" action', () {
    testWidgets('opens Project Settings scoped to THIS repo', (tester) async {
      const repo = 'octocat/hello-world';
      final router = GoRouter(
        initialLocation: '/detail',
        routes: [
          GoRoute(
            path: '/detail',
            builder: (context, state) =>
                const ProjectDetailScreen(fullName: repo),
          ),
          stubDestination(),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            // Keep the chat-list body from making a real network call — the
            // entry point under test lives in the AppBar, independent of the
            // body's data.
            appConversationsSearchProvider.overrideWith(
              (ref, q) async => const AppConversationsOk(<AppConversation>[]),
            ),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      final button =
          find.byKey(const ValueKey('project-detail-settings-button'));
      expect(button, findsOneWidget,
          reason: 'project home must expose a Project settings action');

      await tester.tap(button);
      await tester.pumpAndSettle();

      // The stub destination built, scoped to the repo we opened.
      expect(destinationBuilt, isTrue);
      expect(capturedRepo, repo,
          reason: 'the per-repo entry point must scope to the open project');
      expect(find.text('repo=$repo'), findsOneWidget);
    });
  });
}
