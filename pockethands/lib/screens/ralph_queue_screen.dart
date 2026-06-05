// RalphQueueScreen — the dedicated Ralph queue-management view
// (PRD §6.4 / §9.2 "lib/screens/ralph_queue_screen.dart", tracker
// T-RP-K3.3).
//
// What this screen ships:
//   - App bar: "Ralph queue: <suffix>" + a Refresh action.
//   - A yellow halted banner when `/ralph/status` reports
//     `queue_halted = true` (PRD §6.4 line "If queue_halted=true from
//     /status, renders a yellow banner at top").
//   - A "Next up after current loop: <title>" strip when the active
//     loop is `running` and the queue is non-empty (PRD §6.4).
//   - The pending-PRD list from `GET /ralph/queue`. Each row shows the
//     title (first H1 / `prd_title`), tracker count, added timestamp
//     and 1-based position. Swipe-left removes the entry
//     (`POST /ralph/queue/remove`).
//   - A bottom action bar: "+ Add PRD" (system file picker →
//     `POST /ralph/queue/add` with the base64 PRD) and "Clear all"
//     (confirm modal → `POST /ralph/queue/clear`).
//
// Data sources: `GET /ralph/queue` is the entry list (an error here
// drives the error state). `GET /ralph/status` is fetched best-effort
// purely for the `queue_halted` flag — a missing/404 `/status` (no
// loop has ever run) is normal and simply means "not halted", never an
// error. The two are fetched together on mount and after each action.
//
// The PRD picker is resolved through [fileAttachmentServiceProvider]
// (shared with the chat composer) so widget tests inject a
// deterministic fake and never touch the `file_picker` plugin. The
// richer shared attach widget is a later task (T-RP-K3.5); this screen
// stays self-contained until then.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/server/server_config.dart';
import '../features/conversations/chat_ralph_status_pill.dart'
    show chatRalphEtaToStart;
import '../services/file_attachment_service.dart';
import '../services/ralph_api.dart';

/// Full-screen queue manager for one project's Ralph loop.
class RalphQueueScreen extends ConsumerStatefulWidget {
  const RalphQueueScreen({super.key, required this.projectId, this.title});

  /// Route path / name — registered in `app.dart` (PRD §6 Phase 1 / T04).
  /// `projectId` (= conversation id) rides as a path segment (same
  /// convention as `ChatScreen.routePath`).
  static const String routePath = '/ralph/queue/:projectId';
  static const String routeName = 'ralph-queue';

  /// The project whose queue this screen manages. Forwarded verbatim
  /// to every `/ralph/*` call.
  final String projectId;

  /// Shown after "Ralph queue: " in the app bar (typically the branch
  /// suffix). Falls back to [projectId].
  final String? title;

  @override
  ConsumerState<RalphQueueScreen> createState() => _RalphQueueScreenState();
}

