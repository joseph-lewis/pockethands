// Knowledge Store Health screen — GoCode Phase G, T-AP-G8.
//
// Surfaces the G7 endpoint as a small tile in the Settings drawer so
// the user notices at a glance if Obsidian or MemPalace go stale (Mac
// was off, launchd job didn't fire, vault wasn't opened). Color-coded
// per-section (green / yellow / red) so it's readable in a 1-second
// glance from a phone.
//
// Routing: mounted standalone at `/settings/knowledge-health`; sibling
// of the MCP Catalog + Agent Config Sync screens. Reached from the
// home-screen app-bar IconButton row between those two (mirrors the
// PRD's "between MCP Catalog and Agent Config Sync" placement).
//
// Color rules (PRD §10 T-AP-G8):
//   - green  : both fresh (<36h), Obsidian.app reachable
//   - yellow : 36–168 h stale, OR backup count zero
//   - red    : >168 h stale, OR Obsidian.app unreachable

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/server/server_config.dart';
import '../global_mcps_screen.dart';
import '../memory/memory_screen.dart';
import 'knowledge_health_service.dart';
import 'knowledge_health_strings.dart';

// ─── Color classification ─────────────────────────────────────────

/// Three-level health bucket used by the per-section dot + label.
enum HealthLevel { green, yellow, red }

const double _staleHours = 36.0;
const double _veryStaleHours = 168.0;

HealthLevel _classifyObsidian(ObsidianHealth h) {
  if (!(h.obsidianAppReachable ?? false)) return HealthLevel.red;
  final iso = h.lastWriteIso;
  if (iso == null) return HealthLevel.red;
  final age = _hoursSinceIso(iso);
  if (age == null) return HealthLevel.yellow;
  if (age > _veryStaleHours) return HealthLevel.red;
  if (age >= _staleHours) return HealthLevel.yellow;
  if ((h.backupCount ?? 0) == 0) return HealthLevel.yellow;
  return HealthLevel.green;
}

HealthLevel _classifyMempalace(MemPalaceHealth h) {
  final age = h.lastMineAgeHours;
  if (age == null) return HealthLevel.red;
  if (age > _veryStaleHours) return HealthLevel.red;
  if (age >= _staleHours) return HealthLevel.yellow;
  return HealthLevel.green;
}

double? _hoursSinceIso(String iso) {
  final parsed = DateTime.tryParse(iso);
  if (parsed == null) return null;
  final delta = DateTime.now().toUtc().difference(parsed.toUtc());
  return delta.inMinutes / 60.0;
}

// ─── v2 chip-color matrix (PRD §5.B) ──────────────────────────────
//
// These replace the hard-coded "RED unless fresh" logic so a v2
// `local_only` Obsidian / `chroma` MemPalace response renders the
// correct, non-alarming colour. A v1 response (mode/schema absent)
// falls back to the legacy ladders above so old servers still work.

/// Obsidian chip colour per PRD §5.B.1.
HealthLevel _chipColorForObsidian(ObsidianHealth h) {
  // D2.3: Not installed → gray/red, never green
  if (!h.installed) return HealthLevel.red;
  
  switch (h.mode) {
    case KnowledgeHealthObsidianMode.localOnly:
      return HealthLevel.green;
    case KnowledgeHealthObsidianMode.unknown:
    case KnowledgeHealthObsidianMode.macTailscaleProbe:
      return HealthLevel.yellow;
    case KnowledgeHealthObsidianMode.serverMounted:
    case null:
      // server_mounted (or a v1 response, mode absent) → legacy ladder.
      return _classifyObsidian(h);
  }
}

/// Trailing chip text for the Obsidian card.
String _chipLabelForObsidian(ObsidianHealth h) {
  // D2.3: Not installed → "Not installed"
  if (!h.installed) return 'Not installed';
  
  switch (h.mode) {
    case KnowledgeHealthObsidianMode.localOnly:
      return KnowledgeHealthStrings.obsidianLocalOnlyChip;
    case KnowledgeHealthObsidianMode.unknown:
    case KnowledgeHealthObsidianMode.macTailscaleProbe:
      return KnowledgeHealthStrings.needsAttentionChip;
    case KnowledgeHealthObsidianMode.serverMounted:
    case null:
      return (h.obsidianAppReachable ?? false) ? 'reachable' : 'unreachable';
  }
}

