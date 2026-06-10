// Plain value type for an OpenHands "app-conversation" row returned by
// `GET /api/v1/app-conversations/search` (PRD §4.2, §7.3).
//
// Scope kept minimal — only the fields the ProjectDetailScreen renders
// today plus the canonical identifier (`id`) that ChatScreen (next
// tracker item) will need. Future fields (token counters, pending
// message count, etc.) can be added without breaking [fromJson] —
// unknown JSON keys are silently ignored.

import 'package:flutter/foundation.dart';

/// Coarse-grained agent status used to colour the row's status pill.
/// Mirrors the values reported by the server's `agent_state_change`
/// event (PRD §4.3) but folded down to what the list row needs to
/// render. `unknown` is the catch-all so the UI never crashes on a
/// new enum value the server adds later.
enum AppConversationStatus { idle, running, awaitingInput, paused, error, done, unknown }

/// Run type inferred from agent_kind / acp_server / origin fields.
/// Used to render a typed badge on Active Runs rows (PRD §5.2 T4.4).
enum AppConversationRunType {
  /// A Ralph/Homer autonomous loop.
  autopilot,
  /// A Cursor IDE-launched conversation.
  cursor,
  /// A Claude.app / Claude Code IDE-launched conversation.
  claude,
  /// An OpenCode IDE-launched conversation.
  opencode,
  /// A normal in-app GoCode chat (agent_kind == 'openhands').
  gocode,
  /// Unknown / unclassified.
  unknown,
}

@immutable
class AppConversation {
  const AppConversation({
    required this.id,
    required this.title,
    this.status = AppConversationStatus.unknown,
    this.model,
    this.selectedRepository,
    this.sandboxId,
    this.lastUpdatedAt,
    this.pendingMessageCount = 0,
    this.agentKind,
    this.acpServer,
    this.origin,
    this.raw,
  });

  /// UUID returned by the server — opaque to the client. The ChatScreen
  /// route (next tracker item) will use this as the path parameter for
  /// `/conversation/{id}/events/search` (PRD §4.3).
  final String id;

  /// Title shown in the list. Falls back to `"Untitled chat"` when the
  /// server returns null/empty — see [fromJson].
  final String title;

  /// Coarse agent status used to colour the row's status pill.
  final AppConversationStatus status;

  /// Display name of the active LLM profile, e.g. `"opus"`. May be
  /// null when the server hasn't reported it yet (sandbox still
  /// booting).
  final String? model;

  /// `owner/repo` this conversation was started against. Used by
  /// callers to confirm the row really matches the requested project.
  final String? selectedRepository;

  /// Server-assigned sandbox id. Multiple conversations can share a
  /// sandbox; we don't depend on this today but expose it for parity
  /// with the `sandbox_id__eq` filter referenced on the tracker.
  final String? sandboxId;

  /// Best-effort "last update" timestamp. Parsed lazily from any of
  /// `updated_at`, `last_event_at`, `created_at` — whichever the server
  /// returns. Used to render a relative time in the row subtitle.
  final DateTime? lastUpdatedAt;

  /// Number of queued user messages the agent hasn't picked up yet
  /// (PRD §7.3 "queued-message count badge"). Defaults to 0 when the
  /// server omits the field.
  final int pendingMessageCount;

  /// Agent kind from the server response (e.g. `"openhands"`, `"acp"`,
  /// `"ralph"`). Used to derive [runType].
  final String? agentKind;

  /// ACP server identifier from the server response (e.g. `"cursor"`,
  /// `"claude"`, `"opencode"`). Present for IDE-proxied conversations.
  final String? acpServer;

  /// Launch origin from the server response (e.g. `"ide-launch"`).
  /// Overlaps with ideLoops discovered via `/ralph/active`.
  final String? origin;

  /// Derived run type based on [agentKind], [acpServer], and [origin].
  /// Used to render the type badge on Active Runs rows (PRD §5.2 T4.4).
  AppConversationRunType get runType {
    // Autopilot: ralph/homer loop marker
    final kind = agentKind?.toLowerCase() ?? '';
    final acp = acpServer?.toLowerCase() ?? '';
    final orig = origin?.toLowerCase() ?? '';
    if (kind == 'ralph' || kind == 'homer' || orig.contains('autopilot')) {
      return AppConversationRunType.autopilot;
    }
    // IDE-proxied: use acpServer label
    if (acp.contains('cursor')) return AppConversationRunType.cursor;
    if (acp.contains('claude')) return AppConversationRunType.claude;
    if (acp.contains('opencode') || acp.contains('open_code')) {
      return AppConversationRunType.opencode;
    }
    // IDE-launched origin
    if (orig.contains('cursor')) return AppConversationRunType.cursor;
    if (orig.contains('claude')) return AppConversationRunType.claude;
    if (orig.contains('opencode') || orig.contains('open_code')) {
      return AppConversationRunType.opencode;
    }
    // Normal in-app chat
    if (kind == 'openhands' || kind.isEmpty) return AppConversationRunType.gocode;
    return AppConversationRunType.unknown;
  }

