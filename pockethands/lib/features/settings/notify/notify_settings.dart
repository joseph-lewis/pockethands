// The Flutter mirror of the canonical Notify settings schema
// (GOCODE_NOTIFY_ENHANCEMENT PRD §3.4 / T-A1).
//
// This is ONE of three mirrors of the same blob:
//   • server validator — `.pockethands-patches/v0/openhands/server/push/`
//   • TS CLI            — `tools/gocode-notify/src/settings.ts`
//   • Flutter app       — THIS file
//
// The server is the source of truth and always returns a validated, fully
// populated blob, but the parsing here is deliberately FORGIVING: a missing,
// null, or wrong-typed field falls back to the §3.4 default rather than
// throwing. That keeps an older app build (or a future server that adds a
// field) from crashing the settings screen — the same back-compat contract
// the `connect_agent` and `knowledge_health` parsers follow.
//
// Writes are PARTIAL: the screen/controller (T-A2/T-A3+) build a small diff
// map (e.g. `{'auto_push': {'enabled': true}}`) and PUT it; the server
// deep-merges it over the stored blob. `toJson()` here emits the FULL blob
// (used for round-trip/debug); per-field diffs are built by the controller,
// not by serialising the whole object.

/// Schema version stamped into a fresh settings blob (PRD §3.4).
const int kNotifySettingsVersion = 1;

/// Per-kind notification toggles (PRD §3.4, D5).
class NotifyKindToggles {
  const NotifyKindToggles({
    this.finished = true,
    this.error = true,
    this.awaitingInput = true,
    this.loopCompleted = true,
    this.loopHalted = true,
  });

  final bool finished;
  final bool error;
  final bool awaitingInput;
  final bool loopCompleted;
  final bool loopHalted;

  factory NotifyKindToggles.fromJson(Object? json) {
    final m = json is Map ? json : const <String, dynamic>{};
    const d = NotifyKindToggles();
    return NotifyKindToggles(
      finished: _asBool(m['finished'], d.finished),
      error: _asBool(m['error'], d.error),
      awaitingInput: _asBool(m['awaiting_input'], d.awaitingInput),
      loopCompleted: _asBool(m['loop_completed'], d.loopCompleted),
      loopHalted: _asBool(m['loop_halted'], d.loopHalted),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'finished': finished,
        'error': error,
        'awaiting_input': awaitingInput,
        'loop_completed': loopCompleted,
        'loop_halted': loopHalted,
      };

  NotifyKindToggles copyWith({
    bool? finished,
    bool? error,
    bool? awaitingInput,
    bool? loopCompleted,
    bool? loopHalted,
  }) =>
      NotifyKindToggles(
        finished: finished ?? this.finished,
        error: error ?? this.error,
        awaitingInput: awaitingInput ?? this.awaitingInput,
        loopCompleted: loopCompleted ?? this.loopCompleted,
        loopHalted: loopHalted ?? this.loopHalted,
      );
}

/// Quiet-hours DND window (PRD §3.4, D5). `enabled == false` → off.
class QuietHours {
  const QuietHours({
    this.enabled = false,
    this.start = '23:00',
    this.end = '07:00',
    this.tz = 'America/Chicago',
  });

  final bool enabled;

  /// Local wall-clock 24h "HH:mm" strings (PRD §3.4). Kept as raw strings so a
  /// malformed value round-trips untouched rather than being silently dropped.
  final String start;
  final String end;

  /// IANA tz, e.g. `America/Chicago`. The client sends its own tz; the server
  /// stores it verbatim.
  final String tz;

  factory QuietHours.fromJson(Object? json) {
    final m = json is Map ? json : const <String, dynamic>{};
    const d = QuietHours();
    return QuietHours(
      enabled: _asBool(m['enabled'], d.enabled),
      start: _asString(m['start'], d.start),
      end: _asString(m['end'], d.end),
      tz: _asString(m['tz'], d.tz),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'enabled': enabled,
        'start': start,
        'end': end,
        'tz': tz,
      };

  QuietHours copyWith({
    bool? enabled,
    String? start,
    String? end,
    String? tz,
  }) =>
      QuietHours(
        enabled: enabled ?? this.enabled,
        start: start ?? this.start,
        end: end ?? this.end,
        tz: tz ?? this.tz,
      );
}

/// Auto-push-to-git safety posture (PRD §3.4, §0.5). OFF by default; the branch
/// guard (`allowProtected == false`) blocks main/master; no force-push ever.
class AutoPushSettings {
  const AutoPushSettings({
    this.enabled = false,
    this.defaultBranch,
    this.allowProtected = false,
    this.remote = 'origin',
    this.skipGitHooks = false,
  });

  final bool enabled;

  /// `null` = use the current checked-out branch (PRD §2.4).
  final String? defaultBranch;
  final bool allowProtected;
  final String remote;
  final bool skipGitHooks;

