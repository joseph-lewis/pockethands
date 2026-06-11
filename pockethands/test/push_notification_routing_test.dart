// Tests for D3.1 — push notification routing constants.
//
// The real routing logic lives in the private `_onPush` method of
// `_PushNotificationListenerState`, which can't be invoked directly from a
// test (it reads a live GoRouter off the provider and is keyed off widget
// state). These tests pin the route-name CONSTANTS that `_onPush` deep-links
// to, so a future rename of a screen's `routeName` that isn't mirrored here
// fails a clearly-named test. The end-to-end routing behaviour (each kind →
// the asserted screen) is exercised on the emulator (PRD §9) and by the
// guard tests that assert each constant matches its screen's `routeName`.

import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/services/push_notification_service.dart' as svc;

void main() {
  test('D3.1: ralph_completed/advanced/halted target the dashboard route', () {
    // ralph_completed, ralph_advanced, and ralph_halted all deep-link to the
    // Ralph dashboard (the monitoring page) per PRD §4.1.
    expect(svc.kRalphDashboardRouteName, 'ralph-dashboard');
  });

  test('D3.1: ralph_question targets the chat route', () {
    // ralph_question opens the conversation where the inline QuestionCard
    // renders (PRD §4.1 — the chat is the answer surface).
    expect(svc.kChatRouteName, 'chat');
  });

  test('D3.1: loop_completed/halted fall back to Home when no project', () {
    // External / local loops route to their project when known, else Home
    // (FUTURE: the local-loop summary screen, D5.3).
    expect(svc.kHomeRouteName, 'home');
  });

  test('D3.2: the ralph-progress deep-link constant exists', () {
    // D3.2 wired RalphProgressScreen.routeName into the router; the mirror
    // constant lets the deep-link router target it without a cyclic import.
    expect(svc.kRalphProgressRouteName, 'ralph-progress');
  });
}