/// MemPalace chip colour per PRD §5.B.2.
HealthLevel _chipColorForMempalace(MemPalaceHealth h) {
  // D2.3: Not installed → gray/red, never green
  if (!h.installed) return HealthLevel.red;
  
  final schema = h.schemaDetected;
  // v1 response (no schema_detected) → legacy age ladder.
  if (schema == null) return _classifyMempalace(h);
  // The data may exist; the server just couldn't identify the DB → yellow.
  if (schema == 'unknown') return HealthLevel.yellow;
  // chroma | legacy → freshness ladder.
  final age = h.lastMineAgeHours;
  if (age == null) return HealthLevel.yellow;
  if (age > _veryStaleHours) return HealthLevel.red;
  if (age >= _staleHours) return HealthLevel.yellow;
  return HealthLevel.green;
}

/// Trailing chip text for the MemPalace card.
String _chipLabelForMempalace(MemPalaceHealth h) {
  // D2.3: Not installed → "Not installed"
  if (!h.installed) return 'Not installed';
  
  if (h.schemaDetected == 'unknown') {
    return KnowledgeHealthStrings.needsAttentionChip;
  }
  return switch (_chipColorForMempalace(h)) {
    HealthLevel.green => 'fresh',
    HealthLevel.yellow => 'stale',
    HealthLevel.red => 'very stale',
  };
}

/// Opens a 2-paragraph [SimpleDialog] from a card's info icon (PRD §5.B.3).
void _showInfoDialog(
  BuildContext context, {
  required String title,
  required String paragraph1,
  required String paragraph2,
}) {
  final theme = Theme.of(context);
  showDialog<void>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: Text(title),
      contentPadding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
      children: [
        Text(paragraph1, style: theme.textTheme.bodyMedium),
        const SizedBox(height: 12),
        Text(paragraph2, style: theme.textTheme.bodyMedium),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text(KnowledgeHealthStrings.infoDialogDismiss),
          ),
        ),
      ],
    ),
  );
}

// ─── Screen state + controller ────────────────────────────────────

@immutable
class KnowledgeHealthScreenState {
  const KnowledgeHealthScreenState({
    this.isLoading = false,
    this.report,
    this.unauthorized = false,
    this.error,
    this.isMining = false,
    this.miningMessage,
  });

  /// True while a `GET /knowledge-health` is in flight.
  final bool isLoading;

  /// Most recent successful report. Preserved across refresh failures
  /// so the screen never blanks out on a transient error.
  final KnowledgeHealthReport? report;

  /// 401/403 observed on the last call.
  final bool unauthorized;

  /// Most recent error message (null after a successful refresh).
  final String? error;

  /// True while a "Mine now" request is in flight (D2.4).
  final bool isMining;

  /// Optional message shown during/after mining (e.g. "Mining…", "MemPalace refreshed").
  final String? miningMessage;

  KnowledgeHealthScreenState copyWith({
    bool? isLoading,
    KnowledgeHealthReport? report,
    bool clearReport = false,
    bool? unauthorized,
    String? error,
    bool clearError = false,
    bool? isMining,
    String? miningMessage,
    bool clearMiningMessage = false,
  }) {
    return KnowledgeHealthScreenState(
      isLoading: isLoading ?? this.isLoading,
      report: clearReport ? null : (report ?? this.report),
      unauthorized: unauthorized ?? this.unauthorized,
      error: clearError ? null : (error ?? this.error),
      isMining: isMining ?? this.isMining,
      miningMessage: clearMiningMessage ? null : (miningMessage ?? this.miningMessage),
    );
  }
}

