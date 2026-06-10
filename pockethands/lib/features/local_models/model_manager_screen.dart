// Offline-Ask PRD §5 T-L2 — the Model Manager screen
// (Settings → "On-device models").
//
// Per-model cards grouped by tier/company, each showing size, min-RAM, a
// Tools ✅/⚠️ badge, live download progress (percent + downloaded/total + speed
// + ETA) while downloading, downloaded vs available state, delete-to-reclaim,
// total disk usage, and the blunt quality disclaimer. Incompatible models
// (device-capability check) render disabled with a reason.
//
// The screen is intentionally thin: all logic lives in [ModelManagerService] /
// [ModelCatalog] / [DeviceCapability]; this composes their state.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'device_capability.dart';
import 'hf_token_service.dart';
import 'model_catalog.dart';
import 'model_download.dart';
import 'model_manager_service.dart';

class ModelManagerScreen extends ConsumerWidget {
  const ModelManagerScreen({super.key});

  static const String routePath = '/settings/on-device-models';
  static const String routeName = 'on-device-models';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final catalogAsync = ref.watch(modelCatalogProvider);
    final capAsync = ref.watch(deviceCapabilityProvider);
    final serviceAsync = ref.watch(modelManagerServiceProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('On-device models')),
      body: catalogAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => _ErrorBody(message: 'Could not load model catalog.\n$e'),
        data: (catalog) => serviceAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) =>
              _ErrorBody(message: 'On-device storage unavailable.\n$e'),
          data: (service) {
            final cap = capAsync.asData?.value;
            return _ModelList(
              catalog: catalog,
              capability: cap,
              service: service,
            );
          },
        ),
      ),
    );
  }
}

class _ModelList extends StatefulWidget {
  const _ModelList({
    required this.catalog,
    required this.capability,
    required this.service,
  });

  final ModelCatalog catalog;
  final DeviceCapability? capability;
  final ModelManagerService service;

  @override
  State<_ModelList> createState() => _ModelListState();
}

class _ModelListState extends State<_ModelList> {
  @override
  void initState() {
    super.initState();
    // Reflect anything already on disk (downloaded / resumable partials).
    widget.service.hydrate(widget.catalog.models);
  }

  @override
  Widget build(BuildContext context) {
    final models = widget.catalog.models;
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        const _Disclaimer(),
        const _HfTokenTile(),
        _DiskUsage(service: widget.service),
        for (final m in models)
          _ModelCard(
            info: m,
            capability: widget.capability,
            service: widget.service,
          ),
      ],
    );
  }
}

class _Disclaimer extends StatelessWidget {
  const _Disclaimer();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.info_outline, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'On-device models run fully offline and are read-only — they can '
              'never change your files. Quality is limited vs cloud models; '
              'treat Offline Ask as a free bonus, not a replacement.',
              style: theme.textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

class _DiskUsage extends StatelessWidget {
  const _DiskUsage({required this.service});

  final ModelManagerService service;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<int>(
      stream: service.watchDownloadedCount(),
      builder: (context, snapshot) {
        return FutureBuilder<int>(
          future: service.totalBytesOnDisk(),
          builder: (context, byteSnap) {
            final count = snapshot.data ?? 0;
            final bytes = byteSnap.data ?? 0;
            if (count == 0) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                '$count model${count == 1 ? '' : 's'} downloaded · '
                '${_fmtBytes(bytes)} on disk · Offline Ask available',
                key: const ValueKey('disk-usage-summary'),
                style: Theme.of(context).textTheme.labelMedium,
              ),
            );
          },
        );
      },
    );
  }
}

class _ModelCard extends StatelessWidget {
  const _ModelCard({
    required this.info,
    required this.capability,
    required this.service,
  });

  final LocalModelInfo info;
  final DeviceCapability? capability;
  final ModelManagerService service;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final incompatible =
        capability != null && !capability!.canRun(info);
    final nearLimit =
        capability != null && capability!.isNearLimit(info);

