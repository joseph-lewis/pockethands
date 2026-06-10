// Tests for the post-onboarding HomeScreen (PRD §7.1).
//
// Covers:
//   - The app bar renders the "GoCode" title, server status pill,
//     and an avatar built from the active account's GitHub numeric id.
//   - The body shows the "no chats yet" empty state.
//   - The pill is a tri-state (GREEN Online / AMBER Server-unreachable /
//     RED Offline) derived from connectivity + the reachability probe (T-C8b).
//   - Signed-out users can never see the home — the router redirects
//     them to `/onboarding`.
//   - The avatar helper rejects non-GitHub user ids.

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/app.dart';
import 'package:pockethands/core/api/api_client.dart';
import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/account_store.dart';
import 'package:pockethands/core/auth/github_oauth_service.dart';
import 'package:pockethands/features/home/home_body.dart';
import 'package:pockethands/features/home/home_greeting_card.dart';
import 'package:pockethands/features/conversations/new_chat/new_chat_picker_screen.dart';
import 'package:pockethands/features/home/home_new_chat_button.dart';
import 'package:pockethands/features/home/home_screen.dart';
import 'package:pockethands/features/home/home_search_bar.dart';
import 'package:pockethands/features/home/notify_home_affordance.dart';
import 'package:pockethands/features/projects/app_conversation.dart';
import 'package:pockethands/features/projects/app_conversations_service.dart';
import 'package:pockethands/features/projects/git_repositories_service.dart';
import 'package:pockethands/features/projects/project_list_screen.dart';
import 'package:pockethands/widgets/ralph_status_tile.dart';

class _StubApiClient extends ApiClient {
  _StubApiClient(this._result);
  PingResult _result;
  int callCount = 0;

  void reply(PingResult r) {
    _result = r;
  }

  @override
  Future<PingResult> pingServer(String baseUrl) async {
    callCount += 1;
    return _result;
  }
}

class _StubGitHubOAuthService implements GitHubOAuthService {
  @override
  Future<GitHubOAuthOutcome> signIn({required String serverBaseUrl}) async {
    return const GitHubOAuthOutcome(
      kind: GitHubOAuthOutcomeKind.cancelled,
    );
  }
}

