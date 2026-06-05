// Rules tab — Global side (M6 tracker line: "Rules tab — Global side
// (after applying server patch §5.2)") — PRD §7.7 "Rules tab (skills)":
//
//   - Sub-tabs: Global (user-level, `~/.openhands/microagents/`) |
//     Project (read-only viewer for the currently selected
//     project's `.openhands/microagents/`).
//   - Global tab: list of rules with name and trigger preview.
//   - "+" → create new with name + content + optional trigger
//     keywords.
//   - Edit / delete on tap / long-press.
//   - Each rule preview is rendered markdown with collapse/expand.
//
// This iteration covers the GLOBAL side only. The PRD project side
// is a separate tracker line ("Rules tab — Project side (read-only
// via `/app-conversations/{id}/skills`)") and is intentionally left
// for the next iter — see the strict no-drift guardrail rule.
//
// Deliberate scope cuts:
//   - No sub-tabs widget yet. The project-side tracker item will
//     add a parent `RulesScreen` that wraps both tabs; this screen
//     mounts standalone at `/settings/rules` for now so deep links
//     work, and that path can host the TabBar when the sibling
//     lands.
//   - Trigger keywords live INSIDE the markdown content as YAML
//     frontmatter (PRD §4.7 — "Skills live in markdown files with
//     YAML frontmatter"). The form exposes a single `content`
//     textarea; the server parses the frontmatter and returns
//     `triggers` in the next list-refresh. Splitting frontmatter
//     into a structured triggers chips input is a polish task.
//
// Per-user isolation is handled by the auth interceptor (PRD §3.6):
// every list / save / delete lands against the active account's
// `~/.openhands/microagents/`, scoped server-side by `user_id`.

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/cache/cache_scope.dart';
import '../../../core/server/server_config.dart';
import '../settings_cache_repository.dart';
import 'user_skills_service.dart';

// ─── List state controller ────────────────────────────────────────

@immutable
class RulesListState {
  const RulesListState({
    this.isLoading = false,
    this.skills = const <UserSkill>[],
    this.unauthorized = false,
    this.lastError,
    this.busyName,
  });

  /// True while `GET /user-skills` is in flight.
  final bool isLoading;

  /// Last-fetched rule list (alphabetical).
  final List<UserSkill> skills;

  /// 401/403 observed on the last call.
  final bool unauthorized;

  /// Most recent error message (null after a successful refresh).
  final String? lastError;

  /// Name of the rule currently being saved/deleted (drives the
  /// row-level spinner). Null when nothing is in flight.
  final String? busyName;

  RulesListState copyWith({
    bool? isLoading,
    List<UserSkill>? skills,
    bool? unauthorized,
    String? lastError,
    bool clearLastError = false,
    String? busyName,
    bool clearBusyName = false,
  }) {
    return RulesListState(
      isLoading: isLoading ?? this.isLoading,
      skills: skills ?? this.skills,
      unauthorized: unauthorized ?? this.unauthorized,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
      busyName: clearBusyName ? null : (busyName ?? this.busyName),
    );
  }
}

class RulesListController extends StateNotifier<RulesListState> {
  RulesListController({required Ref ref})
      : _ref = ref,
        super(const RulesListState());

  final Ref _ref;

