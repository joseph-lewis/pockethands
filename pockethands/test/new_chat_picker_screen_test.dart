// Widget tests for the new-chat picker page (GOCODE_CHAT_HOME_UX §2.5).
//
// Tracker line under test:
//   "Page shows: search bar (top), 'New Project' row (always visible), then
//    projects sorted most-recently-changed."
//
// The screen itself ([NewChatPickerScreen]) watches Riverpod providers for
// the project/chat data; its presentational body [NewChatPickerView] is pure
// (given an already-recency-sorted project list) and is what these tests
// exercise, so no ProviderScope plumbing is needed to assert the layout.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/conversations/new_chat/new_chat_picker_screen.dart';
import 'package:pockethands/features/home/home_body.dart' show sortReposByRecency;
import 'package:pockethands/features/projects/app_conversation.dart';
import 'package:pockethands/features/projects/repository.dart';

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: child));

void main() {
  group('NewChatPickerScreen route', () {
    test('exposes a stable route name and path for go_router', () {
      expect(NewChatPickerScreen.routeName, 'new-chat-picker');
      expect(NewChatPickerScreen.routePath, '/new-chat-picker');
    });
  });

  group('NewChatPickerView layout (§2.5)', () {
    testWidgets('shows the search bar, the New Project row, then the projects',
        (tester) async {
      await tester.pumpWidget(_host(
        const NewChatPickerView(
          projects: [
            Repository(fullName: 'octocat/alpha'),
            Repository(fullName: 'octocat/beta'),
          ],
        ),
      ));

      // 1) Search bar at the top.
      expect(find.byKey(NewChatPickerView.searchFieldKey), findsOneWidget);
      // 2) "New Project" row visible.
      expect(find.byKey(NewChatPickerView.newProjectRowKey), findsOneWidget);
      expect(find.text('New Project'), findsOneWidget);
      // 3) Projects rendered below.
      expect(find.text('octocat/alpha'), findsOneWidget);
      expect(find.text('octocat/beta'), findsOneWidget);
    });

    testWidgets('renders projects in the order given (recency-sorted upstream)',
        (tester) async {
      // The caller (NewChatPickerScreen) sorts via sortReposByRecency; the
      // view must preserve that order. "beta" first, "alpha" second.
      await tester.pumpWidget(_host(
        const NewChatPickerView(
          projects: [
            Repository(fullName: 'octocat/beta'),
            Repository(fullName: 'octocat/alpha'),
          ],
        ),
      ));

      final betaY = tester
          .getTopLeft(find.byKey(const ValueKey(
              'new-chat-picker-project-octocat/beta')))
          .dy;
      final alphaY = tester
          .getTopLeft(find.byKey(const ValueKey(
              'new-chat-picker-project-octocat/alpha')))
          .dy;
      expect(betaY, lessThan(alphaY),
          reason: 'view must preserve the order it was handed');
    });

    // Tracker (§2.5): "Typing a query that matches no project still shows
    // 'New Project'." The "New Project" row is rendered outside the search
    // filter, so a query that excludes every project must leave BOTH the row
    // (by key) AND its visible label intact, alongside the empty hint.
    testWidgets('a query matching no project still shows the New Project row',
        (tester) async {
      await tester.pumpWidget(_host(
        const NewChatPickerView(
          projects: [
            Repository(fullName: 'octocat/alpha'),
            Repository(fullName: 'octocat/beta'),
          ],
        ),
      ));

      await tester.enterText(
          find.byKey(NewChatPickerView.searchFieldKey), 'zzz-no-match');
      await tester.pumpAndSettle();

      // Projects are filtered out…
      expect(find.text('octocat/alpha'), findsNothing);
      expect(find.text('octocat/beta'), findsNothing);
      // …but "New Project" remains — both the row by key AND its label text —
      // plus the empty hint.
      expect(find.byKey(NewChatPickerView.newProjectRowKey), findsOneWidget);
      expect(find.text('New Project'), findsOneWidget);
      expect(find.text('No matching projects.'), findsOneWidget);
    });

    // Edge case for the same criterion: even when the user has ZERO projects,
    // a query must never hide "New Project" — it is the always-available entry
    // point into the local-first flow (§2.6).
    testWidgets('a query with an empty project list still shows New Project',
        (tester) async {
      await tester.pumpWidget(_host(
        const NewChatPickerView(projects: []),
      ));

      await tester.enterText(
          find.byKey(NewChatPickerView.searchFieldKey), 'anything');
      await tester.pumpAndSettle();

      expect(find.byKey(NewChatPickerView.newProjectRowKey), findsOneWidget);
      expect(find.text('New Project'), findsOneWidget);
      expect(find.text('No matching projects.'), findsOneWidget);
    });

    testWidgets('a query narrows the project list (case-insensitive)',
        (tester) async {
      await tester.pumpWidget(_host(
        const NewChatPickerView(
          projects: [
            Repository(fullName: 'octocat/alpha'),
            Repository(fullName: 'octocat/beta'),
          ],
        ),
      ));

      await tester.enterText(
          find.byKey(NewChatPickerView.searchFieldKey), 'ALPHA');
      await tester.pumpAndSettle();

      expect(find.text('octocat/alpha'), findsOneWidget);
      expect(find.text('octocat/beta'), findsNothing);
      expect(find.byKey(NewChatPickerView.newProjectRowKey), findsOneWidget);
    });

    testWidgets('shows a spinner while loading with no cached projects',
        (tester) async {
      await tester.pumpWidget(_host(
        const NewChatPickerView(projects: [], loading: true),
      ));

      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      // New Project is available even during the first load.
      expect(find.byKey(NewChatPickerView.newProjectRowKey), findsOneWidget);
    });
  });

  // Tracker (§2.5): "Project sort matches the home page's recency ordering."
  //
  // The picker (NewChatPickerScreen) does NOT reimplement the sort — it calls
  // the exported reuse hook `sortReposByRecency` (new_chat_picker_screen.dart
  // :81), which delegates to the SAME private `_HomeContent._sortReposByRecency`
  // the home body uses for its projects list (home_body.dart:981 → :938). These
  // tests pin the contract that hook enforces, so the two surfaces can never
  // drift: a project with a more-recent chat floats up, repos with no chat keep
  // the server order behind those that do.
  group('Project sort matches home recency ordering (§2.5)', () {
    AppConversation chat(String repo, DateTime at) =>
        AppConversation(id: repo, title: repo, selectedRepository: repo, lastUpdatedAt: at);

    test('a more-recently-chatted project floats above an older one', () {
      // Server order is alpha, beta; beta has the newer chat → beta first.
      const repos = [
        Repository(fullName: 'octocat/alpha'),
        Repository(fullName: 'octocat/beta'),
      ];
      final chats = [
        chat('octocat/alpha', DateTime.utc(2026, 6, 1)),
        chat('octocat/beta', DateTime.utc(2026, 6, 9)),
      ];

      final ordered = sortReposByRecency(repos, chats);

      expect(ordered.map((r) => r.fullName).toList(),
          ['octocat/beta', 'octocat/alpha']);
    });

    test('projects with a chat sort above projects with none', () {
      // gamma has no chat, so it sinks below the two that do; among those two,
      // the newer chat (beta) leads. Server order (alpha, beta, gamma) only
      // breaks ties — here it keeps gamma last.
      const repos = [
        Repository(fullName: 'octocat/alpha'),
        Repository(fullName: 'octocat/beta'),
        Repository(fullName: 'octocat/gamma'),
      ];
      final chats = [
        chat('octocat/alpha', DateTime.utc(2026, 5, 1)),
        chat('octocat/beta', DateTime.utc(2026, 6, 9)),
      ];

      final ordered = sortReposByRecency(repos, chats);

      expect(ordered.map((r) => r.fullName).toList(),
          ['octocat/beta', 'octocat/alpha', 'octocat/gamma']);
    });

    test('with no chats the server order is preserved unchanged', () {
      const repos = [
        Repository(fullName: 'octocat/alpha'),
        Repository(fullName: 'octocat/beta'),
      ];

      final ordered =
          sortReposByRecency(repos, const <AppConversation>[]);

      expect(ordered.map((r) => r.fullName).toList(),
          ['octocat/alpha', 'octocat/beta']);
    });

    testWidgets('the picker view renders projects in that recency order',
        (tester) async {
      // End-to-end for the acceptance line: feed the picker the SAME hook the
      // home body uses and assert the rendered order matches. beta (newer chat)
      // must sit above alpha, exactly as Home would show them.
      const repos = [
        Repository(fullName: 'octocat/alpha'),
        Repository(fullName: 'octocat/beta'),
      ];
      final chats = [
        chat('octocat/alpha', DateTime.utc(2026, 6, 1)),
        chat('octocat/beta', DateTime.utc(2026, 6, 9)),
      ];
      final ordered = sortReposByRecency(repos, chats);

      await tester.pumpWidget(_host(NewChatPickerView(projects: ordered)));

      final betaY = tester
          .getTopLeft(find.byKey(
              const ValueKey('new-chat-picker-project-octocat/beta')))
          .dy;
      final alphaY = tester
          .getTopLeft(find.byKey(
              const ValueKey('new-chat-picker-project-octocat/alpha')))
          .dy;
      expect(betaY, lessThan(alphaY),
          reason: 'picker order must match the home recency ordering');
    });
  });

  // Tracker (§2.5): "Tapping a project opens a new chat under it." The screen
  // now routes STRAIGHT to ChatScreen (warmup in the background; the chat's own
  // branch chip changes branch) — no intermediate launcher. The pure view's job
  // is to surface the tap with the exact repo — full name AND provider — so the
  // chat handoff carries the right `repo`/`gitProvider`.
  group('NewChatPickerView project tap (§2.5)', () {
    testWidgets('tapping a project invokes onSelectProject with that repo',
        (tester) async {
      Repository? picked;
      await tester.pumpWidget(_host(
        NewChatPickerView(
          projects: const [
            Repository(fullName: 'octocat/alpha'),
            Repository(fullName: 'glab/beta', gitProvider: 'gitlab'),
          ],
          onSelectProject: (repo) => picked = repo,
        ),
      ));

      await tester.tap(find.byKey(
          const ValueKey('new-chat-picker-project-glab/beta')));
      await tester.pumpAndSettle();

      expect(picked, isNotNull);
      // The provider must ride along so the new-chat route opens under the
      // right host (GitLab here, not the default GitHub).
      expect(picked!.fullName, 'glab/beta');
      expect(picked!.gitProvider, 'gitlab');
    });

    testWidgets('tapping the New Project row does NOT select a project',
        (tester) async {
      Repository? picked;
      await tester.pumpWidget(_host(
        NewChatPickerView(
          projects: const [Repository(fullName: 'octocat/alpha')],
          onSelectProject: (repo) => picked = repo,
        ),
      ));

      await tester.tap(find.byKey(NewChatPickerView.newProjectRowKey));
      await tester.pumpAndSettle();

      // "New Project" is the local-first flow (§2.6), a separate handler — it
      // must not fire the project-select callback.
      expect(picked, isNull);
    });
  });

  // Tracker (§2.5): "Tapping 'New Project' enters the local-first flow (2.6)."
  // The row taps a SEPARATE handler (onNewProject) from the project rows; the
  // screen wires that handler to go STRAIGHT to ChatScreen with a local-first
  // (no-repo) handoff — no intermediate landing page.
  group('NewChatPickerView New Project tap (§2.5 → §2.6)', () {
    testWidgets('tapping the New Project row invokes onNewProject',
        (tester) async {
      var entered = 0;
      Repository? picked;
      await tester.pumpWidget(_host(
        NewChatPickerView(
          projects: const [Repository(fullName: 'octocat/alpha')],
          onSelectProject: (repo) => picked = repo,
          onNewProject: () => entered++,
        ),
      ));

      await tester.tap(find.byKey(NewChatPickerView.newProjectRowKey));
      await tester.pumpAndSettle();

      // Entering the local-first flow fires its own handler exactly once and
      // never the project-select handler.
      expect(entered, 1);
      expect(picked, isNull);
    });

    testWidgets('the New Project row is inert when onNewProject is null',
        (tester) async {
      // The pure view must tolerate a null handler (used by layout tests) — a
      // tap simply does nothing, no exception.
      await tester.pumpWidget(_host(
        const NewChatPickerView(
          projects: [Repository(fullName: 'octocat/alpha')],
        ),
      ));

      await tester.tap(find.byKey(NewChatPickerView.newProjectRowKey));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
    });
  });
}
