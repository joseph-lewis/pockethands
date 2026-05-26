// Knowledge Store Health screen — PocketHands Phase G, T-AP-G8.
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

import '../../../core/server/server_config.dart';
import 'knowledge_health_service.dart';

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

// ─── Screen state + controller ────────────────────────────────────

@immutable
class KnowledgeHealthScreenState {
  const KnowledgeHealthScreenState({
    this.isLoading = false,
    this.report,
    this.unauthorized = false,
    this.error,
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

  KnowledgeHealthScreenState copyWith({
    bool? isLoading,
    KnowledgeHealthReport? report,
    bool clearReport = false,
    bool? unauthorized,
    String? error,
    bool clearError = false,
  }) {
    return KnowledgeHealthScreenState(
      isLoading: isLoading ?? this.isLoading,
      report: clearReport ? null : (report ?? this.report),
      unauthorized: unauthorized ?? this.unauthorized,
      error: clearError ? null : (error ?? this.error),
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

    Widget body;
    if (state.isLoading && state.report == null) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 120),
          Center(child: CircularProgressIndicator()),
          SizedBox(height: 16),
          Center(child: Text('Loading…')),
        ],
      );
    } else if (state.unauthorized) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [SizedBox(height: 96), _Unauthorized()],
      );
    } else if (state.report == null) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          if (state.error != null) _ErrorBanner(message: state.error!),
        ],
      );
    } else {
      final report = state.report!;
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          const _HeaderBlurb(),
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
        ],
      );
    }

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

class _ObsidianCard extends StatelessWidget {
  const _ObsidianCard({required this.health});
  final ObsidianHealth health;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final level = _classifyObsidian(health);
    final reachLabel =
        (health.obsidianAppReachable ?? false) ? 'reachable' : 'unreachable';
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
                const Spacer(),
                Text(
                  reachLabel,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
            const SizedBox(height: 8),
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
        ),
      ),
    );
  }
}

class _MemPalaceCard extends StatelessWidget {
  const _MemPalaceCard({required this.health});
  final MemPalaceHealth health;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final level = _classifyMempalace(health);
    final ageLabel = _formatAgeHours(health.lastMineAgeHours);
    final lastAdded = _formatRelative(health.lastDrawerAddedIso);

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
                const Spacer(),
                Text(
                  ageLabel,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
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
            if (health.miningWarning != null) ...[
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

String _formatAgeHours(double? hours) {
  if (hours == null) return 'no data';
  if (hours < 1) return 'fresh (<1h)';
  if (hours < 48) return '${hours.toStringAsFixed(0)}h ago';
  final days = hours / 24.0;
  return '${days.toStringAsFixed(1)}d ago';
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