    return StreamBuilder<ModelDownloadState>(
      stream: service.watch(info.id),
      initialData: service.stateOf(info.id),
      builder: (context, snapshot) {
        final state = snapshot.data ??
            ModelDownloadState(
                modelId: info.id, status: ModelDownloadStatus.available);
        return Card(
          margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(info.displayName,
                          style: theme.textTheme.titleMedium),
                    ),
                    _ToolsBadge(info.tools),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '${info.company} · ${info.tier}',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 4),
                Text(
                  '${_fmtBytes(info.sizeBytes)} · needs ${_fmtRam(info.minRamMb)} RAM',
                  style: theme.textTheme.labelSmall,
                ),
                if (incompatible)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      'Not supported on this device',
                      key: ValueKey('incompatible-${info.id}'),
                      style: theme.textTheme.labelSmall
                          ?.copyWith(color: theme.colorScheme.error),
                    ),
                  )
                else if (nearLimit)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      'Near your device\'s memory limit',
                      style: theme.textTheme.labelSmall
                          ?.copyWith(color: theme.colorScheme.tertiary),
                    ),
                  ),
                const SizedBox(height: 8),
                _CardActionRow(
                  info: info,
                  state: state,
                  incompatible: incompatible,
                  service: service,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _CardActionRow extends StatelessWidget {
  const _CardActionRow({
    required this.info,
    required this.state,
    required this.incompatible,
    required this.service,
  });

  final LocalModelInfo info;
  final ModelDownloadState state;
  final bool incompatible;
  final ModelManagerService service;

  @override
  Widget build(BuildContext context) {
    switch (state.status) {
      case ModelDownloadStatus.downloaded:
        return Row(
          children: [
            const Icon(Icons.check_circle, color: Colors.green, size: 18),
            const SizedBox(width: 6),
            const Text('Downloaded'),
            const Spacer(),
            TextButton.icon(
              key: ValueKey('delete-${info.id}'),
              onPressed: () => service.delete(info.id),
              icon: const Icon(Icons.delete_outline, size: 18),
              label: const Text('Delete'),
            ),
          ],
        );
      case ModelDownloadStatus.queued:
      case ModelDownloadStatus.downloading:
      case ModelDownloadStatus.verifying:
        return _ProgressRow(info: info, state: state, service: service);
      case ModelDownloadStatus.paused:
        return Row(
          children: [
            Expanded(
              child: Text('Paused · ${state.percent}%',
                  style: Theme.of(context).textTheme.bodySmall),
            ),
            TextButton(
              key: ValueKey('resume-${info.id}'),
              onPressed: () => service.resume(info),
              child: const Text('Resume'),
            ),
            TextButton(
              onPressed: () => service.cancel(info.id),
              child: const Text('Cancel'),
            ),
          ],
        );
      case ModelDownloadStatus.failed:
        return Row(
          children: [
            Expanded(
              child: Text(
                state.error ?? 'Download failed',
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: Theme.of(context).colorScheme.error),
              ),
            ),
            TextButton(
              key: ValueKey('retry-${info.id}'),
              onPressed: incompatible ? null : () => service.download(info),
              child: const Text('Retry'),
            ),
          ],
        );
      case ModelDownloadStatus.available:
        return Align(
          alignment: Alignment.centerRight,
          child: FilledButton.icon(
            key: ValueKey('download-${info.id}'),
            onPressed: incompatible ? null : () => service.download(info),
            icon: const Icon(Icons.download, size: 18),
            label: const Text('Download'),
          ),
        );
    }
  }
}

class _ProgressRow extends StatelessWidget {
  const _ProgressRow({
    required this.info,
    required this.state,
    required this.service,
  });

  final LocalModelInfo info;
  final ModelDownloadState state;
  final ModelManagerService service;