/// Returns `[]` (an empty JSON array) for every request so that
/// navigating to [ProjectListScreen] — which fans out to the repos /
/// linked-providers REST surface via `authenticatedDioProvider` — settles
/// to a benign empty list instead of hanging on a spinner or throwing
/// flutter_test's default HTTP 400.
class _EmptyJsonAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromBytes(
      utf8.encode('[]'),
      200,
      headers: const {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Dio _stubDio() => Dio()..httpClientAdapter = _EmptyJsonAdapter();

ProviderScope _harness({
  required AccountStore store,
  required _StubApiClient apiClient,
  Dio? dio,
}) {
  return ProviderScope(
    overrides: [
      accountStoreProvider.overrideWithValue(store),
      apiClientProvider.overrideWithValue(apiClient),
      githubOAuthServiceProvider
          .overrideWithValue(_StubGitHubOAuthService()),
      if (dio != null) authenticatedDioProvider.overrideWithValue(dio),
    ],
    child: const GoCodeApp(),
  );
}

Future<void> _seedActiveAccount(InMemoryAccountStore store) async {
  await store.upsert(
    const Account(
      userId: 'github:1234567',
      jwt: 'jwt.payload.sig',
      login: 'octocat',
    ),
  );
}

void main() {
  group('HomeScreen rendering', () {
    testWidgets(
        'shows title, status pill, avatar initials, and empty state when signed in',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final api = _StubApiClient(
        const PingResult(ok: true, statusCode: 200),
      );
      await tester.pumpWidget(_harness(store: store, apiClient: api));
      await tester.pumpAndSettle();

      // App bar brand — the GoCode wordmark image (semanticLabel 'GoCode').
      expect(find.bySemanticsLabel('GoCode'), findsWidgets);
      // The compact pill in the AppBar leading slot exposes "Online"
      // via its Tooltip + Semantics label (the visible widget is just
      // the colored dot — see ServerStatusPill(compact: true)).
      final tooltipsWithOnline = find.byWidgetPredicate(
        (w) => w is Tooltip && (w.message?.contains('Online') ?? false),
      );
      expect(tooltipsWithOnline, findsWidgets,
          reason: 'pill must expose Online via Tooltip.message');
      // Avatar initial: capital first letter of `login`.
      expect(find.text('O'), findsOneWidget);
      // Empty state body.
      expect(find.text('No chats yet'), findsOneWidget);
      // The pill actually ran the probe.
      expect(api.callCount, greaterThanOrEqualTo(1));
    });

    // GOCODE_HOME_UX §2.3 (tracker T02): the greeting header card shows a
    // time-of-day greeting with the account handle and a count subline.
    // The empty harness resolves to 0 chats / 0 projects, so we assert on
    // the handle + the (deterministic) count subline rather than the
    // time-dependent greeting word.
    testWidgets(
        'greeting card shows the account handle and the chat/project counts',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final api = _StubApiClient(
        const PingResult(ok: true, statusCode: 200),
      );
      await tester.pumpWidget(
        _harness(store: store, apiClient: api, dio: _stubDio()),
      );
      await tester.pumpAndSettle();

      // The card is present.
      expect(find.byKey(const ValueKey('home-greeting-card')), findsOneWidget);

      // Headline carries the active account's handle (login: octocat).
      final headline = find.byWidgetPredicate(
        (w) => w is Text && (w.data?.contains('@octocat') ?? false),
      );
      expect(headline, findsOneWidget,
          reason: 'greeting must include the @handle');

      // Subline: with the empty JSON stub there are no active chats and no
      // projects, so the counts read 0 / 0 (singular noun for 0? no — plural).
      expect(find.text('0 chats active  ·  0 projects'), findsOneWidget);
    });

    // T-FR-3 (PRD §2; AC-2): the empty state must expose a primary
    // "Browse projects" CTA — previously the only path to a project was
    // the small folder icon in the AppBar, which new users couldn't find.
    testWidgets(
        'empty state "Browse projects" CTA exists, is tappable, and routes '
        'to ProjectListScreen', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final api = _StubApiClient(
        const PingResult(ok: true, statusCode: 200),
      );
      await tester.pumpWidget(
        _harness(store: store, apiClient: api, dio: _stubDio()),
      );
      await tester.pumpAndSettle();

      // The CTA renders on the empty home and we are NOT yet on Projects.
      // GOCODE_CHAT_HOME_UX §2.7 demoted "Browse projects" to a secondary
      // OutlinedButton beneath the primary "Start new chat" CTA.
      final cta = find.widgetWithText(OutlinedButton, 'Browse projects');
      expect(cta, findsOneWidget);
      expect(find.byType(ProjectListScreen), findsNothing);

      // The empty state lives in a SingleChildScrollView; with the §2.4
      // "New chat" button now occupying the fixed chrome above the body, the
      // centered CTA can sit just below the 600px test viewport. Scroll it
      // into view (as a real user would) before tapping.
      await tester.ensureVisible(cta);
      await tester.pumpAndSettle();

      // Tapping it pushes ProjectListScreen.routeName.
      await tester.tap(cta);
      await tester.pumpAndSettle();

      expect(find.byType(ProjectListScreen), findsOneWidget,
          reason: 'CTA must push ProjectListScreen via its routeName');
    });

    // GOCODE_CHAT_HOME_UX §2.7: the bare/new-user empty state leads with a
    // primary "Start new chat" CTA that opens the new-chat picker (§2.5).
    testWidgets(
        'empty state "Start new chat" CTA routes to the new-chat picker',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final api = _StubApiClient(
        const PingResult(ok: true, statusCode: 200),
      );
      await tester.pumpWidget(
        _harness(store: store, apiClient: api, dio: _stubDio()),
      );
      await tester.pumpAndSettle();

      final cta = find.byKey(const ValueKey('home-empty-start-new-chat'));
      expect(cta, findsOneWidget);
      expect(find.byType(NewChatPickerScreen), findsNothing);

      await tester.ensureVisible(cta);
      await tester.pumpAndSettle();
      await tester.tap(cta);
      await tester.pumpAndSettle();

      expect(find.byType(NewChatPickerScreen), findsOneWidget,
          reason: 'Start new chat CTA must push NewChatPickerScreen');
    });

    // GOCODE_CHAT_HOME_UX §2.7 (O4): when notify is NOT yet configured
    // (connectedAgentCountProvider resolves to 0 — the empty `[]` stub),
    // the empty state ALSO surfaces a "Set up Notify" CTA.
    testWidgets(
        'empty state shows a "Set up Notify" CTA when notify is unconfigured',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final api = _StubApiClient(
        const PingResult(ok: true, statusCode: 200),
      );
      await tester.pumpWidget(
        _harness(store: store, apiClient: api, dio: _stubDio()),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('home-empty-setup-notify')),
        findsOneWidget,
        reason: 'zero connected agents → "Set up Notify" CTA must appear',
      );
    });

    // GOCODE_CHAT_HOME_UX §2.5: tapping the Home "New chat" button pushes
    // the new-chat picker page (the route registered in app.dart). The back
    // button then returns to Home.
    testWidgets('tapping the "New chat" button pushes the new-chat picker',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final api = _StubApiClient(
        const PingResult(ok: true, statusCode: 200),
      );
      await tester.pumpWidget(
        _harness(store: store, apiClient: api, dio: _stubDio()),
      );
      await tester.pumpAndSettle();

      // The button is present in the fixed home chrome and we are NOT yet on
      // the picker page.
      final newChatButton = find.byKey(HomeNewChatButton.buttonKey);
      expect(newChatButton, findsOneWidget);
      expect(find.byType(NewChatPickerScreen), findsNothing);

      await tester.tap(newChatButton);
      await tester.pumpAndSettle();

      expect(find.byType(NewChatPickerScreen), findsOneWidget,
          reason: 'New chat button must push NewChatPickerScreen via its '
              'routeName');
      expect(find.byKey(NewChatPickerScreen.screenKey), findsOneWidget);
    });

    // GOCODE_HOME_UX §2.4 (tracker T01): the home screen carries a
    // Material 3 NavigationBar with Home / Projects / Ralph / Settings
    // tabs. The Projects tab pushes ProjectListScreen.
    testWidgets(
        'home has a NavigationBar with Home/Projects/Ralph/Settings tabs',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final api = _StubApiClient(
        const PingResult(ok: true, statusCode: 200),
      );
      await tester.pumpWidget(
        _harness(store: store, apiClient: api, dio: _stubDio()),
      );
      await tester.pumpAndSettle();

      final navBar = find.byType(NavigationBar);
      expect(navBar, findsOneWidget);
      // The Autopilot (formerly "Ralph") destination was renamed display-side
      // in the unified-chat work — the route/identifier stays `ralph`.
      for (final label in const ['Home', 'Projects', 'Autopilot', 'Settings']) {
        expect(
          find.descendant(of: navBar, matching: find.text(label)),
          findsOneWidget,
          reason: 'NavigationBar must expose a "$label" destination',
        );
      }
    });

    testWidgets('tapping the Projects nav tab pushes ProjectListScreen',
        (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final api = _StubApiClient(
        const PingResult(ok: true, statusCode: 200),
      );
      await tester.pumpWidget(
        _harness(store: store, apiClient: api, dio: _stubDio()),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ProjectListScreen), findsNothing);

      // The "Projects" text only renders as the nav destination label on
      // the empty home, so tapping it drives the destination handler.
      await tester.tap(find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('Projects'),
      ));
      await tester.pumpAndSettle();

      expect(find.byType(ProjectListScreen), findsOneWidget,
          reason: 'Projects nav tab must push ProjectListScreen');
    });

    // T-C8b: the pill is now a tri-state derived from connectivity + server
    // reachability. With a live device link (the default in flutter_test — the
    // real connectivity plugin has no platform channel so the controller's
    // probe degrades to "online") but a FAILED server probe, the pill is AMBER
    // "Server unreachable" — RED "Offline" is reserved for a CONFIRMED-offline
    // device link (see connection_status_test.dart for the full truth table).
    testWidgets(
        'pill reports "Server unreachable" via tooltip when the probe fails '
        'but the device link is up', (tester) async {
      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final api = _StubApiClient(
        const PingResult(ok: false, message: 'Could not reach'),
      );
      await tester.pumpWidget(_harness(store: store, apiClient: api));
      await tester.pumpAndSettle();

      final tooltipsWithUnreachable = find.byWidgetPredicate(
        (w) =>
            w is Tooltip &&
            (w.message?.contains('Server unreachable') ?? false),
      );
      expect(tooltipsWithUnreachable, findsWidgets);
    });

    // Phase 0 of POCKETHANDS_NAV_OVERHAUL.md — guards against the W1
    // regression. The previous AppBar had 5 IconButtons + an avatar +
    // a full status pill + a title all competing in the title row +
    // actions, which overflowed by ~1px on 360dp viewports (visible in
    // the user-supplied screenshot 2026-05-27-home-appbar-overflow.png).
    // These three viewport tests would have caught that.
    for (final width in <double>[360, 412, 768]) {
      testWidgets('AppBar does not overflow on ${width.toInt()}dp viewport',
          (tester) async {
        tester.view.physicalSize = Size(width * 3, 800 * 3);
        tester.view.devicePixelRatio = 3.0;
        addTearDown(tester.view.reset);

        final store = InMemoryAccountStore();
        await _seedActiveAccount(store);
        final api = _StubApiClient(
          const PingResult(ok: true, statusCode: 200),
        );
        await tester.pumpWidget(_harness(store: store, apiClient: api));
        await tester.pumpAndSettle();

        // 1. No render exception (overflow asserts as a thrown error).
        expect(tester.takeException(), isNull);

        // 2. The brand wordmark image is present (the title is now the
        //    `GoCodeWordmark` image, semanticLabel 'GoCode', not Text).
        //    An Image scales to its height and never ellipsizes, so the
        //    old "not truncated" check is replaced by an existence check.
        expect(find.bySemanticsLabel('GoCode'), findsWidgets,
            reason: 'Brand wordmark must render on ${width.toInt()}dp');

        // 3. GOCODE_HOME_UX §2.2/§2.4: Projects moved OUT of the AppBar
        //    and into the bottom NavigationBar; Settings stays in the
        //    AppBar alongside the avatar. Scope the tooltip lookups to
        //    the AppBar so the NavigationBar's own destination tooltips
        //    (which also default to their labels) don't confuse the
        //    assertion.
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byTooltip('Projects'),
          ),
          findsNothing,
          reason: 'Projects IconButton must be gone from the AppBar',
        );
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byTooltip('Settings'),
          ),
          findsOneWidget,
          reason: 'Settings IconButton stays in the AppBar',
        );
        expect(find.byTooltip('LLM Profiles'), findsNothing,
            reason: 'LLM Profiles moved to Settings hub');
        expect(find.byTooltip('Agent Config Sync'), findsNothing,
            reason: 'Agent Config Sync moved to Settings hub');
        expect(find.byTooltip('Knowledge Store Health'), findsNothing,
            reason: 'Knowledge Store Health moved to Settings hub');
        expect(find.byTooltip('MCP Catalog'), findsNothing,
            reason: 'MCP Catalog moved to Settings hub');
      });
    }

    testWidgets(
        'signed-out users are redirected away from / to /onboarding',
        (tester) async {
      final store = InMemoryAccountStore();
      // Deliberately no upsert: no active account.
      final api = _StubApiClient(
        const PingResult(ok: true, statusCode: 200),
      );
      await tester.pumpWidget(_harness(store: store, apiClient: api));
      await tester.pumpAndSettle();

      // Wizard step 1 shows; HomeScreen does not. The welcome step now
      // leads with the GoCode wordmark image + a 'Welcome' heading.
      expect(find.text('Welcome'), findsOneWidget);
      expect(find.text('No chats yet'), findsNothing);
    });

    // GOCODE_CHAT_HOME_UX §2.7 (tracker:
    //   "Existing user sees the normal home (recent chats + search + 'New'),
    //    with NO Projects section.")
    //
    // The other §2.7 tests cover the bare/new-user EMPTY state (CTAs + no
    // chats). This is the complementary EXISTING-user path: a user WITH recent
    // chats must see the normal home chrome — recent chats + the search bar +
    // the "New chat" button — and the home BODY must carry NO Projects section
    // (no project rows, no "Browse all" row, no "Projects" body header). The
    // Projects TAB in the bottom nav is unaffected (it keeps its destination
    // label, which is why the "Projects" text assertion is scoped to HomeBody).
    testWidgets(
        'existing user (has chats) sees recent chats + search + New, with NO '
        'Projects section in the body', (tester) async {
      // Tall viewport so the whole home body lays out (the recent-chats
      // ListView would otherwise virtualise rows off-screen below the fold).
      tester.view.physicalSize = const Size(1200, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final api = _StubApiClient(
        const PingResult(ok: true, statusCode: 200),
      );

      // Three server chats → the existing-user (has-recents) home path.
      final chats = <AppConversation>[
        for (var i = 0; i < 3; i++)
          AppConversation(
            id: 'chat-$i',
            title: 'recent chat $i',
            lastUpdatedAt:
                DateTime.utc(2026, 6, 2, 12).subtract(Duration(hours: i)),
          ),
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            accountStoreProvider.overrideWithValue(store),
            apiClientProvider.overrideWithValue(api),
            githubOAuthServiceProvider
                .overrideWithValue(_StubGitHubOAuthService()),
            // Feed the home recents (and the Ralph strip's chat lookup) three
            // chats; everything else (repos, synced, /ralph/status) resolves to
            // a benign empty / 404 so no Projects render and the strip hides.
            appConversationsSearchProvider
                .overrideWith((ref, q) async => AppConversationsOk(chats)),
            // No projects — resolve the repos fan-out directly to an empty OK
            // (the real repository schedules a retry timer that would outlive
            // the widget tree and trip the pending-timer invariant).
            gitRepositoriesAllProvidersSearchProvider.overrideWith(
                (ref, q) async => GitRepositoriesOk(const [])),
            authenticatedDioProvider.overrideWithValue(
              Dio()
                ..httpClientAdapter = _RalphStatusAdapter(
                  _RalphReply.json(
                    404,
                    const <String, Object>{'detail': 'no active loop'},
                  ),
                ),
            ),
            // Keep the Ralph strip's poll effectively idle so pumpAndSettle
            // doesn't race a periodic timer.
            ralphStatusTilePollIntervalProvider
                .overrideWithValue(const Duration(days: 1)),
          ],
          child: const GoCodeApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Existing-user state: recent chats render (NOT the empty state).
      expect(find.byKey(const ValueKey('home-chat-chat-0')), findsOneWidget);
      expect(find.text('recent chat 0'), findsOneWidget);
      expect(find.text('No chats yet'), findsNothing);

      // The normal home chrome: search bar + "New chat" button are present.
      expect(find.byKey(HomeSearchBar.fieldKey), findsOneWidget);
      expect(find.byKey(HomeNewChatButton.buttonKey), findsOneWidget);

      // NO Projects section in the home body: no project rows, no "Browse all"
      // row.
      expect(find.byKey(const ValueKey('home-projects-browse-all')),
          findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey &&
              (w.key as ValueKey)
                  .value
                  .toString()
                  .startsWith('home-project-'),
        ),
        findsNothing,
        reason: 'no project rows should render in the has-chats home body',
      );

      // "Projects" survives ONLY as the bottom-nav destination label — never as
      // a home-body section header.
      expect(
        find.descendant(
          of: find.byType(HomeBody),
          matching: find.text('Projects'),
        ),
        findsNothing,
        reason: 'the Projects section header must be gone from the home body',
      );
    });

    // GOCODE_CHAT_HOME_UX §2.7 (tracker:
    //   "No regressions to greeting, Ralph strip, search, or notify cards.")
    //
    // The §2.7 home redesign only REMOVES the Projects section from the body —
    // it must NOT regress the rest of the home chrome. This test pumps the full
    // HomeScreen for an existing user (has a recent chat, a LIVE Ralph loop, and
    // zero connected agents) and asserts ALL FOUR pieces of chrome still render:
    //   • greeting card  (HomeGreetingCard — 'home-greeting-card')
    //   • Ralph strip    (HomeRalphStrip → RalphStatusTile, visible while a loop
    //                      is running)
    //   • search bar     (HomeSearchBar)
    //   • notify card    (NotifyHomeSetupCard — shown at 0 connected agents)
    testWidgets(
        'no regressions: greeting + Ralph strip + search + notify card all '
        'still render on the existing-user home', (tester) async {
      // Tall viewport so the whole stacked chrome lays out within the frame.
      tester.view.physicalSize = const Size(1200, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = InMemoryAccountStore();
      await _seedActiveAccount(store);
      final api = _StubApiClient(
        const PingResult(ok: true, statusCode: 200),
      );

      // One recent chat → existing-user (has-recents) home. The same chat is
      // the Ralph strip's "most recent" project context, and the dio adapter
      // returns a RUNNING /ralph/status for it so the strip's tile shows.
      final chats = <AppConversation>[
        AppConversation(
          id: 'chat-0',
          title: 'recent chat 0',
          lastUpdatedAt: DateTime.utc(2026, 6, 2, 12),
        ),
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            accountStoreProvider.overrideWithValue(store),
            apiClientProvider.overrideWithValue(api),
            githubOAuthServiceProvider
                .overrideWithValue(_StubGitHubOAuthService()),
            appConversationsSearchProvider
                .overrideWith((ref, q) async => AppConversationsOk(chats)),
            gitRepositoriesAllProvidersSearchProvider.overrideWith(
                (ref, q) async => GitRepositoriesOk(const [])),
            // RUNNING loop on the most-recent chat → the Ralph strip shows.
            authenticatedDioProvider.overrideWithValue(
              Dio()
                ..httpClientAdapter =
                    _RalphStatusAdapter(_RalphReply.json(200, _runningStatusJson)),
            ),
            ralphStatusTilePollIntervalProvider
                .overrideWithValue(const Duration(days: 1)),
            // Zero connected agents → the "Set up Notify" setup card shows.
            connectedAgentCountProvider.overrideWith((ref) async => 0),
            // In-memory dismiss store so the card never touches the
            // SharedPreferences platform channel under test (not dismissed).
            notifyHomeSetupDismissStoreProvider.overrideWithValue(
              InMemoryNotifyHomeSetupDismissStore(count: 0),
            ),
          ],
          child: const GoCodeApp(),
        ),
      );
      await tester.pumpAndSettle();

      // 1. Greeting card.
      expect(find.byKey(const ValueKey('home-greeting-card')), findsOneWidget,
          reason: 'greeting card must still render');

      // 2. Ralph strip (its tile is visible because the loop is running).
      expect(find.byKey(RalphStatusTile.tileKey), findsOneWidget,
          reason: 'Ralph strip tile must still render for a running loop');

      // 3. Search bar.
      expect(find.byKey(HomeSearchBar.fieldKey), findsOneWidget,
          reason: 'search bar must still render');

      // 4. Notify setup card (0 connected agents, not dismissed).
      expect(find.byKey(NotifyHomeSetupCard.cardKey), findsOneWidget,
          reason: 'notify setup card must still render at 0 agents');
    });
  });

  group('githubAvatarUrl / githubNumericIdFromUserId', () {
    test('extracts the numeric id from a github:<id> user id', () {
      expect(githubNumericIdFromUserId('github:1234567'), '1234567');
    });

    test('returns null for non-github prefixes', () {
      expect(githubNumericIdFromUserId('gitlab:1234567'), isNull);
      expect(githubNumericIdFromUserId('1234567'), isNull);
    });

    test('returns null for non-numeric suffixes', () {
      // Defends against a future auth provider minting `github:<handle>`.
      expect(githubNumericIdFromUserId('github:not-a-number'), isNull);
      expect(githubNumericIdFromUserId('github:'), isNull);
    });

    test('builds the avatars.githubusercontent.com URL with the size hint',
        () {
      final url = githubAvatarUrl('github:42', size: 120);
      expect(url, 'https://avatars.githubusercontent.com/u/42?s=120');
    });

    test('returns null when the user id is not a GitHub numeric id', () {
      expect(githubAvatarUrl('gitlab:42'), isNull);
    });
  });

  // GOCODE_HOME_UX §2.3 — the greeting card's pure helpers.
  group('greeting helpers', () {
    test('greetingForHour buckets the 24h clock per §2.3', () {
      // 5–11 → morning.
      for (final h in const [5, 8, 11]) {
        expect(greetingForHour(h), 'Good morning', reason: 'hour $h');
      }
      // 12–17 → afternoon.
      for (final h in const [12, 15, 17]) {
        expect(greetingForHour(h), 'Good afternoon', reason: 'hour $h');
      }
      // 18–23 and 0–4 → evening.
      for (final h in const [18, 21, 23, 0, 3, 4]) {
        expect(greetingForHour(h), 'Good evening', reason: 'hour $h');
      }
    });

    test('greetingEmojiForHour pairs the emoji with the same buckets', () {
      expect(greetingEmojiForHour(8), '☀️');
      expect(greetingEmojiForHour(15), '🌤️');
      expect(greetingEmojiForHour(22), '🌙');
      expect(greetingEmojiForHour(2), '🌙');
    });

    test('activeChatCount counts only running + awaitingInput', () {
      AppConversation conv(AppConversationStatus s) =>
          AppConversation(id: 's', title: 't', status: s);
      final chats = [
        conv(AppConversationStatus.running),
        conv(AppConversationStatus.awaitingInput),
        conv(AppConversationStatus.idle),
        conv(AppConversationStatus.paused),
        conv(AppConversationStatus.done),
        conv(AppConversationStatus.error),
        conv(AppConversationStatus.unknown),
      ];
      expect(activeChatCount(chats), 2);
      expect(activeChatCount(const <AppConversation>[]), 0);
    });
  });

  // GOCODE_HOME_UX §2.7 (tracker T03): the Ralph status strip sits between
  // the greeting card and the recent chats — visible only while a loop is
  // running, absent (zero height) otherwise.
  group('mostRecentChatProjectId (§2.7)', () {
    AppConversation conv(String id, {DateTime? at}) =>
        AppConversation(id: id, title: id, lastUpdatedAt: at);

    test('returns null when there are no chats', () {
      expect(mostRecentChatProjectId(const <AppConversation>[]), isNull);
    });

    test('picks the chat with the newest lastUpdatedAt', () {
      final chats = [
        conv('old', at: DateTime.utc(2026, 1, 1)),
        conv('newest', at: DateTime.utc(2026, 6, 2)),
        conv('mid', at: DateTime.utc(2026, 3, 15)),
      ];
      expect(mostRecentChatProjectId(chats), 'newest');
    });

    test('a chat with a timestamp beats timestamp-less rows', () {
      final chats = [
        conv('no-ts'),
        conv('has-ts', at: DateTime.utc(2026, 5, 1)),
      ];
      expect(mostRecentChatProjectId(chats), 'has-ts');
    });

    test('falls back to the first row when none carry a timestamp', () {
      final chats = [conv('first'), conv('second')];
      expect(mostRecentChatProjectId(chats), 'first');
    });
  });

  group('HomeRalphStrip rendering (§2.7)', () {
    AppConversationsResult oneChat() => AppConversationsOk(<AppConversation>[
          AppConversation(
            id: 'conv-1',
            title: 'auth refactor',
            lastUpdatedAt: DateTime.utc(2026, 6, 1),
          ),
        ]);

    Future<void> pumpStrip(
      WidgetTester tester, {
      required AppConversationsResult chats,
      required _RalphReply statusReply,
    }) async {
      final adapter = _RalphStatusAdapter(statusReply);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appConversationsSearchProvider
                .overrideWith((ref, q) async => chats),
            authenticatedDioProvider
                .overrideWithValue(Dio()..httpClientAdapter = adapter),
            // Pin the tile's poll to "effectively never" — observe only the
            // initial poll, no timer ticks racing the harness.
            ralphStatusTilePollIntervalProvider
                .overrideWithValue(const Duration(days: 1)),
          ],
          child: const MaterialApp(
            home: Scaffold(body: HomeRalphStrip()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // The tile mounts LATE (only after the chats future resolves), so its
      // first poll's Dio response settles a zero-duration timer right at the
      // pumpAndSettle boundary. One more pump flushes it before teardown's
      // pending-timer invariant check (the days-long periodic poll timer is
      // cancelled in dispose() and is tolerated meanwhile).
      await tester.pumpAndSettle();
    }

    testWidgets('shows the tile when the most-recent chat has a running loop',
        (tester) async {
      await pumpStrip(
        tester,
        chats: oneChat(),
        statusReply: _RalphReply.json(200, _runningStatusJson),
      );
      expect(find.byKey(RalphStatusTile.tileKey), findsOneWidget);
    });

    testWidgets('renders nothing when there are no chats (no project context)',
        (tester) async {
      await pumpStrip(
        tester,
        chats: AppConversationsOk(const <AppConversation>[]),
        statusReply: _RalphReply.json(200, _runningStatusJson),
      );
      expect(find.byKey(RalphStatusTile.tileKey), findsNothing);
    });

    testWidgets('hides the tile when the chat has no running loop (404)',
        (tester) async {
      await pumpStrip(
        tester,
        chats: oneChat(),
        statusReply: _RalphReply.json(
          404,
          const <String, Object>{'detail': 'no active loop'},
        ),
      );
      expect(find.byKey(RalphStatusTile.tileKey), findsNothing);
    });
  });
}