  /// (Re)fetch the global rules list.
  ///
  /// T-C7b-2b — cache-first (PRD §5 T-C7): paint the last-known global rules
  /// from [SettingsCacheRepository] instantly (offline + perf win), then
  /// revalidate against the network. A successful GET persists the fresh list
  /// for the next cold/offline launch; an offline/failed GET keeps the cached
  /// list and swallows the error (never wipe a good cache) — the typed error
  /// only surfaces when there was nothing cached to fall back to.
  Future<void> refresh() async {
    state = state.copyWith(isLoading: true, clearLastError: true);

    final cache = _ref.read(settingsCacheRepositoryProvider);
    final scope = _ref.read(cacheScopeProvider);

    // 1. Cache-first paint. `readBlob` never throws (null on cold/unavailable),
    // so it's safe to await on the load path. The global rules are stored as a
    // JSON list of UserSkill blobs (an empty list is a real "no rules" value).
    final cached = _decodeCachedSkills(
      await cache.readBlob(scope: scope, key: SettingsCacheKeys.rulesGlobal),
    );
    if (!mounted) return;
    final hadCache = cached != null;
    if (hadCache) {
      state = state.copyWith(
        isLoading: false,
        unauthorized: false,
        skills: cached,
      );
    }

    // 2. Revalidate against the server.
    final service = _ref.read(userSkillsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.list(baseUrl: baseUrl);
    if (!mounted) return;
    switch (r) {
      case ListUserSkillsOk(:final skills):
        state = state.copyWith(
          isLoading: false,
          unauthorized: false,
          skills: skills,
        );
        // Persist the fresh list for the next cold/offline launch.
        await cache.writeBlob(
          scope: scope,
          key: SettingsCacheKeys.rulesGlobal,
          value: skills.map((s) => s.toJson()).toList(),
        );
      case ListUserSkillsUnauthorized():
        state = state.copyWith(
          isLoading: false,
          unauthorized: true,
          lastError: 'Your session expired. Please sign in again.',
        );
      case ListUserSkillsError(:final message):
        // Offline / failed fetch: if we already painted a cached list, keep it
        // and swallow the error; otherwise surface the typed error as before.
        state = hadCache
            ? state.copyWith(isLoading: false)
            : state.copyWith(isLoading: false, lastError: message);
    }
  }

  /// Decode a cached blob (a JSON `List` of UserSkill maps) back into models.
  /// Returns `null` for a cold/absent/corrupt cache so the caller can tell
  /// "no cache" apart from "cached an empty list" (a real "no rules" value).
  static List<UserSkill>? _decodeCachedSkills(Object? raw) {
    if (raw is! List) return null;
    final out = <UserSkill>[];
    for (final item in raw) {
      final s = UserSkill.fromJson(item);
      if (s != null) out.add(s);
    }
    return List<UserSkill>.unmodifiable(out);
  }

  /// Wrap a PUT — used by both create and edit. Refreshes the list
  /// on success so the caller doesn't have to.
  Future<SaveUserSkillResult> saveSkill({
    required String name,
    required String content,
  }) async {
    state = state.copyWith(busyName: name, clearLastError: true);
    final service = _ref.read(userSkillsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.save(
      baseUrl: baseUrl,
      name: name,
      content: content,
    );
    if (!mounted) return r;
    state = state.copyWith(clearBusyName: true);
    if (r is SaveUserSkillOk) {
      await refresh();
    } else if (r is SaveUserSkillUnauthorized) {
      state = state.copyWith(unauthorized: true);
    } else if (r is SaveUserSkillError) {
      state = state.copyWith(lastError: r.message);
    }
    return r;
  }

  Future<DeleteUserSkillResult> deleteSkill(String name) async {
    state = state.copyWith(busyName: name, clearLastError: true);
    final service = _ref.read(userSkillsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.delete(baseUrl: baseUrl, name: name);
    if (!mounted) return r;
    state = state.copyWith(clearBusyName: true);
    if (r is DeleteUserSkillOk) {
      await refresh();
    } else if (r is DeleteUserSkillUnauthorized) {
      state = state.copyWith(unauthorized: true);
    } else if (r is DeleteUserSkillError) {
      state = state.copyWith(lastError: r.message);
    }
    return r;
  }
}

final rulesListControllerProvider = StateNotifierProvider.autoDispose<
    RulesListController, RulesListState>((ref) {
  final c = RulesListController(ref: ref);
  // ignore: discarded_futures
  c.refresh();
  return c;
});

// ─── Screen ───────────────────────────────────────────────────────

class RulesGlobalScreen extends ConsumerWidget {
  const RulesGlobalScreen({super.key});

  /// Route path — registered in `app.dart`. Reserved for the future
  /// `RulesScreen` parent that will host both Global and Project
  /// tabs; for now the standalone Global view mounts here directly.
  static const String routePath = '/settings/rules';
  static const String routeName = 'rules-global';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(rulesListControllerProvider);
    final ctrl = ref.read(rulesListControllerProvider.notifier);

    Widget body;
    if (state.isLoading && state.skills.isEmpty) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 120),
          Center(child: CircularProgressIndicator()),
          SizedBox(height: 16),
          Center(child: Text('Loading rules…')),
        ],
      );
    } else if (state.unauthorized) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [SizedBox(height: 96), _Unauthorized()],
      );
    } else if (state.lastError != null && state.skills.isEmpty) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 96),
          _LoadFailed(message: state.lastError!),
        ],
      );
    } else if (state.skills.isEmpty) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [SizedBox(height: 96), _EmptyState()],
      );
    } else {
      body = ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: state.skills.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, i) {
          final s = state.skills[i];
          return _RuleTile(
            skill: s,
            isBusy: state.busyName == s.name,
            onEdit: () => _openEditor(context, ref, existing: s),
            onDelete: () => _confirmDelete(context, ref, s),
          );
        },
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Rules'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: state.isLoading ? null : ctrl.refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      floatingActionButton: state.unauthorized
          ? null
          : FloatingActionButton.extended(
              key: const ValueKey('rules-global-create-fab'),
              onPressed: () => _openEditor(context, ref),
              icon: const Icon(Icons.add),
              label: const Text('New rule'),
            ),
      body: RefreshIndicator(
        onRefresh: ctrl.refresh,
        child: body,
      ),
    );
  }

  Future<void> _openEditor(
    BuildContext context,
    WidgetRef ref, {
    UserSkill? existing,
  }) async {
    final result = await Navigator.of(context).push<_EditorResult>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _RuleEditorPage(existing: existing),
      ),
    );
    if (result == null) return;
    final ctrl = ref.read(rulesListControllerProvider.notifier);
    final r = await ctrl.saveSkill(
      name: result.name,
      content: result.content,
    );
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    switch (r) {
      case SaveUserSkillOk():
        messenger?.showSnackBar(
          SnackBar(content: Text('Saved "${result.name}"')),
        );
      case SaveUserSkillUnauthorized():
        messenger?.showSnackBar(
          const SnackBar(
            content:
                Text('Your session expired. Please sign in again.'),
          ),
        );
      case SaveUserSkillError(:final message):
        messenger?.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _confirmDelete(
    BuildContext context,
    WidgetRef ref,
    UserSkill skill,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Delete rule?'),
        content: Text(
          '"${skill.name}" will be removed from your global rules. '
          'This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final r = await ref
        .read(rulesListControllerProvider.notifier)
        .deleteSkill(skill.name);
    if (!context.mounted) return;
    switch (r) {
      case DeleteUserSkillOk():
        messenger?.showSnackBar(
          SnackBar(content: Text('Deleted "${skill.name}"')),
        );
      case DeleteUserSkillUnauthorized():
        messenger?.showSnackBar(
          const SnackBar(
            content:
                Text('Your session expired. Please sign in again.'),
          ),
        );
      case DeleteUserSkillError(:final message):
        messenger?.showSnackBar(SnackBar(content: Text(message)));
    }
  }
}

// ─── Row tile ─────────────────────────────────────────────────────

class _RuleTile extends StatefulWidget {
  const _RuleTile({
    required this.skill,
    required this.isBusy,
    required this.onEdit,
    required this.onDelete,
  });

  final UserSkill skill;
  final bool isBusy;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  State<_RuleTile> createState() => _RuleTileState();
}

class _RuleTileState extends State<_RuleTile> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final triggers = widget.skill.triggers;

    final trailing = widget.isBusy
        ? const SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : PopupMenuButton<String>(
            key: ValueKey('rule-overflow-${widget.skill.name}'),
            onSelected: (v) {
              if (v == 'edit') widget.onEdit();
              if (v == 'delete') widget.onDelete();
            },
            itemBuilder: (_) => const [
              PopupMenuItem<String>(value: 'edit', child: Text('Edit')),
              PopupMenuItem<String>(value: 'delete', child: Text('Delete')),
            ],
          );

    return Column(
      key: ValueKey('rule-tile-${widget.skill.name}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          onTap: widget.isBusy ? null : widget.onEdit,
          onLongPress: widget.isBusy ? null : widget.onDelete,
          title: Text(widget.skill.name),
          subtitle: triggers.isEmpty
              ? Text(
                  'Always-on',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                )
              : Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final t in triggers.take(4))
                      Chip(
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize:
                            MaterialTapTargetSize.shrinkWrap,
                        label: Text(t, style: theme.textTheme.labelSmall),
                      ),
                    if (triggers.length > 4)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 4, vertical: 6),
                        child: Text(
                          '+${triggers.length - 4} more',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
          trailing: trailing,
        ),
        InkWell(
          key: ValueKey('rule-toggle-${widget.skill.name}'),
          onTap: () => setState(() => _expanded = !_expanded),
          child: Padding(
            padding: const EdgeInsets.symmetric(
                horizontal: 16, vertical: 6),
            child: Row(
              children: [
                Icon(
                  _expanded
                      ? Icons.expand_less
                      : Icons.expand_more,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Text(
                  _expanded ? 'Hide preview' : 'Show preview',
                  style: theme.textTheme.labelMedium
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
        if (_expanded)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Container(
              key: ValueKey('rule-preview-${widget.skill.name}'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: widget.skill.content.trim().isEmpty
                  ? Text(
                      '(empty)',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        fontStyle: FontStyle.italic,
                      ),
                    )
                  : MarkdownBody(
                      data: widget.skill.content,
                      selectable: true,
                    ),
            ),
          ),
      ],
    );
  }
}

// ─── Editor page ──────────────────────────────────────────────────

class _EditorResult {
  const _EditorResult(this.name, this.content);
  final String name;
  final String content;
}

class _RuleEditorPage extends StatefulWidget {
  const _RuleEditorPage({this.existing});
  final UserSkill? existing;

  @override
  State<_RuleEditorPage> createState() => _RuleEditorPageState();
}

class _RuleEditorPageState extends State<_RuleEditorPage> {
  late final TextEditingController _name;
  late final TextEditingController _content;
  String? _nameError;

  bool get _isEditing => widget.existing != null;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.existing?.name ?? '');
    _content =
        TextEditingController(text: widget.existing?.content ?? '');
    _name.addListener(_validate);
    _content.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _name.dispose();
    _content.dispose();
    super.dispose();
  }

  void _validate() {
    final v = _name.text.trim();
    final err = v.isEmpty
        ? 'Name is required.'
        : (UserSkillsService.isValidName(v)
            ? null
            : 'Use only letters, numbers, underscores, or hyphens.');
    if (err != _nameError) {
      setState(() => _nameError = err);
    }
  }

  bool get _canSave =>
      _nameError == null &&
      _name.text.trim().isNotEmpty &&
      _content.text.trim().isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(_isEditing ? 'Edit rule' : 'New rule'),
        actions: [
          TextButton(
            key: const ValueKey('rule-editor-save'),
            onPressed: _canSave
                ? () => Navigator.of(context).pop(
                      _EditorResult(_name.text.trim(), _content.text),
                    )
                : null,
            child: const Text('Save'),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              'Global rules live in ~/.openhands/microagents/. They '
              "apply to every project you start a chat in. Optional "
              'YAML frontmatter at the top declares trigger keywords.',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('rule-editor-name'),
              controller: _name,
              readOnly: _isEditing,
              decoration: InputDecoration(
                labelText: 'Name',
                helperText: _isEditing
                    ? 'File name is fixed (rename via delete + recreate).'
                    : 'Letters, numbers, _ and - only. ".md" added '
                        'automatically.',
                errorText: _isEditing ? null : _nameError,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('rule-editor-content'),
              controller: _content,
              minLines: 12,
              maxLines: 24,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontFamilyFallback: <String>[
                  'Menlo',
                  'Consolas',
                  'Courier',
                ],
              ),
              decoration: const InputDecoration(
                labelText: 'Content (markdown + optional frontmatter)',
                hintText: '---\n'
                    'triggers: [flutter, dart]\n'
                    '---\n\n'
                    'Always prefer composition over inheritance…',
                border: OutlineInputBorder(),
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }
}

// ─── Empty / error / unauthorized states ──────────────────────────

class _EmptyState extends StatelessWidget {
  const _EmptyState();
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
            Icon(Icons.rule_folder_outlined,
                size: 64, color: scheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text('No global rules yet', style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Tap "New rule" to add markdown that the agent will '
              'load on every conversation.',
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
            Icon(Icons.lock_person_outlined,
                size: 64, color: scheme.onSurfaceVariant),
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

class _LoadFailed extends StatelessWidget {
  const _LoadFailed({required this.message});
  final String message;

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
            Icon(Icons.error_outline, size: 64, color: scheme.error),
            const SizedBox(height: 12),
            Text("Couldn't load rules", style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              message,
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