class _RalphQueueScreenState extends ConsumerState<RalphQueueScreen> {
  RalphQueue? _queue;
  List<RalphQueueEntry> _entries = const <RalphQueueEntry>[];
  RalphStatus? _status;
  RalphApiException? _error;
  bool _loading = true;
  bool _refreshing = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  /// Fetches `GET /ralph/queue` (primary) and `GET /ralph/status`
  /// (best-effort, for the `queue_halted` flag) together.
  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _refreshing = _queue != null;
      _loading = _queue == null;
    });
    final api = ref.read(ralphApiProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    try {
      final results = await Future.wait<Object?>(<Future<Object?>>[
        api.queueList(baseUrl: baseUrl, projectId: widget.projectId),
        _safeStatus(api, baseUrl),
      ]);
      if (!mounted) return;
      final queue = results[0] as RalphQueue;
      setState(() {
        _queue = queue;
        _entries = queue.entries;
        _status = results[1] as RalphStatus?;
        _error = null;
        _loading = false;
        _refreshing = false;
      });
    } on RalphApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
        _refreshing = false;
      });
    }
  }

  /// `/status` is fetched only for the `queue_halted` flag — a 404
  /// (no loop has run on this project) is expected, not an error.
  Future<RalphStatus?> _safeStatus(RalphApi api, String baseUrl) async {
    try {
      return await api.status(baseUrl: baseUrl, projectId: widget.projectId);
    } on RalphApiException {
      return null;
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  // ── Remove ──────────────────────────────────────────────────────

  /// The confirm-before-delete dialog shared by BOTH delete paths — the
  /// swipe-left `Dismissible` and the trailing "✕ Remove" icon button
  /// (PRD §4.5). Returns `true` only when the user taps the danger-styled
  /// "Remove" action. The PRD title is quoted so the user knows exactly
  /// which entry they're about to drop.
  Future<bool> _confirmDelete(RalphQueueEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete from queue?'),
        content: Text(
          '"${_entryTitle(entry)}" will be removed from the queue. '
          'This cannot be undone.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  /// Shows the confirm dialog and, only on confirm, POSTs the removal.
  /// Returns `true` when the server confirmed the removal (the caller then
  /// drops the row), `false` when the user cancelled OR the server
  /// rejected. Used by both swipe (`Dismissible.confirmDismiss`) and the
  /// trailing ✕ button so the two paths behave identically (PRD §4.5).
  Future<bool> _confirmRemove(RalphQueueEntry entry) async {
    if (!await _confirmDelete(entry)) return false;
    final api = ref.read(ralphApiProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    try {
      await api.queueRemove(
        baseUrl: baseUrl,
        projectId: widget.projectId,
        target: entry.id,
      );
      return true;
    } on RalphApiException catch (e) {
      _snack('Could not remove that PRD: ${e.message}');
      return false;
    }
  }

  /// Tap handler for the trailing ✕ icon button. Goes through the same
  /// confirm + POST path as swipe; on a confirmed removal it drops the row
  /// locally and re-syncs positions (the same `_onRemoved` the swipe runs
  /// from its dismiss animation).
  Future<void> _handleRemoveTap(RalphQueueEntry entry) async {
    if (await _confirmRemove(entry)) _onRemoved(entry);
  }

  /// Called once the dismiss animation completes — drops the entry
  /// from the local list (mandatory so the dismissed widget leaves
  /// the tree) and re-syncs positions from the server.
  void _onRemoved(RalphQueueEntry entry) {
    setState(() {
      _entries =
          _entries.where((e) => e.id != entry.id).toList(growable: false);
    });
    _snack('Removed ${entry.prdTitle ?? 'the PRD'} from the queue.');
    unawaited(_load());
  }

  // ── Active / pending split ──────────────────────────────────────

  /// The currently-running PRD, if the server tagged one `status:
  /// "active"`. It is pinned at the top of the screen and is NEVER
  /// draggable (PRD §4.2 / §7 constraint 4).
  RalphQueueEntry? get _activeEntry {
    for (final e in _entries) {
      if (e.status == 'active') return e;
    }
    return null;
  }

  /// Everything that is NOT the active entry — the rows that live inside
  /// the reorderable list.
  List<RalphQueueEntry> get _pendingEntries =>
      _entries.where((e) => e.status != 'active').toList(growable: false);

  // ── Reorder ─────────────────────────────────────────────────────

  /// `ReorderableListView.onReorder` for the PENDING list. The active
  /// entry is rendered outside the list, so the indices here address the
  /// pending sublist only; we reorder that sublist and rebuild `_entries`
  /// keeping the active entry pinned first (PRD §4.2). Reorders locally
  /// for a snappy, optimistic UX, then persists via `POST
  /// /ralph/queue/reorder` — a server reject rolls back to the prior order
  /// and surfaces a snackbar (PRD §4.2).
  void _handleReorder(int oldIndex, int newIndex) {
    final previous = _entries;
    setState(() {
      final active =
          _entries.where((e) => e.status == 'active').toList(growable: true);
      final pending =
          _entries.where((e) => e.status != 'active').toList(growable: true);
      // ReorderableListView reports `newIndex` as the slot the item is
      // dropped *before*; account for the gap left by removing it.
      if (newIndex > oldIndex) newIndex -= 1;
      final moved = pending.removeAt(oldIndex);
      pending.insert(newIndex, moved);
      _entries = List<RalphQueueEntry>.unmodifiable(
        <RalphQueueEntry>[...active, ...pending],
      );
    });
    unawaited(_persistReorder(previous));
  }

  /// Persists the optimistic reorder via `POST /ralph/queue/reorder`. On
  /// success the local optimistic order already matches what the server
  /// stored, so we leave it untouched; on a server reject we roll the local
  /// list back to [previous] and surface a snackbar (PRD §4.2 "server reject
  /// rolls back with snackbar"). The active entry is never sent — only the
  /// pending ids, in their new front-to-back order.
  Future<void> _persistReorder(List<RalphQueueEntry> previous) async {
    final api = ref.read(ralphApiProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final orderedIds =
        _pendingEntries.map((e) => e.id).toList(growable: false);
    try {
      await api.queueReorder(
        baseUrl: baseUrl,
        projectId: widget.projectId,
        orderedIds: orderedIds,
      );
    } on RalphApiException catch (e) {
      if (!mounted) return;
      setState(() => _entries = previous);
      _snack('Could not save the new order: ${e.message}');
    }
  }

  // ── Add ─────────────────────────────────────────────────────────

  Future<void> _handleAddPrd() async {
    final picker = ref.read(fileAttachmentServiceProvider);
    PickedFile? picked;
    try {
      picked = await picker.pickFile();
    } on FileAttachmentException catch (e) {
      _snack('Could not pick a PRD: ${e.message}');
      return;
    }
    if (picked == null || !mounted) return;
    String markdown;
    try {
      markdown = utf8.decode(picked.bytes);
    } on FormatException {
      _snack('That file is not UTF-8 text — pick a markdown PRD.');
      return;
    }
    setState(() => _busy = true);
    final api = ref.read(ralphApiProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    try {
      await api.queueAdd(
        baseUrl: baseUrl,
        projectId: widget.projectId,
        prdMarkdown: markdown,
        prdFilename: picked.name,
      );
      if (!mounted) return;
      _snack('Added ${picked.name} to the queue.');
      await _load();
    } on RalphApiException catch (e) {
      if (!mounted) return;
      _snack(e.reason == 'no_tracker_checkboxes'
          ? 'That PRD has no "- [ ]" task checkboxes — Autopilot needs at '
              'least one.'
          : 'Could not queue the PRD: ${e.message}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ── Clear ───────────────────────────────────────────────────────

  Future<void> _handleClearAll() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear the entire queue?'),
        content: const Text(
          'Every pending PRD is removed from the queue. The currently '
          'running loop is not affected, and the PRD files stay on the '
          'server as an audit trail.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Clear all'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    final api = ref.read(ralphApiProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    try {
      final cleared =
          await api.queueClear(baseUrl: baseUrl, projectId: widget.projectId);
      if (!mounted) return;
      _snack('Cleared $cleared PRD${cleared == 1 ? '' : 's'} from the queue.');
      await _load();
    } on RalphApiException catch (e) {
      if (!mounted) return;
      _snack('Could not clear the queue: ${e.message}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ── Build ───────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final titleSuffix = widget.title ?? widget.projectId;
    return Scaffold(
      appBar: AppBar(
        title: Text('Autopilot queue: $titleSuffix',
            overflow: TextOverflow.ellipsis),
        actions: <Widget>[
          IconButton(
            key: const Key('ralph-queue-refresh'),
            tooltip: 'Refresh',
            onPressed: _refreshing ? null : () => unawaited(_load()),
            icon: const Icon(Icons.refresh),
          ),
        ],
        bottom: _refreshing
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      body: RefreshIndicator(onRefresh: _load, child: _buildBody(context)),
      bottomNavigationBar: _queue == null
          ? null
          : _ActionBar(
              busy: _busy,
              canClear: _entries.isNotEmpty,
              onAddPrd: _busy ? null : () => unawaited(_handleAddPrd()),
              onClearAll: _busy ? null : () => unawaited(_handleClearAll()),
            ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading && _queue == null) {
      return const Center(
        key: Key('ralph-queue-loading'),
        child: CircularProgressIndicator(),
      );
    }
    final queue = _queue;
    if (queue == null) {
      return _ErrorState(
        key: const Key('ralph-queue-error'),
        message: _error?.message ?? 'Could not load the Autopilot queue.',
        onRetry: _load,
      );
    }
    final halted = _status?.queueHalted ?? false;
    final running = queue.activeLoopStatus == 'running';
    final active = _activeEntry;
    final pending = _pendingEntries;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (halted)
          _QueueHaltedBanner(reason: _status?.queueHaltReason),
        if (running && pending.isNotEmpty)
          _NextUpStrip(title: _entryTitle(pending.first)),
        Expanded(
          child: (active == null && pending.isEmpty)
              ? _buildEmptyState(context)
              : _buildList(context, active, pending),
        ),
      ],
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    // A scrollable so the RefreshIndicator still works when empty.
    return ListView(
      key: const Key('ralph-queue-empty'),
      physics: const AlwaysScrollableScrollPhysics(),
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 72),
          child: Column(
            children: <Widget>[
              const Text('📋', style: TextStyle(fontSize: 40)),
              const SizedBox(height: 12),
              Text(
                'The queue is empty.',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 6),
              Text(
                'Tap "+ Add PRD" below to line up the next PRD. It runs '
                'automatically after the current loop finishes cleanly.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildList(
    BuildContext context,
    RalphQueueEntry? active,
    List<RalphQueueEntry> pending,
  ) {
    // The active (currently-running) PRD is pinned at the top as a
    // non-draggable, non-dismissible card with a lock icon — it can never
    // be reordered or removed via this screen (PRD §4.2 / §7 constraint 4).
    // Only the PENDING entries below it are drag-reorderable.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (active != null)
          _ActiveQueueRow(
            title: _entryTitle(active),
            trackerCount: active.trackerCount,
            addedAt: active.addedAt,
            summary: active.prdSummaryFirstLine,
          ),
        Expanded(
          child: pending.isEmpty
              ? _buildPendingEmptyState(context)
              : _buildPendingList(context, pending),
        ),
      ],
    );
  }

  /// The drag-reorderable list of pending entries (PRD §4.2). A custom
  /// `ReorderableDragStartListener` handle on the LEFT of each row drives
  /// the drag (the default whole-row long-press is disabled so the
  /// Dismissible swipe still works), and the visible position number
  /// follows the live drag order rather than the now-stale server value.
  Widget _buildPendingList(
    BuildContext context,
    List<RalphQueueEntry> pending,
  ) {
    return ReorderableListView.builder(
      key: const Key('ralph-queue-list'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(vertical: 8),
      buildDefaultDragHandles: false,
      // onReorder→onReorderItem migration changes newIndex semantics in
      // _handleReorder and its widget tests; deferred as a standalone migration
      // to keep behavior identical.
      // ignore: deprecated_member_use
      onReorder: _handleReorder,
      itemCount: pending.length,
      itemBuilder: (context, index) {
        final entry = pending[index];
        // ETA-until-start (PRD §4.4): how long until THIS pending entry's
        // loop begins, using the running PRD's observed rate. The pending
        // list is 0-indexed after the active PRD, which is exactly the
        // `index` the shared `chatRalphEtaToStart` formula expects. Only
        // shown when `/status` gave us a non-empty tracker total; the
        // helper itself yields "—" when there's no history to extrapolate.
        final status = _status;
        final eta = (status != null && status.trackerTotal > 0)
            ? chatRalphEtaToStart(status, index)
            : null;
        return Dismissible(
          key: Key('ralph-queue-row-${entry.id}'),
          direction: DismissDirection.endToStart,
          background: Container(
            alignment: Alignment.centerRight,
            color: Colors.red.shade400,
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: const Icon(Icons.delete, color: Colors.white),
          ),
          confirmDismiss: (_) => _confirmRemove(entry),
          onDismissed: (_) => _onRemoved(entry),
          child: _QueueRow(
            dragIndex: index,
            position: index + 1,
            title: _entryTitle(entry),
            trackerCount: entry.trackerCount,
            addedAt: entry.addedAt,
            summary: entry.prdSummaryFirstLine,
            eta: eta,
            removeKey: Key('ralph-queue-remove-${entry.id}'),
            onRemove: () => unawaited(_handleRemoveTap(entry)),
          ),
        );
      },
    );
  }

  /// Shown when the active PRD is pinned but there are no pending entries
  /// queued behind it — a scrollable so the RefreshIndicator still works.
  Widget _buildPendingEmptyState(BuildContext context) {
    return ListView(
      key: const Key('ralph-queue-pending-empty'),
      physics: const AlwaysScrollableScrollPhysics(),
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
          child: Text(
            'No PRDs queued behind the running loop. Tap "+ Add PRD" to '
            'line up the next one.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ],
    );
  }

  /// Title for a row: the PRD's first-H1 (`prd_title`) when the server
  /// extracted one, else the PRD file's basename.
  String _entryTitle(RalphQueueEntry entry) {
    final t = entry.prdTitle;
    if (t != null && t.isNotEmpty) return t;
    final path = entry.prdPath;
    if (path.isEmpty) return entry.id;
    return path.split('/').last;
  }
}

// ─── Queue row ──────────────────────────────────────────────────────

class _QueueRow extends StatelessWidget {
  const _QueueRow({
    required this.position,
    required this.title,
    required this.trackerCount,
    required this.addedAt,
    this.summary,
    this.eta,
    this.dragIndex,
    this.onRemove,
    this.removeKey,
  });

  final int position;
  final String title;
  final int? trackerCount;
  final DateTime? addedAt;
  final String? summary;

  /// "ETA to start" value for this pending entry (PRD §4.4) — e.g.
  /// `~2h 14m` or `—`. When null the screen had no `/status` data to
  /// extrapolate from, so the line is omitted entirely.
  final String? eta;

  /// When non-null, the row renders a left-side drag handle bound to this
  /// index so it can be dragged within the enclosing `ReorderableListView`.
  final int? dragIndex;

  /// When non-null, the row renders a trailing "✕ Remove" icon button as an
  /// alternative to swipe-left (PRD §4.5). Tapping it shows the same
  /// confirm-before-delete dialog.
  final VoidCallback? onRemove;

  /// Stable key for the trailing remove button so widget tests can target
  /// it directly.
  final Key? removeKey;

  @override
  Widget build(BuildContext context) {
    final tracker = trackerCount == null
        ? 'tracker count unknown'
        : '$trackerCount task${trackerCount == 1 ? '' : 's'}';
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: ListTile(
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (dragIndex != null) ...<Widget>[
              ReorderableDragStartListener(
                index: dragIndex!,
                child: Icon(
                  Icons.drag_handle,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 8),
            ],
            CircleAvatar(child: Text('$position')),
          ],
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (summary != null && summary!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  summary!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            if (eta != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'ETA to start: $eta',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '$tracker • added ${_fmtTimestamp(addedAt)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ],
        ),
        trailing: onRemove == null
            ? null
            : IconButton(
                key: removeKey,
                tooltip: 'Remove from queue',
                icon: const Icon(Icons.remove_circle_outline),
                onPressed: onRemove,
              ),
      ),
    );
  }
}

// ─── Active (running) row ───────────────────────────────────────────

/// The currently-running PRD, pinned at the top of the queue screen. It
/// carries a lock icon instead of a drag handle / position number and is
/// NOT wrapped in a `Dismissible` or `ReorderableListView` — it can be
/// neither reordered nor swiped away (PRD §4.2 / §7 constraint 4).
class _ActiveQueueRow extends StatelessWidget {
  const _ActiveQueueRow({
    required this.title,
    this.trackerCount,
    this.addedAt,
    this.summary,
  });

  final String title;
  final int? trackerCount;
  final DateTime? addedAt;
  final String? summary;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tracker = trackerCount == null
        ? 'tracker count unknown'
        : '$trackerCount task${trackerCount == 1 ? '' : 's'}';
    return Card(
      key: const Key('ralph-queue-active-row'),
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      color: scheme.surfaceContainerHighest,
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: scheme.primaryContainer,
          child: Icon(Icons.lock_outline, color: scheme.onPrimaryContainer),
        ),
        title: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                title,
                style: const TextStyle(fontWeight: FontWeight.w600),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            Chip(
              label: const Text('Running'),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (summary != null && summary!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  summary!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '$tracker • added ${_fmtTimestamp(addedAt)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Next-up strip ──────────────────────────────────────────────────

class _NextUpStrip extends StatelessWidget {
  const _NextUpStrip({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('ralph-queue-next-up'),
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Row(
        children: <Widget>[
          const Icon(Icons.skip_next),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Next up after current loop: $title',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

// ─── Queue-halted banner ────────────────────────────────────────────

class _QueueHaltedBanner extends StatelessWidget {
  const _QueueHaltedBanner({this.reason});

  final String? reason;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('ralph-queue-halted-banner'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.amber.shade100,
        border: Border(bottom: BorderSide(color: Colors.amber.shade700)),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.warning_amber, color: Colors.amber.shade900),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Queue halted${reason == null ? '' : ' because $reason'} — '
              'resolve the current loop before the next PRD runs.',
            ),
          ),
        ],
      ),
    );
  }
}

// ─── Bottom action bar ──────────────────────────────────────────────

class _ActionBar extends StatelessWidget {
  const _ActionBar({
    required this.busy,
    required this.canClear,
    required this.onAddPrd,
    required this.onClearAll,
  });

  final bool busy;
  final bool canClear;
  final VoidCallback? onAddPrd;
  final VoidCallback? onClearAll;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: <Widget>[
            Expanded(
              child: FilledButton.icon(
                key: const Key('ralph-queue-add-btn'),
                onPressed: onAddPrd,
                icon: const Icon(Icons.add),
                label: const Text('Add PRD'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: OutlinedButton.icon(
                key: const Key('ralph-queue-clear-btn'),
                onPressed: canClear ? onClearAll : null,
                icon: const Icon(Icons.clear_all),
                label: const Text('Clear all'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Error state ────────────────────────────────────────────────────

class _ErrorState extends StatelessWidget {
  const _ErrorState({super.key, required this.message, required this.onRetry});

  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 64),
          child: Column(
            children: <Widget>[
              const Icon(Icons.cloud_off, size: 48),
              const SizedBox(height: 12),
              Text(message, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              OutlinedButton(
                onPressed: () => unawaited(onRetry()),
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ─── Shared helpers ─────────────────────────────────────────────────

/// "2026-05-20 14:50" in the device's local time — compact, no `intl`
/// dependency. Falls back to a plain label when the server omitted the
/// timestamp.
String _fmtTimestamp(DateTime? dt) {
  if (dt == null) return 'unknown time';
  final l = dt.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${l.year}-${two(l.month)}-${two(l.day)} '
      '${two(l.hour)}:${two(l.minute)}';
}
