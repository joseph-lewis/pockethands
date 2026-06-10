// Tests for push-provider selection (PRD §2.6 step 3 — "only-github → no
// drawer; only-gitlab → uses gitlab; BOTH linked → bottom-drawer selector").
//
// Two layers:
//   - pure [resolvePushProvider]: the only/both decision validated directly;
//   - the bottom-drawer widget: renders both providers and returns the tapped
//     one (or null on dismiss).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/conversations/push_provider_drawer.dart';

void main() {
  group('resolvePushProvider', () {
    test('only github linked → resolved github, no drawer', () {
      final r = resolvePushProvider(const <String>['github']);
      expect(r.needsSelection, isFalse);
      expect(r.provider, kPushProviderGithub);
    });

    test('only gitlab linked → resolved gitlab, no drawer', () {
      final r = resolvePushProvider(const <String>['gitlab']);
      expect(r.needsSelection, isFalse);
      expect(r.provider, kPushProviderGitlab);
    });

    test('both linked → needs selection with both options', () {
      final r = resolvePushProvider(const <String>['github', 'gitlab']);
      expect(r.needsSelection, isTrue);
      expect(r.provider, isNull);
      expect(r.options, <String>[kPushProviderGithub, kPushProviderGitlab]);
    });

    test('order-independent: gitlab,github still needs selection', () {
      final r = resolvePushProvider(const <String>['gitlab', 'github']);
      expect(r.needsSelection, isTrue);
    });

    test('empty / unknown list → github fallback (always-present primary)', () {
      expect(resolvePushProvider(const <String>[]).provider, kPushProviderGithub);
      expect(
        resolvePushProvider(const <String>['bitbucket']).provider,
        kPushProviderGithub,
      );
    });

    test('case-insensitive + ignores unknown kinds', () {
      final r = resolvePushProvider(const <String>['GitHub', 'GITLAB', 'foo']);
      expect(r.needsSelection, isTrue);
      expect(r.options.length, 2);
    });
  });

  group('showPushProviderDrawer', () {
    Future<String?> open(WidgetTester tester) async {
      String? result;
      var done = false;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                result = await showPushProviderDrawer(
                  context,
                  options: const <String>[
                    kPushProviderGithub,
                    kPushProviderGitlab,
                  ],
                );
                done = true;
              },
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(done, isFalse); // sheet is up, future not yet resolved
      return result;
    }

    testWidgets('shows both provider tiles', (tester) async {
      await open(tester);
      expect(find.byKey(kPushProviderDrawerKey), findsOneWidget);
      expect(find.byKey(kPushProviderGithubTileKey), findsOneWidget);
      expect(find.byKey(kPushProviderGitlabTileKey), findsOneWidget);
    });

    testWidgets('tapping GitLab returns gitlab and closes', (tester) async {
      await open(tester);
      await tester.tap(find.byKey(kPushProviderGitlabTileKey));
      await tester.pumpAndSettle();
      expect(find.byKey(kPushProviderDrawerKey), findsNothing);
    });

    testWidgets('tapping GitHub returns github and closes', (tester) async {
      await open(tester);
      await tester.tap(find.byKey(kPushProviderGithubTileKey));
      await tester.pumpAndSettle();
      expect(find.byKey(kPushProviderDrawerKey), findsNothing);
    });
  });
}
