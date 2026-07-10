// T5 — the Install Hub row state machine (PRD §4 / C2). These are pure unit
// tests against [computeInstallRowState] — no drift/live database required —
// covering the four states and their precedence:
//   installing > updateAvailable > installed > installable.

import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/install_hub/install_manifest_service.dart';
import 'package:pockethands/features/install_hub/install_row_state.dart';

InstalledTarget _installed({String? slug, String status = 'live'}) =>
    InstalledTarget(
      accountId: 'acct-1',
      repoFullName: 'owner/repo',
      target: 'web',
      slug: slug,
      url: null,
      packageId: null,
      lastDeployedAt: null,
      expiresAt: null,
      status: status,
    );

void main() {
  group('computeInstallRowState', () {
    test('nothing installed, nothing running → installable', () {
      final state = computeInstallRowState(
        hasRunningJob: false,
        installed: null,
      );
      expect(state, InstallRowState.installable);
    });

    test('a running job → installing, regardless of installed state', () {
      final state = computeInstallRowState(
        hasRunningJob: true,
        installed: _installed(slug: 'my-app'),
      );
      expect(state, InstallRowState.installing);
    });

    test('installed with matching ref → installed (Open)', () {
      final state = computeInstallRowState(
        hasRunningJob: false,
        installed: _installed(slug: 'build-42'),
        manifestRef: 'build-42',
      );
      expect(state, InstallRowState.installed);
    });

    test('installed with no manifestRef comparison → installed (Open)', () {
      final state = computeInstallRowState(
        hasRunningJob: false,
        installed: _installed(slug: 'build-42'),
        manifestRef: null,
      );
      expect(state, InstallRowState.installed);
    });

    test('installed but manifest ref differs → updateAvailable', () {
      final state = computeInstallRowState(
        hasRunningJob: false,
        installed: _installed(slug: 'build-42'),
        manifestRef: 'build-43',
      );
      expect(state, InstallRowState.updateAvailable);
    });

    test('running job wins over updateAvailable too', () {
      final state = computeInstallRowState(
        hasRunningJob: true,
        installed: _installed(slug: 'build-42'),
        manifestRef: 'build-43',
      );
      expect(state, InstallRowState.installing);
    });
  });

  group('InstallRowKey', () {
    test('equality + hashCode are field-based', () {
      const a = InstallRowKey(
        repoFullName: 'owner/repo',
        kind: InstallTargetKind.apk,
        flavourKey: 'prod',
        moduleDir: 'app',
        manifestRef: 'r1',
      );
      const b = InstallRowKey(
        repoFullName: 'owner/repo',
        kind: InstallTargetKind.apk,
        flavourKey: 'prod',
        moduleDir: 'app',
        manifestRef: 'r1',
      );
      const c = InstallRowKey(
        repoFullName: 'owner/repo',
        kind: InstallTargetKind.apk,
        flavourKey: 'dev',
        moduleDir: 'app',
        manifestRef: 'r1',
      );

      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a == c, isFalse);
    });

    test('driftTarget maps apk→apk and web→web', () {
      const apkKey = InstallRowKey(
        repoFullName: 'owner/repo',
        kind: InstallTargetKind.apk,
      );
      const webKey = InstallRowKey(
        repoFullName: 'owner/repo',
        kind: InstallTargetKind.web,
      );
      expect(apkKey.driftTarget, 'apk');
      expect(webKey.driftTarget, 'web');
    });
  });
}