class KnowledgeHealthController
    extends StateNotifier<KnowledgeHealthScreenState> {
  KnowledgeHealthController({required Ref ref})
      : _ref = ref,
        super(const KnowledgeHealthScreenState());

  final Ref _ref;

  Future<void> refresh() async {
    state = state.copyWith(isLoading: true, clearError: true);
    final service = _ref.read(knowledgeHealthServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    // PRD §5.A.3: refresh bypasses any intermediary cache.
    final r = await service.fetch(baseUrl: baseUrl, forceRefresh: true);
    if (!mounted) return;
    switch (r) {
      case KnowledgeHealthOk(:final report):
        state = state.copyWith(
          isLoading: false,
          unauthorized: false,
          report: report,
        );
      case KnowledgeHealthUnauthorized():
        state = state.copyWith(
          isLoading: false,
          unauthorized: true,
          error: 'Your session expired. Please sign in again.',
        );
      case KnowledgeHealthErr(:final message):
        state = state.copyWith(isLoading: false, error: message);
    }
  }

  /// D2.4: Trigger an immediate MemPalace mine for the calling user.
  /// Shows in-progress message, then refreshes health on success.
  Future<void> mineNow() async {
    state = state.copyWith(
      isMining: true,
      miningMessage: KnowledgeHealthStrings.miningInProgress,
    );
    final service = _ref.read(knowledgeHealthServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final result = await service.mineNow(baseUrl: baseUrl);
    if (!mounted) return;

    switch (result) {
      case MineNowOk():
        // On success, refresh health to show updated age
        await refresh();
        // Then show success message (override any error from refresh)
        state = state.copyWith(
          isMining: false,
          miningMessage: KnowledgeHealthStrings.miningSuccess,
        );
        // Clear the mining message after a delay
        await Future.delayed(const Duration(seconds: 3));
        if (mounted) {
          state = state.copyWith(clearMiningMessage: true);
        }
      case MineNowErr(:final message):
        state = state.copyWith(
          isMining: false,
          error: message,
        );
    }
  }
}

final knowledgeHealthControllerProvider = StateNotifierProvider.autoDispose<
    KnowledgeHealthController, KnowledgeHealthScreenState>((ref) {
  final c = KnowledgeHealthController(ref: ref);
  // ignore: discarded_futures
  c.refresh();
  return c;
});

// ─── Screen ───────────────────────────────────────────────────────

class KnowledgeHealthScreen extends ConsumerWidget {
  const KnowledgeHealthScreen({super.key});

  /// Route path — registered by T-AP-G8 in `app.dart`. Stable so deep
  /// links survive a future parent Settings tab refactor.
  static const String routePath = '/settings/knowledge-health';
  static const String routeName = 'knowledge-health';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(knowledgeHealthControllerProvider);
    final ctrl = ref.read(knowledgeHealthControllerProvider.notifier);

    // The Memory toggle (T17) always renders at the top — it's the single
    // related control for the two knowledge stores shown below, so it stays
    // visible regardless of whether the health report loaded.
    final children = <Widget>[
      const _MemoryToggleCard(),
      const SizedBox(height: 8),
      const Divider(height: 1),
      const SizedBox(height: 16),
    ];

    if (state.isLoading && state.report == null) {
      children.addAll(const [
        SizedBox(height: 80),
        Center(child: CircularProgressIndicator()),
        SizedBox(height: 16),
        Center(child: Text('Loading…')),
      ]);
    } else if (state.unauthorized) {
      children.addAll(const [SizedBox(height: 64), _Unauthorized()]);
    } else if (state.report == null) {
      if (state.error != null) {
        children.add(_ErrorBanner(message: state.error!));
      }
    } else {
      final report = state.report!;
      children.addAll([
        const _HeaderBlurb(),
        const SizedBox(height: 8),
        const _ReachabilityNote(),
        const SizedBox(height: 16),
        _ObsidianCard(health: report.obsidian),
        const SizedBox(height: 12),
        _MemPalaceCard(health: report.mempalace),
        const SizedBox(height: 16),
        _CheckedAtRow(checkedIso: report.checkedIso),
        if (state.error != null) ...[
          const SizedBox(height: 16),
          _ErrorBanner(message: state.error!),
        ],
        const SizedBox(height: 24),
        FilledButton.icon(
          key: const ValueKey('knowledge-health-refresh'),
          onPressed: state.isLoading ? null : ctrl.refresh,
          icon: state.isLoading
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.refresh),
          label: Text(state.isLoading ? 'Refreshing…' : 'Refresh'),
        ),
      ]);
    }

    final body = ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      children: children,
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('Knowledge Store Health'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: state.isLoading ? null : ctrl.refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: ctrl.refresh,
        child: body,
      ),
    );
  }
}

