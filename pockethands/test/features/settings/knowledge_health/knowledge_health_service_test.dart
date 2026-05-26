// Parser tests for the knowledge-health response model (T-KH-F1).
//
// The headline contract (PRD §1.4, §5.A): a v1-shape response from the
// old (v20) server MUST parse without crashing, and a v2-shape response
// from the new (v21) server MUST populate the added fields. Renamed
// mempalace keys are read under both their v1 and v2 names.

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/settings/knowledge_health/knowledge_health_service.dart';

void main() {
  group('KnowledgeHealthService.parseReportForTest', () {
    test('T-KH-F2: v1-shape response parses without crashing', () {
      // Exactly the shape image v20 emits: no schema_version, no mode,
      // no schema_detected; v1 mempalace key names.
      final body = <String, dynamic>{
        'checked_iso': '2026-05-27T09:00:00Z',
        'obsidian': {
          'vault_path': '/mnt/c/Users/MVRAdmin/Documents/Obsidian/JoeDefault',
          'vault_size_mb': 0.0,
          'obsidian_app_reachable': false,
          'last_write_iso': null,
          'backup_count': 0,
          'newest_backup_iso': null,
        },
        'mempalace': {
          'palace_path': '/home/claude/openhands-mcp/mempalace-data',
          'db_size_mb': 0.0,
          'total_drawers': 0,
          'last_drawer_added_iso': null,
          'last_mine_age_hours': null,
          'mining_warning': 'very stale: mempalace DB unreadable',
        },
      };

      final report = KnowledgeHealthService.parseReportForTest(body);

      // Defaults to 1 when schema_version is absent (back-compat).
      expect(report.schemaVersion, 1);
      expect(report.checkedIso, '2026-05-27T09:00:00Z');
      // v1 omits the mode key entirely → null (NOT unknown).
      expect(report.obsidian.mode, isNull);
      expect(report.obsidian.reachable, isNull);
      expect(report.obsidian.summary, isNull);
      expect(report.obsidian.obsidianAppReachable, false);
      // v1 mempalace key names still read.
      expect(report.mempalace.schemaDetected, isNull);
      expect(report.mempalace.wingCount, isNull);
      expect(report.mempalace.totalDrawers, 0);
      expect(report.mempalace.miningWarning,
          'very stale: mempalace DB unreadable');
    });

    test('v2-shape response populates the added fields', () {
      final body = <String, dynamic>{
        'schema_version': 2,
        'checked_iso': '2026-05-27T09:00:00Z',
        'obsidian': {
          'mode': 'local_only',
          'reachable': true,
          'summary': 'Obsidian vault lives on your Mac (not on the server).',
          'vault_path': null,
          'vault_size_mb': null,
          'last_write_iso': null,
          'obsidian_app_reachable': null,
          'backup_count': null,
          'newest_backup_iso': null,
        },
        'mempalace': {
          'schema_detected': 'chroma',
          'db_path': '/home/claude/openhands-mcp/mempalace-data/chroma.sqlite3',
          'db_size_mb': 22.3,
          'drawer_count': 1457,
          'wing_count': 4,
          'last_added_iso': '2026-05-27T03:00:00Z',
          'age_hours': 6.0,
          'warning': null,
        },
      };

      final report = KnowledgeHealthService.parseReportForTest(body);

      expect(report.schemaVersion, 2);
      expect(report.obsidian.mode, KnowledgeHealthObsidianMode.localOnly);
      expect(report.obsidian.reachable, true);
      expect(report.obsidian.summary, contains('lives on your Mac'));
      // local_only omits vault stats → null (renders as "—", not "0 MB").
      expect(report.obsidian.vaultSizeMb, isNull);
      expect(report.obsidian.obsidianAppReachable, isNull);
      // v2 mempalace fields, incl. renamed keys.
      expect(report.mempalace.schemaDetected, 'chroma');
      expect(report.mempalace.wingCount, 4);
      expect(report.mempalace.totalDrawers, 1457); // from drawer_count
      expect(report.mempalace.dbSizeMb, 22.3);
      expect(report.mempalace.lastDrawerAddedIso, '2026-05-27T03:00:00Z');
      expect(report.mempalace.lastMineAgeHours, 6.0);
      expect(report.mempalace.miningWarning, isNull);
    });

    test('unrecognised obsidian mode string → unknown variant', () {
      final body = <String, dynamic>{
        'schema_version': 2,
        'obsidian': {'mode': 'something_new_from_the_future'},
        'mempalace': {'schema_detected': 'unknown'},
      };

      final report = KnowledgeHealthService.parseReportForTest(body);

      expect(report.obsidian.mode, KnowledgeHealthObsidianMode.unknown);
      expect(report.mempalace.schemaDetected, 'unknown');
    });

    test('missing obsidian/mempalace blocks tolerated (no crash, all null)',
        () {
      final report = KnowledgeHealthService.parseReportForTest(
        <String, dynamic>{'checked_iso': '2026-05-27T09:00:00Z'},
      );

      expect(report.schemaVersion, 1);
      expect(report.obsidian.mode, isNull);
      expect(report.obsidian.vaultSizeMb, isNull);
      expect(report.mempalace.totalDrawers, isNull);
      expect(report.mempalace.schemaDetected, isNull);
    });
  });

  group('KnowledgeHealthObsidianMode.fromWire', () {
    test('maps known wire values', () {
      expect(KnowledgeHealthObsidianMode.fromWire('local_only'),
          KnowledgeHealthObsidianMode.localOnly);
      expect(KnowledgeHealthObsidianMode.fromWire('server_mounted'),
          KnowledgeHealthObsidianMode.serverMounted);
      expect(KnowledgeHealthObsidianMode.fromWire('mac_tailscale_probe'),
          KnowledgeHealthObsidianMode.macTailscaleProbe);
    });

    test('non-string and unrecognised → unknown', () {
      expect(KnowledgeHealthObsidianMode.fromWire(null),
          KnowledgeHealthObsidianMode.unknown);
      expect(KnowledgeHealthObsidianMode.fromWire(42),
          KnowledgeHealthObsidianMode.unknown);
      expect(KnowledgeHealthObsidianMode.fromWire('nope'),
          KnowledgeHealthObsidianMode.unknown);
    });
  });
}
