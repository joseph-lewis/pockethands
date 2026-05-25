// Dataclass for a single community MCP submission returned by the
// server (`/api/users/me/mcp-community/submissions/...` and the
// admin endpoints). Tolerant of missing optional fields so a half-
// populated payload still parses.

import 'package:flutter/foundation.dart';

import 'submission_status.dart';

@immutable
class CommunitySubmission {
  const CommunitySubmission({
    required this.id,
    required this.name,
    required this.status,
    required this.yamlBody,
    required this.submittedAt,
    this.submitterUserSafeId,
    this.reviewedAt,
    this.reviewerUserSafeId,
    this.reviewNotes,
    this.description,
  });

  /// Server-assigned submission id (UUID).
  final String id;

  /// MCP `name` field extracted from the YAML body. Convenience copy
  /// so the list views don't have to re-parse YAML on every render.
  final String name;

  final SubmissionStatus status;

  /// Raw YAML the user submitted. Server is authoritative.
  final String yamlBody;

  /// ISO-8601 UTC. The server always returns this.
  final String submittedAt;

  /// Owning user — only populated on the admin endpoints (the user-
  /// scoped endpoints omit it since it's always the caller).
  final String? submitterUserSafeId;

  final String? reviewedAt;
  final String? reviewerUserSafeId;

  /// Review notes — rejection reason or approval comment.
  final String? reviewNotes;

  /// Optional description, surfaced separately so list views can show
  /// a one-liner without parsing YAML. May be null if the server
  /// chose not to send it.
  final String? description;

  bool get isPending => status == SubmissionStatus.pending;

  static CommunitySubmission fromJson(Map<dynamic, dynamic> json) {
    return CommunitySubmission(
      id: (json['id'] as String?) ?? '',
      name: (json['name'] as String?) ?? '',
      status: SubmissionStatus.fromWire(
        (json['status'] as String?) ?? 'pending',
      ),
      yamlBody: (json['yaml_body'] as String?) ?? '',
      submittedAt: (json['submitted_at'] as String?) ?? '',
      submitterUserSafeId: json['submitter_user_safe_id'] as String?,
      reviewedAt: json['reviewed_at'] as String?,
      reviewerUserSafeId: json['reviewer_user_safe_id'] as String?,
      reviewNotes: json['review_notes'] as String?,
      description: json['description'] as String?,
    );
  }

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'id': id,
      'name': name,
      'status': status.wire,
      'yaml_body': yamlBody,
      'submitted_at': submittedAt,
      if (submitterUserSafeId != null)
        'submitter_user_safe_id': submitterUserSafeId,
      if (reviewedAt != null) 'reviewed_at': reviewedAt,
      if (reviewerUserSafeId != null)
        'reviewer_user_safe_id': reviewerUserSafeId,
      if (reviewNotes != null) 'review_notes': reviewNotes,
      if (description != null) 'description': description,
    };
  }

  @override
  bool operator ==(Object other) {
    return other is CommunitySubmission &&
        other.id == id &&
        other.name == name &&
        other.status == status &&
        other.yamlBody == yamlBody &&
        other.submittedAt == submittedAt &&
        other.submitterUserSafeId == submitterUserSafeId &&
        other.reviewedAt == reviewedAt &&
        other.reviewerUserSafeId == reviewerUserSafeId &&
        other.reviewNotes == reviewNotes &&
        other.description == description;
  }

  @override
  int get hashCode => Object.hash(
        id,
        name,
        status,
        yamlBody,
        submittedAt,
        submitterUserSafeId,
        reviewedAt,
        reviewerUserSafeId,
        reviewNotes,
        description,
      );
}
