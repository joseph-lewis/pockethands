// The Flutter mirror of the canonical project-settings schema
// (GoCode Project Settings PRD §3 / T-A1 server `project_settings_schema.py`).
//
// This is the app-side mirror of the per-project settings blob. The server is
// the source of truth (it always returns a validated, fully-populated blob) but
// the parsing here is deliberately FORGIVING: a missing, null, or wrong-typed
// field falls back to the §3 default rather than throwing. That keeps an older
// app build (or a future server that adds a field) from crashing the settings
// screen — the same back-compat contract `notify_settings.dart`,
// `connect_agent`, and `knowledge_health` follow.
//
// The §3 blob has four top-level sub-objects plus `version`:
//   • `llm`         — per-project default-model overrides (all null = inherit).
//   • `git_publish` — the git-publish defaults PRD B reads (default branch,
//                     publish mode merge_push/create_pr [create_pr OFF by
//                     default], auto-on-finish OFF, protected-branch guard OFF).
//   • `notify`      — the GoCode Notify auto-push / stop-hook settings, REUSED
//                     from `notify_settings.dart` (single source of truth — we
//                     do NOT fork the Notify schema, PRD §3 / NG3).
//   • `push`        — Firebase phone-notification toggles (Autopilot finished/
//                     halted/question, chat reply) + optional quiet-hours.
//
// Writes are PARTIAL: the controller/screen build a small diff map (e.g.
// `{'git_publish': {'mode': 'create_pr'}}`) and PUT it; the server deep-merges
// it over the stored blob. `toJson()` here emits the FULL blob (round-trip /
// debug); per-field diffs are built by the controller, not by serialising the
// whole object.

import '../notify/notify_settings.dart';

/// Schema version stamped into a fresh project-settings blob (PRD §3).
const int kProjectSettingsVersion = 1;

/// Per-project default-LLM overrides (PRD §3 `llm` block). Each slot is the name
/// of an `LlmProfile` or `null` (= inherit the existing global UserSettings
/// value). Field names mirror the server `_LLM_KEYS`.
class ProjectLlmSettings {
  const ProjectLlmSettings({
    this.defaultProfile,
    this.defaultAutopilotProfile,
    this.autopilotOracleProfile,
    this.autopilotOraclePrimeProfile,
    this.autopilotWorkerProfile,
    this.sentinelReviewProfile,
  });

  final String? defaultProfile;
  final String? defaultAutopilotProfile;
  final String? autopilotOracleProfile;
  final String? autopilotOraclePrimeProfile;

  /// T20 — the autopilot per-task sub-agent ("worker") profile. Mirrors the
  /// server `_LLM_KEYS` `autopilot_worker_profile` slot (an `LlmProfile` name
  /// or `null` = inherit).
  final String? autopilotWorkerProfile;

  final String? sentinelReviewProfile;

