// Status of a community MCP submission. Mirrors the server-side
// enum in `openhands/server/mcp_community/models.py`. The string
// values MUST match what the server serializes — they're used
// directly in API payloads and JSON parsing.

enum SubmissionStatus {
  pending('pending'),
  approved('approved'),
  rejected('rejected'),
  withdrawn('withdrawn');

  const SubmissionStatus(this.wire);

  /// The exact string the server sends in JSON.
  final String wire;

  static SubmissionStatus fromWire(String value) {
    for (final s in SubmissionStatus.values) {
      if (s.wire == value) return s;
    }
    return SubmissionStatus.pending;
  }
}
