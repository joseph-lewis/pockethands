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

  // Tracker (§2.5): "Tapping a project opens a new chat under it (branch picker
  // works)." The screen routes to NewChatScreen (which owns the branch picker);
  // the pure view's job is to surface the tap with the exact repo — full name
  // AND provider — so the route carries the right `repo`/`gitProvider`.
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
  // screen wires that handler to push NewLocalProjectScreen.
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