  factory ProjectLlmSettings.fromJson(Object? json) {
    final m = json is Map ? json : const <String, dynamic>{};
    return ProjectLlmSettings(
      defaultProfile: _asNullableString(m['default_profile']),
      defaultAutopilotProfile: _asNullableString(m['default_autopilot_profile']),
      autopilotOracleProfile: _asNullableString(m['autopilot_oracle_profile']),
      autopilotOraclePrimeProfile:
          _asNullableString(m['autopilot_oracle_prime_profile']),
      autopilotWorkerProfile:
          _asNullableString(m['autopilot_worker_profile']),
      sentinelReviewProfile: _asNullableString(m['sentinel_review_profile']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'default_profile': defaultProfile,
        'default_autopilot_profile': defaultAutopilotProfile,
        'autopilot_oracle_profile': autopilotOracleProfile,
        'autopilot_oracle_prime_profile': autopilotOraclePrimeProfile,
        'autopilot_worker_profile': autopilotWorkerProfile,
        'sentinel_review_profile': sentinelReviewProfile,
      };

  ProjectLlmSettings copyWith({
    String? defaultProfile,
    bool clearDefaultProfile = false,
    String? defaultAutopilotProfile,
    bool clearDefaultAutopilotProfile = false,
    String? autopilotOracleProfile,
    bool clearAutopilotOracleProfile = false,
    String? autopilotOraclePrimeProfile,
    bool clearAutopilotOraclePrimeProfile = false,
    String? autopilotWorkerProfile,
    bool clearAutopilotWorkerProfile = false,
    String? sentinelReviewProfile,
    bool clearSentinelReviewProfile = false,
  }) =>
      ProjectLlmSettings(
        defaultProfile:
            clearDefaultProfile ? null : (defaultProfile ?? this.defaultProfile),
        defaultAutopilotProfile: clearDefaultAutopilotProfile
            ? null
            : (defaultAutopilotProfile ?? this.defaultAutopilotProfile),
        autopilotOracleProfile: clearAutopilotOracleProfile
            ? null
            : (autopilotOracleProfile ?? this.autopilotOracleProfile),
        autopilotOraclePrimeProfile: clearAutopilotOraclePrimeProfile
            ? null
            : (autopilotOraclePrimeProfile ?? this.autopilotOraclePrimeProfile),
        autopilotWorkerProfile: clearAutopilotWorkerProfile
            ? null
            : (autopilotWorkerProfile ?? this.autopilotWorkerProfile),
        sentinelReviewProfile: clearSentinelReviewProfile
            ? null
            : (sentinelReviewProfile ?? this.sentinelReviewProfile),
      );
}

/// Git publish mode (PRD §3.1). `merge_push` is the default — `create_pr` is OFF
/// by default. An unknown wire value falls back to [GitPublishMode.mergePush].
enum GitPublishMode {
  mergePush('merge_push'),
  createPr('create_pr');

  const GitPublishMode(this.wire);

  /// The wire/JSON value (snake_case), distinct from the Dart enum name.
  final String wire;

  static GitPublishMode fromWire(Object? raw, GitPublishMode fallback) {
    if (raw is String) {
      final t = raw.trim();
      for (final m in GitPublishMode.values) {
        if (m.wire == t) return m;
      }
    }
    return fallback;
  }
}

/// Git-publish defaults PRD B consumes (PRD §3 `git_publish` block, §3.1).
/// Defaults: `mode = merge_push` (Create PR OFF), `auto_on_finish = false`,
/// `allow_protected_branch = false`.
class GitPublishSettings {
  const GitPublishSettings({
    this.defaultBranch,
    this.mode = GitPublishMode.mergePush,
    this.autoOnFinish = false,
    this.allowProtectedBranch = false,
  });

  /// `null` = use the repo HEAD branch (PRD §3).
  final String? defaultBranch;
  final GitPublishMode mode;
  final bool autoOnFinish;
  final bool allowProtectedBranch;

  factory GitPublishSettings.fromJson(Object? json) {
    final m = json is Map ? json : const <String, dynamic>{};
    const d = GitPublishSettings();
    return GitPublishSettings(
      defaultBranch: _asNullableString(m['default_branch']),
      mode: GitPublishMode.fromWire(m['mode'], d.mode),
      autoOnFinish: _asBool(m['auto_on_finish'], d.autoOnFinish),
      allowProtectedBranch:
          _asBool(m['allow_protected_branch'], d.allowProtectedBranch),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'default_branch': defaultBranch,
        'mode': mode.wire,
        'auto_on_finish': autoOnFinish,
        'allow_protected_branch': allowProtectedBranch,
      };

  GitPublishSettings copyWith({
    String? defaultBranch,
    bool clearDefaultBranch = false,
    GitPublishMode? mode,
    bool? autoOnFinish,
    bool? allowProtectedBranch,
  }) =>
      GitPublishSettings(
        defaultBranch:
            clearDefaultBranch ? null : (defaultBranch ?? this.defaultBranch),
        mode: mode ?? this.mode,
        autoOnFinish: autoOnFinish ?? this.autoOnFinish,
        allowProtectedBranch: allowProtectedBranch ?? this.allowProtectedBranch,
      );
}

/// Phone-push quiet-hours window (PRD §3 `push.quiet_hours`). Distinct from the
/// Notify [QuietHours]: here a `null` object IS the disabled state, so there is
/// no `enabled` field — `push.quiet_hours == null` means "no quiet hours".
class PushQuietHours {
  const PushQuietHours({
    this.start = '23:00',
    this.end = '07:00',
    this.tz = 'America/Chicago',
  });

  /// Local wall-clock 24h "HH:mm" strings; kept raw so a malformed value
  /// round-trips untouched rather than being silently dropped.
  final String start;
  final String end;

  /// IANA tz, e.g. `America/Chicago`.
  final String tz;

  factory PushQuietHours.fromJson(Object? json) {
    final m = json is Map ? json : const <String, dynamic>{};
    const d = PushQuietHours();
    return PushQuietHours(
      start: _asString(m['start'], d.start),
      end: _asString(m['end'], d.end),
      tz: _asString(m['tz'], d.tz),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'start': start,
        'end': end,
        'tz': tz,
      };

  PushQuietHours copyWith({String? start, String? end, String? tz}) =>
      PushQuietHours(
        start: start ?? this.start,
        end: end ?? this.end,
        tz: tz ?? this.tz,
      );
}

/// Firebase phone-notification toggles (PRD §3 `push` block). All four event
/// toggles default ON; [quietHours] is `null` (no quiet hours) by default.
class PushSettings {
  const PushSettings({
    this.autopilotFinished = true,
    this.autopilotHalted = true,
    this.autopilotQuestion = true,
    this.chatReply = true,
    this.quietHours,
  });

  final bool autopilotFinished;
  final bool autopilotHalted;
  final bool autopilotQuestion;
  final bool chatReply;

  /// `null` = no quiet-hours window configured.
  final PushQuietHours? quietHours;

  factory PushSettings.fromJson(Object? json) {
    final m = json is Map ? json : const <String, dynamic>{};
    const d = PushSettings();
    final qh = m['quiet_hours'];
    return PushSettings(
      autopilotFinished: _asBool(m['autopilot_finished'], d.autopilotFinished),
      autopilotHalted: _asBool(m['autopilot_halted'], d.autopilotHalted),
      autopilotQuestion: _asBool(m['autopilot_question'], d.autopilotQuestion),
      chatReply: _asBool(m['chat_reply'], d.chatReply),
      quietHours: qh is Map ? PushQuietHours.fromJson(qh) : null,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'autopilot_finished': autopilotFinished,
        'autopilot_halted': autopilotHalted,
        'autopilot_question': autopilotQuestion,
        'chat_reply': chatReply,
        'quiet_hours': quietHours?.toJson(),
      };

  PushSettings copyWith({
    bool? autopilotFinished,
    bool? autopilotHalted,
    bool? autopilotQuestion,
    bool? chatReply,
    PushQuietHours? quietHours,
    bool clearQuietHours = false,
  }) =>
      PushSettings(
        autopilotFinished: autopilotFinished ?? this.autopilotFinished,
        autopilotHalted: autopilotHalted ?? this.autopilotHalted,
        autopilotQuestion: autopilotQuestion ?? this.autopilotQuestion,
        chatReply: chatReply ?? this.chatReply,
        quietHours: clearQuietHours ? null : (quietHours ?? this.quietHours),
      );
}

/// The full project-settings blob (PRD §3). Parsing is forgiving so an unknown
/// server shape degrades to defaults rather than crashing. The `notify`
/// sub-object reuses [NotifySettings] (single source of truth, PRD §3 / NG3).
class ProjectSettings {
  const ProjectSettings({
    this.version = kProjectSettingsVersion,
    this.llm = const ProjectLlmSettings(),
    this.gitPublish = const GitPublishSettings(),
    this.notify = const NotifySettings(),
    this.push = const PushSettings(),
  });

  final int version;
  final ProjectLlmSettings llm;
  final GitPublishSettings gitPublish;
  final NotifySettings notify;
  final PushSettings push;

  /// The authoritative default posture (PRD §3.1) — identical to the server's
  /// fresh blob: all LLM overrides inherit, Create-PR OFF, auto-publish OFF,
  /// protected-branch guard OFF, all push toggles ON, no push quiet hours.
  factory ProjectSettings.defaults() => const ProjectSettings();

  factory ProjectSettings.fromJson(Object? json) {
    final m = json is Map ? json : const <String, dynamic>{};
    return ProjectSettings(
      version: _asInt(m['version'], kProjectSettingsVersion),
      llm: ProjectLlmSettings.fromJson(m['llm']),
      gitPublish: GitPublishSettings.fromJson(m['git_publish']),
      notify: NotifySettings.fromJson(m['notify']),
      push: PushSettings.fromJson(m['push']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'version': version,
        'llm': llm.toJson(),
        'git_publish': gitPublish.toJson(),
        'notify': notify.toJson(),
        'push': push.toJson(),
      };

  ProjectSettings copyWith({
    int? version,
    ProjectLlmSettings? llm,
    GitPublishSettings? gitPublish,
    NotifySettings? notify,
    PushSettings? push,
  }) =>
      ProjectSettings(
        version: version ?? this.version,
        llm: llm ?? this.llm,
        gitPublish: gitPublish ?? this.gitPublish,
        notify: notify ?? this.notify,
        push: push ?? this.push,
      );
}

/// The `EffectiveSettingsResponse` envelope from `GET /api/v1/project-settings`
/// (server `EffectiveSettingsResponse`): the merged blob plus the dotted leaf
/// paths overridden at the repo scope (PRD §4.2 — overridden-vs-inherited).
class EffectiveProjectSettings {
  const EffectiveProjectSettings({
    required this.settings,
    this.overridden = const <String>{},
    this.repoKey,
    this.updatedAt,
    this.updatedBy = '',
  });

  final ProjectSettings settings;

  /// Dotted leaf paths (e.g. `git_publish.mode`, `notify.auto_push.enabled`)
  /// supplied by the per-repo override. A field NOT in this set is inherited
  /// from the global defaults. A [Set] for O(1) [isOverridden] lookups.
  final Set<String> overridden;

  final String? repoKey;
  final DateTime? updatedAt;
  final String updatedBy;

  /// Whether [dottedPath] (e.g. `git_publish.default_branch`) is overridden at
  /// the repo scope (vs inherited from global). The per-project screen uses this
  /// to render the "Inheriting global · Override" affordance per field.
  bool isOverridden(String dottedPath) => overridden.contains(dottedPath);

  factory EffectiveProjectSettings.fromJson(Object? json) {
    final m = json is Map ? json : const <String, dynamic>{};
    final raw = m['overridden'];
    final paths = <String>{
      if (raw is List)
        for (final p in raw)
          if (p is String) p,
    };
    return EffectiveProjectSettings(
      settings: ProjectSettings.fromJson(m['settings']),
      overridden: paths,
      repoKey: _asNullableString(m['repo_key']),
      updatedAt: _asDateTime(m['updated_at']),
      updatedBy: _asString(m['updated_by'], ''),
    );
  }
}

/// The `GlobalSettingsResponse` envelope from `GET/PUT
/// /api/v1/project-settings/global`: the global defaults blob + metadata.
class GlobalProjectSettings {
  const GlobalProjectSettings({
    required this.settings,
    this.updatedAt,
    this.updatedBy = '',
  });

  final ProjectSettings settings;
  final DateTime? updatedAt;
  final String updatedBy;

  factory GlobalProjectSettings.fromJson(Object? json) {
    final m = json is Map ? json : const <String, dynamic>{};
    return GlobalProjectSettings(
      settings: ProjectSettings.fromJson(m['settings']),
      updatedAt: _asDateTime(m['updated_at']),
      updatedBy: _asString(m['updated_by'], ''),
    );
  }
}

/// One per-repo override row — `ProjectOverrideInfo` from `GET/PUT
/// /api/v1/project-settings/projects[/{repo_key}]` (PRD §4.2).
///
/// `overrides` holds ONLY the subset of §3 keys that differ from the global
/// blob, kept as a raw map so a partial blob survives the round-trip untouched.
class ProjectSettingsOverride {
  const ProjectSettingsOverride({
    required this.repoKey,
    required this.repoLabel,
    this.overrides = const <String, dynamic>{},
    this.updatedAt,
    this.updatedBy = '',
  });

  final String repoKey;
  final String repoLabel;
  final Map<String, dynamic> overrides;
  final DateTime? updatedAt;
  final String updatedBy;

  factory ProjectSettingsOverride.fromJson(Object? json) {
    final m = json is Map ? json : const <String, dynamic>{};
    final rawOverrides = m['overrides'];
    return ProjectSettingsOverride(
      repoKey: _asString(m['repo_key'], ''),
      repoLabel: _asString(m['repo_label'], ''),
      overrides: rawOverrides is Map
          ? Map<String, dynamic>.from(rawOverrides)
          : const <String, dynamic>{},
      updatedAt: _asDateTime(m['updated_at']),
      updatedBy: _asString(m['updated_by'], ''),
    );
  }
}

// --------------------------------------------------------------------------
// Forgiving coercion helpers — a wrong type or missing key yields the default
// rather than throwing (back-compat contract, mirrors `notify_settings.dart`).
// --------------------------------------------------------------------------

bool _asBool(Object? v, bool fallback) => v is bool ? v : fallback;

int _asInt(Object? v, int fallback) {
  if (v is int) return v;
  if (v is double) return v.toInt();
  if (v is String) return int.tryParse(v.trim()) ?? fallback;
  return fallback;
}

String _asString(Object? v, String fallback) => v is String ? v : fallback;

String? _asNullableString(Object? v) => v is String ? v : null;

DateTime? _asDateTime(Object? v) =>
    v is String ? DateTime.tryParse(v)?.toLocal() : null;