// ─── Sub-widgets ──────────────────────────────────────────────────

/// The single Memory toggle (T17) — moved here from the standalone Memory
/// hub entry so it sits next to the two stores it controls. Reuses the
/// existing [memorySettingControllerProvider] wiring verbatim, so the
/// server-side `memory_enabled` persistence is unchanged.
class _MemoryToggleCard extends ConsumerWidget {
  const _MemoryToggleCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(memorySettingControllerProvider);
    final controller = ref.read(memorySettingControllerProvider.notifier);
    final theme = Theme.of(context);
    return Card(
      key: const ValueKey('knowledge-health-memory'),
      margin: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            key: const Key('memoryEnabledSwitch'),
            secondary: const Icon(Icons.psychology_outlined),
            title: const Text('Memory'),
            subtitle: const Text(
              'Let the GoCode agent use your private memory (recommended). '
              'The agent recalls past work and saves important notes '
              'automatically — backed by the two stores below.',
            ),
            value: state.enabled,
            // Disabled while the initial load or a write is in flight so a
            // rapid tap can't race the persisted value.
            onChanged: state.isLoading || state.saving
                ? null
                : (v) => controller.setEnabled(v),
          ),
          if (state.saving)
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: LinearProgressIndicator(),
            ),
          if (state.unauthorized || state.lastError != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text(
                state.unauthorized
                    ? 'Your session expired. Please sign in again.'
                    : state.lastError!,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.error),
              ),
            ),
        ],
      ),
    );
  }
}

class _HeaderBlurb extends StatelessWidget {
  const _HeaderBlurb();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Text(
      'Reachability + freshness for the two knowledge stores that back '
      'the agent. Green: fresh + reachable. Yellow: 36–168 h stale or '
      'no backups. Red: >168 h stale or Obsidian unreachable.',
      style: theme.textTheme.bodyMedium
          ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
    );
  }
}

/// One-line clarification (T21c): this screen reports server reachability +
/// freshness, NOT the per-user opt-in state. Rendered under the header blurb so
/// a stale/red store isn't misread as "I turned it off".
class _ReachabilityNote extends StatelessWidget {
  const _ReachabilityNote();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      key: const ValueKey('knowledge-health-reachability-note'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.info_outline, size: 16, color: scheme.onSurfaceVariant),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            KnowledgeHealthStrings.reachabilityVsOptInNote,
            style: theme.textTheme.bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}

/// Per-card "Manage" link (T21a) that deep-links to [GlobalMcpsScreen] — the
/// MCP opt-in/opt-out surface — so the user can turn an integration on or off
/// from one tap on the store it backs. Disabled (rather than crashing) when no
/// GoRouter is in scope, mirroring [_NotifyGroup] in project_settings_screen.
class _ManageIntegrationLink extends StatelessWidget {
  const _ManageIntegrationLink({required this.valueKey});

  /// Distinct key per card so widget tests can target each link.
  final Key valueKey;

  @override
  Widget build(BuildContext context) {
    final available = GoRouter.maybeOf(context) != null;
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        key: valueKey,
        icon: const Icon(Icons.tune, size: 16),
        label: const Text(KnowledgeHealthStrings.manageIntegrationLabel),
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: available
            ? () => context.pushNamed(GlobalMcpsScreen.routeName)
            : null,
      ),
    );
  }
}

class _ObsidianCard extends StatelessWidget {
  const _ObsidianCard({required this.health});
  final ObsidianHealth health;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final level = _chipColorForObsidian(health);
    final isLocalOnly =
        health.mode == KnowledgeHealthObsidianMode.localOnly;
    final lastWrite = _formatRelative(health.lastWriteIso) ?? 'unknown';
    final newestBackup = _formatRelative(health.newestBackupIso);