  /// The verbatim JSON map this row was decoded from (`null` when the
  /// instance was built directly via the constructor). [toJson] echoes
  /// this map unchanged so unknown/forward-compat server fields survive
  /// a cache round-trip losslessly (offline-cache PRD T-C2). Excluded
  /// from `==`/`hashCode` so two rows with identical typed fields stay
  /// equal regardless of their raw provenance.
  final Map<String, dynamic>? raw;

  /// Decode a single conversation row. Returns `null` when the row is
  /// missing its canonical identifier — we'd rather drop a malformed
  /// row than crash the whole list.
  static AppConversation? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'] ?? raw['conversation_id'] ?? raw['conversationId'];
    if (id is! String || id.isEmpty) return null;
    final rawTitle = raw['title'];
    // Replace generic server-generated "Conversation <hex5>" titles with a
    // friendlier label (PRD §5.2 T4.2). Pattern: "Conversation " + 1-8 hex chars.
    final genericTitleRe = RegExp(r'^Conversation [0-9a-f]{1,8}$', caseSensitive: false);
    String title;
    if (rawTitle is String && rawTitle.trim().isNotEmpty) {
      if (genericTitleRe.hasMatch(rawTitle.trim())) {
        // Use selected_repository as the fallback label if available;
        // otherwise use a readable "Untitled run" label.
        final repo = raw['selected_repository'] ?? raw['selectedRepository'];
        title = (repo is String && repo.trim().isNotEmpty)
            ? repo.trim()
            : 'Untitled run';
      } else {
        title = rawTitle.trim();
      }
    } else {
      title = 'Untitled chat';
    }
    // PRD §5.1 T4.3: the search response exposes `execution_status` /
    // `sandbox_status` but NOT `status`. Read execution_status first, then
    // sandbox_status, then the legacy `status` field as a final fallback.
    final status = _statusFromJson(raw['execution_status']) != AppConversationStatus.unknown
        ? _statusFromJson(raw['execution_status'])
        : _statusFromJson(raw['sandbox_status']) != AppConversationStatus.unknown
            ? _statusFromJson(raw['sandbox_status'])
            : _statusFromJson(raw['status']);
    // PRD §5.2 T4.4: read agent_kind / acp_server / origin for run-type badges.
    final agentKind = _stringOrNull(raw['agent_kind']) ?? _stringOrNull(raw['agentKind']);
    final acpServer = _stringOrNull(raw['acp_server']) ?? _stringOrNull(raw['acpServer']);
    final origin = _stringOrNull(raw['origin']);
    final model = _stringOrNull(raw['model']) ??
        _stringOrNull(raw['llm_model']) ??
        _stringOrNull(raw['profile_name']);
    final selectedRepository = _stringOrNull(raw['selected_repository']) ??
        _stringOrNull(raw['selectedRepository']);
    final sandboxId = _stringOrNull(raw['sandbox_id']) ??
        _stringOrNull(raw['sandboxId']);
    final lastUpdatedAt = _firstTimestamp(raw, const [
      'updated_at',
      'last_event_at',
      'last_updated_at',
      'created_at',
    ]);
    final pending = raw['pending_message_count'] ??
        raw['pendingMessageCount'] ??
        raw['queued_message_count'];
    final pendingMessageCount = pending is int
        ? pending
        : pending is num
            ? pending.toInt()
            : 0;
    return AppConversation(
      id: id,
      title: title,
      status: status,
      model: model,
      selectedRepository: selectedRepository,
      sandboxId: sandboxId,
      lastUpdatedAt: lastUpdatedAt,
      pendingMessageCount: pendingMessageCount,
      agentKind: agentKind,
      acpServer: acpServer,
      origin: origin,
      raw: Map<String, dynamic>.from(raw),
    );
  }

  /// Serialize back to a JSON map. Lossless + forward-compatible
  /// (offline-cache PRD T-C2): when this row carries its original
  /// decoded [raw] map we echo it verbatim so every server field —
  /// including ones this client doesn't model yet — survives the cache
  /// round-trip. For constructor-built rows (no [raw]) we synthesize a
  /// canonical map from the typed fields that [fromJson] decodes back to
  /// an equal instance.
  Map<String, dynamic> toJson() {
    if (raw != null) return Map<String, dynamic>.from(raw!);
    return <String, dynamic>{
      'id': id,
      'title': title,
      'status': _statusToWire(status),
      'model': model,
      'selected_repository': selectedRepository,
      'sandbox_id': sandboxId,
      'last_updated_at': lastUpdatedAt?.toIso8601String(),
      'pending_message_count': pendingMessageCount,
    };
  }

  /// Inverse of [_statusFromJson] for the synthesized-map path. Each
  /// token round-trips back to the same enum value; `unknown` emits the
  /// literal `'unknown'`, which falls through to [AppConversationStatus.unknown].
  static String _statusToWire(AppConversationStatus status) {
    switch (status) {
      case AppConversationStatus.idle:
        return 'idle';
      case AppConversationStatus.running:
        return 'running';
      case AppConversationStatus.awaitingInput:
        return 'awaiting_input';
      case AppConversationStatus.paused:
        return 'paused';
      case AppConversationStatus.error:
        return 'error';
      case AppConversationStatus.done:
        return 'done';
      case AppConversationStatus.unknown:
        return 'unknown';
    }
  }

  /// Decode a list of conversation rows from either:
  ///   - a bare JSON array, or
  ///   - a paginated `{ "items": [...] }` envelope (current OpenHands
  ///     shape — see PRD §4.2 `app-conversations/search`).
  /// Drops rows that fail [fromJson]; never throws.
  static List<AppConversation> listFromJson(Object? raw) {
    final List<dynamic> rows;
    if (raw is List) {
      rows = raw;
    } else if (raw is Map && raw['items'] is List) {
      rows = raw['items'] as List<dynamic>;
    } else if (raw is Map && raw['results'] is List) {
      rows = raw['results'] as List<dynamic>;
    } else {
      return const <AppConversation>[];
    }
    final out = <AppConversation>[];
    for (final row in rows) {
      final c = AppConversation.fromJson(row);
      if (c != null) out.add(c);
    }
    return out;
  }

  static AppConversationStatus _statusFromJson(Object? raw) {
    if (raw is! String) return AppConversationStatus.unknown;
    switch (raw.toLowerCase()) {
      case 'idle':
      case 'finished':
      case 'stopped':
        return AppConversationStatus.idle;
      case 'running':
      case 'in_progress':
        return AppConversationStatus.running;
      case 'awaiting_input':
      case 'awaiting_user_input':
      case 'awaiting_user_confirmation':
        return AppConversationStatus.awaitingInput;
      case 'paused':
        return AppConversationStatus.paused;
      case 'error':
      case 'errored':
      case 'failed':
        return AppConversationStatus.error;
      case 'done':
      case 'completed':
        return AppConversationStatus.done;
      default:
        return AppConversationStatus.unknown;
    }
  }

  static String? _stringOrNull(Object? raw) {
    if (raw is String && raw.isNotEmpty) return raw;
    return null;
  }

  static DateTime? _firstTimestamp(Map raw, List<String> keys) {
    for (final k in keys) {
      final v = raw[k];
      if (v is String && v.isNotEmpty) {
        final parsed = DateTime.tryParse(v);
        if (parsed != null) return parsed;
      } else if (v is int) {
        // Heuristic: treat values above year-2000 in ms as ms,
        // otherwise seconds. Keeps us tolerant of either convention.
        if (v > 1000000000000) {
          return DateTime.fromMillisecondsSinceEpoch(v);
        }
        if (v > 1000000000) {
          return DateTime.fromMillisecondsSinceEpoch(v * 1000);
        }
      }
    }
    return null;
  }

  @override
  bool operator ==(Object other) =>
      other is AppConversation &&
      other.id == id &&
      other.title == title &&
      other.status == status &&
      other.model == model &&
      other.selectedRepository == selectedRepository &&
      other.sandboxId == sandboxId &&
      other.lastUpdatedAt == lastUpdatedAt &&
      other.pendingMessageCount == pendingMessageCount &&
      other.agentKind == agentKind &&
      other.acpServer == acpServer &&
      other.origin == origin;

  @override
  int get hashCode => Object.hash(
        id,
        title,
        status,
        model,
        selectedRepository,
        sandboxId,
        lastUpdatedAt,
        pendingMessageCount,
        agentKind,
        acpServer,
        origin,
      );

  @override
  String toString() => 'AppConversation($id, $title, $status)';
}