  @override
  Widget build(BuildContext context) {
    final verifying = state.status == ModelDownloadStatus.verifying;
    final subtitle = verifying
        ? 'Verifying checksum…'
        : '${state.percent}% · ${_fmtBytes(state.received)} / ${_fmtBytes(state.total)}'
            '${state.bytesPerSec != null ? ' · ${_fmtBytes(state.bytesPerSec!.round())}/s' : ''}'
            '${state.eta != null ? ' · ${_fmtEta(state.eta!)} left' : ''}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LinearProgressIndicator(
          key: ValueKey('progress-${info.id}'),
          value: verifying || state.total == 0 ? null : state.fraction,
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: Text(subtitle,
                  style: Theme.of(context).textTheme.labelSmall),
            ),
            if (!verifying) ...[
              TextButton(
                key: ValueKey('pause-${info.id}'),
                onPressed: () => service.pause(info.id),
                child: const Text('Pause'),
              ),
              TextButton(
                onPressed: () => service.cancel(info.id),
                child: const Text('Cancel'),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _ToolsBadge extends StatelessWidget {
  const _ToolsBadge(this.tools);

  final ModelToolSupport tools;

  @override
  Widget build(BuildContext context) {
    final (label, icon, color) = switch (tools) {
      ModelToolSupport.full => ('Tools', Icons.check_circle, Colors.green),
      ModelToolSupport.basic =>
        ('Tools (basic)', Icons.error_outline, Colors.orange),
      ModelToolSupport.weak =>
        ('Tools (weak)', Icons.warning_amber, Colors.orange),
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 4),
        Text(label, style: Theme.of(context).textTheme.labelSmall),
      ],
    );
  }
}

// ── HuggingFace token tile (T1.3) ───────────────────────────────────────────

/// Collapsible tile that lets the user store an optional HuggingFace access
/// token for downloading gated models. Tapping "Set token" opens a dialog;
/// the token is stored in secure storage and NEVER logged or committed.
class _HfTokenTile extends ConsumerWidget {
  const _HfTokenTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokenAsync = ref.watch(hfTokenProvider);
    final hasToken = tokenAsync.asData?.value?.isNotEmpty ?? false;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: Card(
        child: ListTile(
          key: const Key('hf-token-tile'),
          leading: const Icon(Icons.vpn_key_outlined, size: 20),
          title: const Text('HuggingFace token (optional)'),
          subtitle: Text(
            hasToken
                ? 'Token set — gated models can be downloaded.'
                : 'Not set. Only needed for gated (restricted) models.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          trailing: TextButton(
            key: const Key('hf-token-set-button'),
            onPressed: () => _showTokenDialog(context, ref, hasToken),
            child: Text(hasToken ? 'Change' : 'Set token'),
          ),
        ),
      ),
    );
  }

  Future<void> _showTokenDialog(
      BuildContext context, WidgetRef ref, bool hasToken) async {
    final ctrl = TextEditingController();
    final svc = ref.read(hfTokenServiceProvider);
    final action = await showDialog<_TokenAction>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('HuggingFace access token'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Paste your HuggingFace token to download gated models.\n'
              'Get one at huggingface.co → Settings → Access Tokens.\n'
              'The token is stored securely on this device only.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              key: const Key('hf-token-input'),
              decoration: const InputDecoration(
                labelText: 'Token (hf_…)',
                border: OutlineInputBorder(),
              ),
              obscureText: true,
            ),
          ],
        ),
        actions: [
          if (hasToken)
            TextButton(
              key: const Key('hf-token-clear'),
              onPressed: () => Navigator.pop(ctx, _TokenAction.clear),
              child: const Text('Clear token'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, _TokenAction.cancel),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('hf-token-save'),
            onPressed: () => Navigator.pop(ctx, _TokenAction.save),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (action == _TokenAction.save && ctrl.text.isNotEmpty) {
      await svc.write(ctrl.text.trim());
      ref.invalidate(hfTokenProvider);
      // Re-create the service so new downloads pick up the token.
      ref.invalidate(modelManagerServiceProvider);
    } else if (action == _TokenAction.clear) {
      await svc.clear();
      ref.invalidate(hfTokenProvider);
      ref.invalidate(modelManagerServiceProvider);
    }
  }
}

enum _TokenAction { save, clear, cancel }

class _ErrorBody extends StatelessWidget {
  const _ErrorBody({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(message, textAlign: TextAlign.center),
        ),
      );
}

String _fmtBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB'];
  var size = bytes.toDouble();
  var unit = 0;
  while (size >= 1024 && unit < units.length - 1) {
    size /= 1024;
    unit++;
  }
  final digits = size >= 100 || unit == 0 ? 0 : 1;
  return '${size.toStringAsFixed(digits)} ${units[unit]}';
}

String _fmtRam(int mb) =>
    mb >= 1024 ? '${(mb / 1024).toStringAsFixed(0)} GB' : '$mb MB';

String _fmtEta(Duration d) {
  if (d.inHours > 0) return '${d.inHours}h ${d.inMinutes % 60}m';
  if (d.inMinutes > 0) return '${d.inMinutes}m ${d.inSeconds % 60}s';
  return '${d.inSeconds}s';
}
