// JSON round-trip + tolerance tests for `CommunitySubmission`. See
// PRD §5.1 — these are pure dataclass tests, no Flutter binding
// needed.

import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/mcp_community/models/community_submission.dart';
import 'package:pockethands/features/settings/mcp_community/models/submission_status.dart';

void main() {
  group('CommunitySubmission.fromJson', () {
    test('parses a complete server payload', () {
      final json = <String, dynamic>{
        'id': 'sub-1',
        'name': 'my-cool-mcp',
        'status': 'pending',
        'yaml_body': 'name: my-cool-mcp\n',
        'submitted_at': '2026-05-25T17:00:00Z',
        'submitter_user_safe_id': 'joseph-lewis',
        'reviewed_at': null,
        'reviewer_user_safe_id': null,
        'review_notes': null,
        'description': 'A nifty MCP.',
      };
      final s = CommunitySubmission.fromJson(json);
      expect(s.id, 'sub-1');
      expect(s.name, 'my-cool-mcp');
      expect(s.status, SubmissionStatus.pending);
      expect(s.yamlBody, 'name: my-cool-mcp\n');
      expect(s.submittedAt, '2026-05-25T17:00:00Z');
      expect(s.submitterUserSafeId, 'joseph-lewis');
      expect(s.reviewedAt, isNull);
      expect(s.description, 'A nifty MCP.');
      expect(s.isPending, isTrue);
    });

    test('tolerates a sparse payload (missing optional fields)', () {
      final s = CommunitySubmission.fromJson(<String, dynamic>{
        'id': 'sub-2',
        'name': 'minimal',
        'status': 'approved',
        'yaml_body': 'name: minimal\n',
        'submitted_at': '2026-05-25T17:00:00Z',
      });
      expect(s.status, SubmissionStatus.approved);
      expect(s.submitterUserSafeId, isNull);
      expect(s.reviewNotes, isNull);
      expect(s.description, isNull);
      expect(s.isPending, isFalse);
    });

    test('falls back to pending on an unknown status string', () {
      final s = CommunitySubmission.fromJson(<String, dynamic>{
        'id': 'sub-3',
        'name': 'weird',
        'status': 'flarble',
        'yaml_body': '',
        'submitted_at': '',
      });
      expect(s.status, SubmissionStatus.pending);
    });

    test('falls back to empty strings when required fields are missing', () {
      final s = CommunitySubmission.fromJson(const <String, dynamic>{});
      expect(s.id, '');
      expect(s.name, '');
      expect(s.yamlBody, '');
      expect(s.submittedAt, '');
      expect(s.status, SubmissionStatus.pending);
    });
  });

  group('CommunitySubmission.toJson', () {
    test('round-trips through fromJson without loss', () {
      const original = CommunitySubmission(
        id: 'sub-4',
        name: 'round-trip',
        status: SubmissionStatus.rejected,
        yamlBody: 'name: round-trip\n',
        submittedAt: '2026-05-25T17:00:00Z',
        submitterUserSafeId: 'iworkr',
        reviewedAt: '2026-05-25T17:05:00Z',
        reviewerUserSafeId: 'admin',
        reviewNotes: 'duplicate of existing MCP',
        description: 'short desc',
      );
      final json = original.toJson();
      final copy = CommunitySubmission.fromJson(json);
      expect(copy, equals(original));
      expect(copy.hashCode, equals(original.hashCode));
    });

    test('omits null optionals from the JSON map', () {
      const minimal = CommunitySubmission(
        id: 'sub-5',
        name: 'm',
        status: SubmissionStatus.withdrawn,
        yamlBody: '',
        submittedAt: '2026-05-25T17:00:00Z',
      );
      final json = minimal.toJson();
      expect(json.containsKey('reviewed_at'), isFalse);
      expect(json.containsKey('reviewer_user_safe_id'), isFalse);
      expect(json.containsKey('review_notes'), isFalse);
      expect(json.containsKey('submitter_user_safe_id'), isFalse);
      expect(json.containsKey('description'), isFalse);
      expect(json['status'], 'withdrawn');
    });
  });

  group('SubmissionStatus.fromWire', () {
    test('maps every known wire value', () {
      expect(SubmissionStatus.fromWire('pending'), SubmissionStatus.pending);
      expect(SubmissionStatus.fromWire('approved'), SubmissionStatus.approved);
      expect(SubmissionStatus.fromWire('rejected'), SubmissionStatus.rejected);
      expect(
        SubmissionStatus.fromWire('withdrawn'),
        SubmissionStatus.withdrawn,
      );
    });

    test('defaults to pending for unknown values', () {
      expect(SubmissionStatus.fromWire(''), SubmissionStatus.pending);
      expect(SubmissionStatus.fromWire('???'), SubmissionStatus.pending);
    });
  });
}
