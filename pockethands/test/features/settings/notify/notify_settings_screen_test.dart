// Widget tests for [NotifySettingsScreen] (Notify settings surface,
// GOCODE_NOTIFY_ENHANCEMENT PRD §5.2 / T-A3).
//
// Scope for T-A3: the status header (health dot + "Send test push") and the
// auto-push group — master switch with a FIRST-ENABLE CONFIRMATION dialog
// (PRD §0.5), the default-branch picker, the branch guard ("allow main/master")
// with a warning subtitle, and the commit-message-mode picker. The later groups
// (what-gets-notified, quiet hours, connected machines, chat chip) are T-A4..A7.
//
// Driven against an in-memory [NotifySettingsService] injected via a Riverpod
// override of [notifySettingsServiceProvider], mirroring the T-A2 controller
// test. We never tap "Send test push" here (it reaches the live push service);
// its presence is asserted structurally.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/notify/notify_settings.dart';
import 'package:pockethands/features/settings/notify/notify_settings_screen.dart';
import 'package:pockethands/features/settings/notify/notify_settings_service.dart';

/// In-memory `NotifySettingsService` — returns canned load/update results and
/// records the diffs the screen's controller PUT, so each test can assert on
/// the minimal partial diff without any wire.
class _FakeNotifyService extends NotifySettingsService {
  _FakeNotifyService() : super(dio: Dio());

  NotifySettingsLoad getResult = NotifySettingsLoadOk(
    NotifySettingsResult(settings: NotifySettings.defaults()),
  );
  NotifySettingsLoad updateResult = NotifySettingsLoadOk(
    NotifySettingsResult(settings: NotifySettings.defaults()),
  );
  final List<Map<String, dynamic>> sentDiffs = <Map<String, dynamic>>[];

  @override
  Future<NotifySettingsLoad> getSettings({
    required String baseUrl,
    String? repoKey,
    String? repoLabel,
    CancelToken? cancelToken,
  }) async =>
      getResult;

  @override
  Future<NotifySettingsLoad> updateSettings({
    required String baseUrl,
    required Map<String, dynamic> diff,
    String updatedBy = 'app',
    CancelToken? cancelToken,
  }) async {
    sentDiffs.add(diff);
    return updateResult;
  }
}

NotifySettingsLoadOk _ok(
  NotifySettings settings, {
  String updatedBy = 'app',
  DateTime? updatedAt,
}) {
  return NotifySettingsLoadOk(
    NotifySettingsResult(
      settings: settings,
      updatedBy: updatedBy,
      updatedAt: updatedAt,
    ),
  );
}