  factory AutoPushSettings.fromJson(Object? json) {
    final m = json is Map ? json : const <String, dynamic>{};
    const d = AutoPushSettings();
    return AutoPushSettings(
      enabled: _asBool(m['enabled'], d.enabled),
      defaultBranch: _asNullableString(m['default_branch']),
      allowProtected: _asBool(m['allow_protected'], d.allowProtected),
      remote: _asString(m['remote'], d.remote),
      skipGitHooks: _asBool(m['skip_git_hooks'], d.skipGitHooks),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'enabled': enabled,
        'default_branch': defaultBranch,
        'allow_protected': allowProtected,
        'remote': remote,
        'skip_git_hooks': skipGitHooks,
      };

  AutoPushSettings copyWith({
    bool? enabled,
    String? defaultBranch,
    bool clearDefaultBranch = false,
    bool? allowProtected,
    String? remote,
    bool? skipGitHooks,
  }) =>
      AutoPushSettings(
        enabled: enabled ?? this.enabled,
        defaultBranch:
            clearDefaultBranch ? null : (defaultBranch ?? this.defaultBranch),
        allowProtected: allowProtected ?? this.allowProtected,
        remote: remote ?? this.remote,
        skipGitHooks: skipGitHooks ?? this.skipGitHooks,
      );
}

/// How the auto-push commit message is generated (PRD §3.4, §2.3).
enum CommitMessageMode {
  /// AI with deterministic fallback.
  auto,

  /// AI only (still falls back deterministically if the local model fails).
  ai,

  /// Skip AI entirely — deterministic template.
  deterministic;

  static CommitMessageMode fromName(Object? raw, CommitMessageMode fallback) {
    if (raw is String) {
      for (final m in CommitMessageMode.values) {
        if (m.name == raw.trim()) return m;
      }
    }
    return fallback;
  }
}

class CommitMessageSettings {
  const CommitMessageSettings({
    this.mode = CommitMessageMode.auto,
    this.command,
    this.maxDiffBytes = 61440,
  });

  final CommitMessageMode mode;

  /// Optional explicit local summariser command (e.g. `claude -p`). `null` =
  /// auto-detect from the agent source (PRD §2.3).
  final String? command;
  final int maxDiffBytes;

  factory CommitMessageSettings.fromJson(Object? json) {
    final m = json is Map ? json : const <String, dynamic>{};
    const d = CommitMessageSettings();
    return CommitMessageSettings(
      mode: CommitMessageMode.fromName(m['mode'], d.mode),
      command: _asNullableString(m['command']),
      maxDiffBytes: _asInt(m['max_diff_bytes'], d.maxDiffBytes),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'mode': mode.name,
        'command': command,
        'max_diff_bytes': maxDiffBytes,
      };

  CommitMessageSettings copyWith({
    CommitMessageMode? mode,
    String? command,
    bool clearCommand = false,
    int? maxDiffBytes,
  }) =>
      CommitMessageSettings(
        mode: mode ?? this.mode,
        command: clearCommand ? null : (command ?? this.command),
        maxDiffBytes: maxDiffBytes ?? this.maxDiffBytes,
      );
}

/// Branded native desktop-notification prefs (GOCODE_NOTIFY_DESKTOP PRD §3).
/// ON by default — installing the CLI opts the computer into local banners,
/// controlled by the SAME server-synced blob as the phone push so a toggle here
/// flips the computer banner too. `enabled == false` silences the local banner
/// without touching the phone push.
class DesktopSettings {
  const DesktopSettings({
    this.enabled = true,
    this.sound = true,
  });

  final bool enabled;
  final bool sound;

  factory DesktopSettings.fromJson(Object? json) {
    final m = json is Map ? json : const <String, dynamic>{};
    const d = DesktopSettings();
    return DesktopSettings(
      enabled: _asBool(m['enabled'], d.enabled),
      sound: _asBool(m['sound'], d.sound),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'enabled': enabled,
        'sound': sound,
      };

  DesktopSettings copyWith({
    bool? enabled,
    bool? sound,
  }) =>
      DesktopSettings(
        enabled: enabled ?? this.enabled,
        sound: sound ?? this.sound,
      );
}

/// The full Notify settings blob (PRD §3.4). Parsing is forgiving so that an
/// unknown server shape degrades to defaults rather than crashing.
class NotifySettings {
  const NotifySettings({
    this.version = kNotifySettingsVersion,
    this.kinds = const NotifyKindToggles(),
    this.minDurationSeconds = 0,
    this.quietHours = const QuietHours(),
    this.autoPush = const AutoPushSettings(),
    this.commitMessage = const CommitMessageSettings(),
    this.desktop = const DesktopSettings(),
  });

  final int version;
  final NotifyKindToggles kinds;

  /// 0 = notify always; else only when the turn ran ≥ N seconds (PRD §3.4).
  final int minDurationSeconds;
  final QuietHours quietHours;
  final AutoPushSettings autoPush;
  final CommitMessageSettings commitMessage;
  final DesktopSettings desktop;

  /// Conservative defaults — identical to the server/CLI fresh blob (§3.4).
  factory NotifySettings.defaults() => const NotifySettings();