    return Card(
      key: const ValueKey('knowledge-health-obsidian'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _HealthDot(level: level),
                const SizedBox(width: 8),
                Text(
                  'Obsidian',
                  style: theme.textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                _InfoIconButton(
                  valueKey: const ValueKey('knowledge-health-obsidian-info'),
                  onPressed: () => _showInfoDialog(
                    context,
                    title: KnowledgeHealthStrings.obsidianInfoTitle,
                    paragraph1: KnowledgeHealthStrings.obsidianInfoParagraph1,
                    paragraph2: KnowledgeHealthStrings.obsidianInfoParagraph2,
                  ),
                ),
                const Spacer(),
                _HealthChip(
                  key: const ValueKey('knowledge-health-obsidian-chip'),
                  level: level,
                  label: _chipLabelForObsidian(health),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (isLocalOnly) ...[
              Text(
                health.summary ??
                    KnowledgeHealthStrings.obsidianLocalOnlyFallback,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 4),
              Text(
                KnowledgeHealthStrings.obsidianLocalOnlySecondary,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ] else ...[
              Text(
                'vault: ${_formatSizeMb(health.vaultSizeMb ?? 0)} '
                '· last write $lastWrite',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
              Text(
                (health.backupCount ?? 0) == 0
                    ? 'backups: 0 (none on disk)'
                    : 'backups: ${health.backupCount ?? 0}'
                        '${newestBackup == null ? '' : ' (newest $newestBackup)'}',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
            const _ManageIntegrationLink(
              valueKey: ValueKey('knowledge-health-obsidian-manage'),
            ),
          ],
        ),
      ),
    );
  }
}

class _MemPalaceCard extends ConsumerWidget {
  const _MemPalaceCard({required this.health});
  final MemPalaceHealth health;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final level = _chipColorForMempalace(health);
    final isUnknownSchema = health.schemaDetected == 'unknown';
    final lastAdded = _formatRelative(health.lastDrawerAddedIso);
    final ctrl = ref.read(knowledgeHealthControllerProvider.notifier);
    final state = ref.watch(knowledgeHealthControllerProvider);

    // D2.4: Show "Mine now" button when MemPalace is installed and stale/very-stale
    final shouldShowMineNow =
        health.installed &&
        (level == HealthLevel.yellow || level == HealthLevel.red);

    return Card(
      key: const ValueKey('knowledge-health-mempalace'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _HealthDot(level: level),
                const SizedBox(width: 8),
                Text(
                  'MemPalace',
                  style: theme.textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                _InfoIconButton(
                  valueKey: const ValueKey('knowledge-health-mempalace-info'),
                  onPressed: () => _showInfoDialog(
                    context,
                    title: KnowledgeHealthStrings.mempalaceInfoTitle,
                    paragraph1: KnowledgeHealthStrings.mempalaceInfoParagraph1,
                    paragraph2: KnowledgeHealthStrings.mempalaceInfoParagraph2,
                  ),
                ),
                const Spacer(),
                _HealthChip(
                  key: const ValueKey('knowledge-health-mempalace-chip'),
                  level: level,
                  label: _chipLabelForMempalace(health),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '${_formatCount(health.totalDrawers ?? 0)} drawer'
              '${(health.totalDrawers ?? 0) == 1 ? '' : 's'}'
              ' · db ${_formatSizeMb(health.dbSizeMb ?? 0)}'
              '${lastAdded == null ? '' : ' · last mine $lastAdded'}',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            if (isUnknownSchema && health.miningWarning != null) ...[
              const SizedBox(height: 6),
              // Verbatim warning (PRD §1.5) — yellow, not alarming red.
              Text(
                health.miningWarning!,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.tertiary),
              ),
              const SizedBox(height: 4),
              Tooltip(
                message: KnowledgeHealthStrings.mempalaceHowToFix,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.help_outline,
                      size: 14,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      KnowledgeHealthStrings.howToFixLabel,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        decoration: TextDecoration.underline,
                      ),
                    ),
                  ],
                ),
              ),
            ] else if (health.miningWarning != null) ...[
              const SizedBox(height: 6),
              Text(
                'Tip: ${health.miningWarning!}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: level == HealthLevel.red
                      ? scheme.error
                      : scheme.tertiary,
                ),
              ),
            ],
            // D2.4: "Mine now" button for stale/very-stale MemPalace
            if (shouldShowMineNow) ...[
              const SizedBox(height: 8),
              FilledButton.icon(
                key: const ValueKey('knowledge-health-mine-now-button'),
                icon: state.isMining
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.refresh, size: 18),
                label: Text(state.isMining
                    ? KnowledgeHealthStrings.miningInProgress
                    : KnowledgeHealthStrings.mineNowButton),
                onPressed: state.isMining
                    ? null
                    : () {
                        ctrl.mineNow();
                      },
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                ),
              ),
              // Show mining success message if available
              if (state.miningMessage != null && !state.isMining) ...[
                const SizedBox(height: 6),
                Text(
                  state.miningMessage!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.primary,
                  ),
                ),
              ],
            ],
            const _ManageIntegrationLink(
              valueKey: ValueKey('knowledge-health-mempalace-manage'),
            ),
          ],
        ),
      ),
    );
  }
}