Future<void> _pump(WidgetTester tester, _FakeNotifyService fake) async {
  // A tall surface so the whole single-scroll screen (now several groups deep)
  // is laid out without any item falling outside the ListView's cache extent —
  // otherwise off-screen tiles aren't built and `find.byKey` returns nothing.
  tester.view.physicalSize = const Size(1400, 4000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        notifySettingsServiceProvider.overrideWithValue(fake),
      ],
      child: const MaterialApp(home: NotifySettingsScreen()),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('loads: status header + auto-push off, reveal hidden',
      (tester) async {
    final fake = _FakeNotifyService();
    await _pump(tester, fake);

    expect(find.byKey(const ValueKey('notify-status-card')), findsOneWidget);
    expect(find.byKey(const ValueKey('notify-health-dot')), findsOneWidget);
    expect(
        find.byKey(const ValueKey('notify-test-push-button')), findsOneWidget);

    // Auto-push master switch is present and OFF; revealed children hidden.
    final sw = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('notify-autopush-switch')));
    expect(sw.value, false);
    expect(find.byKey(const ValueKey('notify-branch-tile')), findsNothing);
    expect(find.byKey(const ValueKey('notify-allow-protected-switch')),
        findsNothing);
    expect(find.byKey(const ValueKey('notify-commit-mode-tile')), findsNothing);
  });

  testWidgets('enabling auto-push shows the first-enable confirmation; '
      'cancel does NOT persist', (tester) async {
    final fake = _FakeNotifyService();
    await _pump(tester, fake);

    await tester.tap(find.byKey(const ValueKey('notify-autopush-switch')));
    await tester.pumpAndSettle();

    // Confirmation dialog appears.
    expect(find.byKey(const ValueKey('notify-confirm-enable-dialog')),
        findsOneWidget);

    // Cancel → no PUT, switch stays off.
    await tester.tap(find.byKey(const ValueKey('notify-confirm-enable-cancel')));
    await tester.pumpAndSettle();
    expect(fake.sentDiffs, isEmpty);
    final sw = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('notify-autopush-switch')));
    expect(sw.value, false);
  });

  testWidgets('confirming the dialog enables auto-push and reveals the group',
      (tester) async {
    final fake = _FakeNotifyService()
      ..updateResult = _ok(
        NotifySettings.defaults().copyWith(
          autoPush: const AutoPushSettings(enabled: true),
        ),
      );
    await _pump(tester, fake);

    await tester.tap(find.byKey(const ValueKey('notify-autopush-switch')));
    await tester.pumpAndSettle();
    await tester.tap(
        find.byKey(const ValueKey('notify-confirm-enable-confirm')));
    await tester.pumpAndSettle();

    // The minimal leaf diff was PUT.
    expect(fake.sentDiffs.single, <String, dynamic>{
      'auto_push': <String, dynamic>{'enabled': true},
    });

    // Reveal: branch tile, branch guard, commit-message picker now shown.
    expect(find.byKey(const ValueKey('notify-branch-tile')), findsOneWidget);
    expect(find.byKey(const ValueKey('notify-allow-protected-switch')),
        findsOneWidget);
    expect(
        find.byKey(const ValueKey('notify-commit-mode-tile')), findsOneWidget);
  });

  testWidgets('disabling auto-push persists immediately (no dialog)',
      (tester) async {
    final fake = _FakeNotifyService()
      ..getResult = _ok(
        NotifySettings.defaults().copyWith(
          autoPush: const AutoPushSettings(enabled: true),
        ),
      )
      ..updateResult = _ok(NotifySettings.defaults());
    await _pump(tester, fake);

    await tester.tap(find.byKey(const ValueKey('notify-autopush-switch')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('notify-confirm-enable-dialog')),
        findsNothing);
    expect(fake.sentDiffs.single, <String, dynamic>{
      'auto_push': <String, dynamic>{'enabled': false},
    });
  });

  testWidgets('branch guard toggle sends only the allow_protected leaf',
      (tester) async {
    final fake = _FakeNotifyService()
      ..getResult = _ok(
        NotifySettings.defaults().copyWith(
          autoPush: const AutoPushSettings(enabled: true),
        ),
      )
      ..updateResult = _ok(
        NotifySettings.defaults().copyWith(
          autoPush:
              const AutoPushSettings(enabled: true, allowProtected: true),
        ),
      );
    await _pump(tester, fake);

    await tester
        .tap(find.byKey(const ValueKey('notify-allow-protected-switch')));
    await tester.pumpAndSettle();

    expect(fake.sentDiffs.single, <String, dynamic>{
      'auto_push': <String, dynamic>{'allow_protected': true},
    });
  });

  testWidgets('default-branch tile: entering a name + Save sends the branch',
      (tester) async {
    final fake = _FakeNotifyService()
      ..getResult = _ok(
        NotifySettings.defaults().copyWith(
          autoPush: const AutoPushSettings(enabled: true),
        ),
      );
    await _pump(tester, fake);

    await tester.tap(find.byKey(const ValueKey('notify-branch-tile')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('notify-branch-field')), 'dev');
    await tester.tap(find.byKey(const ValueKey('notify-branch-save')));
    await tester.pumpAndSettle();

    expect(fake.sentDiffs.single, <String, dynamic>{
      'auto_push': <String, dynamic>{'default_branch': 'dev'},
    });
  });

  testWidgets('default-branch tile: "use current branch" clears to null',
      (tester) async {
    final fake = _FakeNotifyService()
      ..getResult = _ok(
        NotifySettings.defaults().copyWith(
          autoPush:
              const AutoPushSettings(enabled: true, defaultBranch: 'dev'),
        ),
      );
    await _pump(tester, fake);

    await tester.tap(find.byKey(const ValueKey('notify-branch-tile')));
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey('notify-branch-use-current')));
    await tester.pumpAndSettle();

    expect(fake.sentDiffs.single, <String, dynamic>{
      'auto_push': <String, dynamic>{'default_branch': null},
    });
  });

  testWidgets('commit-message picker sends the chosen mode', (tester) async {
    final fake = _FakeNotifyService()
      ..getResult = _ok(
        NotifySettings.defaults().copyWith(
          autoPush: const AutoPushSettings(enabled: true),
        ),
      );
    await _pump(tester, fake);

    await tester.tap(find.byKey(const ValueKey('notify-commit-mode-tile')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('notify-commit-mode-sheet')),
        findsOneWidget);

    await tester
        .tap(find.byKey(const ValueKey('notify-commit-mode-deterministic')));
    await tester.pumpAndSettle();

    expect(fake.sentDiffs.single, <String, dynamic>{
      'commit_message': <String, dynamic>{'mode': 'deterministic'},
    });
  });

  // ------------------------------------------------------------------------
  // T-A4: What gets notified (per-kind + min-duration) + quiet hours.
  // ------------------------------------------------------------------------

  testWidgets('what-gets-notified renders all five kind toggles',
      (tester) async {
    final fake = _FakeNotifyService();
    await _pump(tester, fake);

    for (final k in <String>[
      'finished',
      'error',
      'awaiting_input',
      'loop_completed',
      'loop_halted',
    ]) {
      expect(find.byKey(ValueKey('notify-kind-$k')), findsOneWidget,
          reason: 'kind toggle $k should render');
    }
    // Defaults: every kind on.
    final finished = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('notify-kind-finished')));
    expect(finished.value, true);
  });

  testWidgets('toggling a kind PUTs the FULL kinds block with that flag flipped',
      (tester) async {
    final fake = _FakeNotifyService();
    await _pump(tester, fake);

    await tester.tap(find.byKey(const ValueKey('notify-kind-finished')));
    await tester.pumpAndSettle();

    // A single self-contained kinds diff (all five flags, finished now false).
    expect(fake.sentDiffs.single, <String, dynamic>{
      'kinds': <String, dynamic>{
        'finished': false,
        'error': true,
        'awaiting_input': true,
        'loop_completed': true,
        'loop_halted': true,
      },
    });
  });

  testWidgets('min-duration tile opens the picker and a preset sends the leaf',
      (tester) async {
    final fake = _FakeNotifyService();
    await _pump(tester, fake);

    await tester.tap(find.byKey(const ValueKey('notify-min-duration-tile')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('notify-min-duration-sheet')),
        findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('notify-min-duration-30')));
    await tester.pumpAndSettle();

    expect(fake.sentDiffs.single, <String, dynamic>{
      'min_duration_seconds': 30,
    });
  });

  testWidgets('min-duration custom dialog parses and sends the entered seconds',
      (tester) async {
    final fake = _FakeNotifyService();
    await _pump(tester, fake);

    await tester.tap(find.byKey(const ValueKey('notify-min-duration-tile')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('notify-min-duration-custom')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('notify-min-duration-custom-dialog')),
        findsOneWidget);
    await tester.enterText(
        find.byKey(const ValueKey('notify-min-duration-custom-field')), '45');
    await tester.tap(find.byKey(const ValueKey('notify-min-duration-custom-save')));
    await tester.pumpAndSettle();

    expect(fake.sentDiffs.single, <String, dynamic>{
      'min_duration_seconds': 45,
    });
  });

  testWidgets('quiet hours: off by default, time tiles hidden', (tester) async {
    final fake = _FakeNotifyService();
    await _pump(tester, fake);

    final sw = tester.widget<SwitchListTile>(
        find.byKey(const ValueKey('notify-quiet-hours-switch')));
    expect(sw.value, false);
    expect(find.byKey(const ValueKey('notify-quiet-start-tile')), findsNothing);
    expect(find.byKey(const ValueKey('notify-quiet-end-tile')), findsNothing);
  });

  testWidgets('enabling quiet hours PUTs the enabled leaf and reveals the tiles',
      (tester) async {
    final fake = _FakeNotifyService()
      ..updateResult = _ok(
        NotifySettings.defaults().copyWith(
          quietHours: const QuietHours(enabled: true),
        ),
      );
    await _pump(tester, fake);

    await tester.tap(find.byKey(const ValueKey('notify-quiet-hours-switch')));
    await tester.pumpAndSettle();

    expect(fake.sentDiffs.single, <String, dynamic>{
      'quiet_hours': <String, dynamic>{'enabled': true},
    });
    expect(
        find.byKey(const ValueKey('notify-quiet-start-tile')), findsOneWidget);
    expect(find.byKey(const ValueKey('notify-quiet-end-tile')), findsOneWidget);
    expect(find.byKey(const ValueKey('notify-quiet-tz-tile')), findsOneWidget);
  });

  testWidgets('start time picker: confirming PUTs the full quiet_hours block',
      (tester) async {
    final fake = _FakeNotifyService()
      ..getResult = _ok(
        NotifySettings.defaults().copyWith(
          quietHours: const QuietHours(enabled: true),
        ),
      );
    await _pump(tester, fake);

    await tester.tap(find.byKey(const ValueKey('notify-quiet-start-tile')));
    await tester.pumpAndSettle();

    // The time picker is showing; confirm at the initial time (23:00 default).
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();

    expect(fake.sentDiffs, hasLength(1));
    final diff = fake.sentDiffs.single;
    expect(diff.containsKey('quiet_hours'), true);
    final qh = diff['quiet_hours'] as Map<String, dynamic>;
    expect(qh['start'], '23:00');
    expect(qh['end'], '07:00');
    expect(qh['enabled'], true);
  });

  testWidgets('unauthorized load shows the error banner', (tester) async {
    final fake = _FakeNotifyService()
      ..getResult = const NotifySettingsLoadUnauthorized();
    await _pump(tester, fake);

    expect(find.byKey(const ValueKey('notify-error-banner')), findsOneWidget);
  });

  testWidgets('footer surfaces "last changed from"', (tester) async {
    final fake = _FakeNotifyService()
      ..getResult = _ok(
        NotifySettings.defaults(),
        updatedBy: 'cli:MacBook',
        updatedAt: DateTime.now().subtract(const Duration(minutes: 2)),
      );
    await _pump(tester, fake);

    final footer = tester.widget<Text>(
        find.byKey(const ValueKey('notify-changed-from')));
    expect(footer.data, contains('MacBook'));
  });
}