  factory NotifySettings.fromJson(Object? json) {
    final m = json is Map ? json : const <String, dynamic>{};
    const d = NotifySettings();
    return NotifySettings(
      version: _asInt(m['version'], kNotifySettingsVersion),
      kinds: NotifyKindToggles.fromJson(m['kinds']),
      minDurationSeconds:
          _asInt(m['min_duration_seconds'], d.minDurationSeconds),
      quietHours: QuietHours.fromJson(m['quiet_hours']),
      autoPush: AutoPushSettings.fromJson(m['auto_push']),
      commitMessage: CommitMessageSettings.fromJson(m['commit_message']),
      desktop: DesktopSettings.fromJson(m['desktop']),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'version': version,
        'kinds': kinds.toJson(),
        'min_duration_seconds': minDurationSeconds,
        'quiet_hours': quietHours.toJson(),
        'auto_push': autoPush.toJson(),
        'commit_message': commitMessage.toJson(),
        'desktop': desktop.toJson(),
      };

  NotifySettings copyWith({
    int? version,
    NotifyKindToggles? kinds,
    int? minDurationSeconds,
    QuietHours? quietHours,
    AutoPushSettings? autoPush,
    CommitMessageSettings? commitMessage,
    DesktopSettings? desktop,
  }) =>
      NotifySettings(
        version: version ?? this.version,
        kinds: kinds ?? this.kinds,
        minDurationSeconds: minDurationSeconds ?? this.minDurationSeconds,
        quietHours: quietHours ?? this.quietHours,
        autoPush: autoPush ?? this.autoPush,
        commitMessage: commitMessage ?? this.commitMessage,
        desktop: desktop ?? this.desktop,
      );
}

/// The `NotifySettingsResponse` envelope returned by `GET`/`PUT
/// /notify/settings` (server `NotifySettingsResponse`): the merged blob plus
/// the "last changed from / when" metadata the footer surfaces (PRD §3.6).
class NotifySettingsResult {
  const NotifySettingsResult({
    required this.settings,
    this.updatedAt,
    this.updatedBy = '',
  });

  final NotifySettings settings;

  /// When the blob was last written (server-side). `null` if never written
  /// (a fresh user reading defaults) or unparseable.
  final DateTime? updatedAt;

  /// `'app'` | `'cli:<label>'` — drives the "changed from your MacBook 2m ago"
  /// footer (PRD §3.6).
  final String updatedBy;

  factory NotifySettingsResult.fromJson(Object? json) {
    final m = json is Map ? json : const <String, dynamic>{};
    return NotifySettingsResult(
      settings: NotifySettings.fromJson(m['settings']),
      updatedAt: _asDateTime(m['updated_at']),
      updatedBy: _asString(m['updated_by'], ''),
    );
  }
}

/// One per-repo override row — `ProjectOverrideInfo` from
/// `GET/PUT /notify/settings/projects[/{repo_key}]` (PRD §3.3).
///
/// `overrides` holds ONLY the subset of §3.4 keys that differ from the global
/// blob (most commonly `auto_push.enabled` + `auto_push.default_branch`), kept
/// as a raw map so a partial blob survives the round-trip untouched. Convenience
/// getters surface the two fields the per-project UI cares about.
class NotifyProjectOverride {
  const NotifyProjectOverride({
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

  /// Whether this repo overrides `auto_push.enabled`, and to what — `null` when
  /// the override doesn't touch that key (falls back to the global value).
  bool? get autoPushEnabled {
    final ap = overrides['auto_push'];
    if (ap is Map && ap.containsKey('enabled')) {
      final v = ap['enabled'];
      if (v is bool) return v;
    }
    return null;
  }

  /// The overridden push branch, or `null` when this repo doesn't override it.
  String? get branch {
    final ap = overrides['auto_push'];
    if (ap is Map) {
      final v = ap['default_branch'];
      if (v is String && v.trim().isNotEmpty) return v.trim();
    }
    return null;
  }

  factory NotifyProjectOverride.fromJson(Object? json) {
    final m = json is Map ? json : const <String, dynamic>{};
    final rawOverrides = m['overrides'];
    return NotifyProjectOverride(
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

/// One connected machine — `KeyInfo` from `GET /notify/keys` /
/// `PATCH /notify/keys/{id}` (PRD §3.3). The Notify settings screen renames
/// these inline; the existing `connect_agent` screen lists/revokes them.
class NotifyKey {
  const NotifyKey({
    required this.id,
    required this.label,
    this.createdAt,
    this.lastUsedAt,
  });

  final String id;
  final String label;
  final DateTime? createdAt;
  final DateTime? lastUsedAt;

  factory NotifyKey.fromJson(Object? json) {
    final m = json is Map ? json : const <String, dynamic>{};
    return NotifyKey(
      id: _asString(m['id'], ''),
      label: _asString(m['label'], 'Connected device'),
      createdAt: _asDateTime(m['created_at']),
      lastUsedAt: _asDateTime(m['last_used_at']),
    );
  }
}

// --------------------------------------------------------------------------
// Forgiving coercion helpers — a wrong type or missing key yields the default
// rather than throwing (back-compat contract, mirrors `knowledge_health`).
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