// ─── Ralph /status fixtures + adapter for the §2.7 strip tests ──────────

const Map<String, dynamic> _runningStatusJson = <String, dynamic>{
  'loop_id': 'openhandapp-20260601-000000',
  'status': 'running',
  'iter_current': 4,
  'iter_total_done': 3,
  'iter_total_failed': 0,
  'tracker_done': 3,
  'tracker_total': 12,
  'started_at': '2026-06-01T00:00:00.000Z',
  'last_commit_sha': 'abc1234',
  'last_commit_msg': 'wire the strip',
  'runtime_seconds': 600,
  'queue_pending_count': 0,
};

class _RalphReply {
  _RalphReply.json(this.statusCode, Object body)
      : bytes = utf8.encode(jsonEncode(body));
  final int statusCode;
  final List<int> bytes;
}

/// Returns [reply] for any `/ralph/status` GET and a benign `[]` for
/// everything else (so the strip's own chat fetch — if not overridden —
/// settles to empty instead of throwing flutter_test's HTTP 400).
class _RalphStatusAdapter implements HttpClientAdapter {
  _RalphStatusAdapter(this._reply);
  final _RalphReply _reply;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.path.endsWith('/ralph/status')) {
      return ResponseBody.fromBytes(
        _reply.bytes,
        _reply.statusCode,
        headers: const {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    }
    return ResponseBody.fromBytes(
      utf8.encode('[]'),
      200,
      headers: const {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