class _HealthDot extends StatelessWidget {
  const _HealthDot({required this.level});
  final HealthLevel level;

  @override
  Widget build(BuildContext context) {
    final color = switch (level) {
      HealthLevel.green => Colors.green,
      HealthLevel.yellow => Colors.amber,
      HealthLevel.red => Colors.red,
    };
    return Container(
      width: 12,
      height: 12,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}

/// Pill-shaped status badge next to a card title (PRD §5.B). Colour
/// tracks the same [HealthLevel] as the adjacent [_HealthDot] so the
/// dot and the label never disagree.
class _HealthChip extends StatelessWidget {
  const _HealthChip({super.key, required this.level, required this.label});
  final HealthLevel level;
  final String label;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (level) {
      HealthLevel.green => (Colors.green.shade100, Colors.green.shade900),
      HealthLevel.yellow => (Colors.amber.shade100, Colors.amber.shade900),
      HealthLevel.red => (Colors.red.shade100, Colors.red.shade900),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: fg,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// Compact `info` icon that opens a card's explanation dialog. Sized down
/// so it slots into the title row without bloating its height.
class _InfoIconButton extends StatelessWidget {
  const _InfoIconButton({required this.valueKey, required this.onPressed});
  final Key valueKey;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      key: valueKey,
      tooltip: KnowledgeHealthStrings.infoIconTooltip,
      icon: const Icon(Icons.info_outline, size: 18),
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
      onPressed: onPressed,
    );
  }
}

class _CheckedAtRow extends StatelessWidget {
  const _CheckedAtRow({required this.checkedIso});
  final String checkedIso;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final rel = _formatRelative(checkedIso) ?? 'unknown';
    return Row(
      children: [
        Icon(Icons.access_time, color: scheme.onSurfaceVariant, size: 16),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            'Checked $rel',
            style: theme.textTheme.bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}

class _Unauthorized extends StatelessWidget {
  const _Unauthorized();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.lock_person_outlined,
              size: 64,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text('Sign-in required', style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              "Your session expired. We'll send you back to sign in.",
              style:
                  text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.errorContainer,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(Icons.error_outline, color: scheme.onErrorContainer),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                message,
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Formatters ───────────────────────────────────────────────────

String? _formatRelative(String? iso) {
  if (iso == null || iso.isEmpty) return null;
  final parsed = DateTime.tryParse(iso);
  if (parsed == null) return iso;
  final delta = DateTime.now().toUtc().difference(parsed.toUtc());
  if (delta.isNegative) return 'just now';
  if (delta.inSeconds < 60) return 'just now';
  if (delta.inMinutes < 60) {
    final m = delta.inMinutes;
    return '$m minute${m == 1 ? '' : 's'} ago';
  }
  if (delta.inHours < 24) {
    final h = delta.inHours;
    return '$h hour${h == 1 ? '' : 's'} ago';
  }
  final d = delta.inDays;
  return '$d day${d == 1 ? '' : 's'} ago';
}

String _formatSizeMb(double mb) {
  if (mb < 0.1) return '< 0.1 MB';
  if (mb >= 1024) {
    return '${(mb / 1024).toStringAsFixed(1)} GB';
  }
  return '${mb.toStringAsFixed(1)} MB';
}

String _formatCount(int n) {
  if (n < 1000) return '$n';
  if (n < 1000000) {
    return '${(n / 1000).toStringAsFixed(n < 10000 ? 1 : 0)}k';
  }
  return '${(n / 1000000).toStringAsFixed(1)}M';
}
