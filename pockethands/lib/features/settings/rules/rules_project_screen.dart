// Rules tab — Project side. M6 tracker line: "Rules tab — Project
// side (read-only via `/app-conversations/{id}/skills`)" — PRD §7.7
// "Rules tab (skills)":
//
//   > Sub-tabs: Global (user-level, `~/.openhands/microagents/`) |
//   > Project (read-only viewer for the currently selected
//   > project's `.openhands/microagents/`).
//   > Project tab: read-only list (rules live in the repo; agent
//   > edits them via PRs).
//   > Each rule preview is rendered markdown with collapse/expand.
//
// Implementation notes:
//   - The endpoint is keyed by `conversation_id`, not by repo. We
//     mount the screen at `/conversations/:id/rules` and reach it
//     from the ChatScreen overflow menu ("View rules"). This keeps
//     the "currently selected project" context unambiguous — the
//     user is staring at a conversation tied to one repo.
//   - The endpoint returns ALL skills active for the conversation
//     (global + user + repo + sub-repo, per PRD §4.7). We group by
//     scope: repo-loaded entries headline (the canonical "Project"
//     content); global entries are surfaced underneath so the user
//     can confirm what the agent is actually following without
//     bouncing to the Global tab. "Other" (org, system) entries
//     appear last when present.
//   - This screen is READ-ONLY (PRD §7.7) — no edit/delete buttons.
//     The agent edits repo skills via PRs.
//
// Per-user isolation is the auth interceptor's job (PRD §3.6): the
// JWT pins the conversation to its owner; an unauthorized id 404s.

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/server/server_config.dart';
import 'conversation_skills_service.dart';

// ─── Controller ───────────────────────────────────────────────────

@immutable
class ProjectRulesState {
  const ProjectRulesState({
    this.isLoading = false,
    this.skills = const <ConversationSkill>[],
    this.unauthorized = false,
    this.notFound = false,
    this.lastError,
  });

  /// True while the GET is in flight.
  final bool isLoading;

  /// Last-fetched skills, already sorted by scope+name in the
  /// service.
  final List<ConversationSkill> skills;

  /// 401/403 on the last call → user lost their JWT.
  final bool unauthorized;

  /// 404 → conversation doesn't exist (or isn't this user's).
  final bool notFound;

  /// Most recent error message (cleared on the next successful
  /// refresh).
  final String? lastError;

  ProjectRulesState copyWith({
    bool? isLoading,
    List<ConversationSkill>? skills,
    bool? unauthorized,
    bool? notFound,
    String? lastError,
    bool clearLastError = false,
  }) {
    return ProjectRulesState(
      isLoading: isLoading ?? this.isLoading,
      skills: skills ?? this.skills,
      unauthorized: unauthorized ?? this.unauthorized,
      notFound: notFound ?? this.notFound,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
    );
  }
}

class ProjectRulesController extends StateNotifier<ProjectRulesState> {
  ProjectRulesController({
    required Ref ref,
    required String conversationId,
  })  : _ref = ref,
        _conversationId = conversationId,
        super(const ProjectRulesState());

  final Ref _ref;
  final String _conversationId;

  Future<void> refresh() async {
    state = state.copyWith(
      isLoading: true,
      clearLastError: true,
      unauthorized: false,
      notFound: false,
    );
    final service = _ref.read(conversationSkillsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.list(
      baseUrl: baseUrl,
      conversationId: _conversationId,
    );
    if (!mounted) return;
    switch (r) {
      case ListConversationSkillsOk(:final skills):
        state = state.copyWith(isLoading: false, skills: skills);
      case ListConversationSkillsUnauthorized():
        state = state.copyWith(
          isLoading: false,
          unauthorized: true,
          lastError: 'Your session expired. Please sign in again.',
        );
      case ListConversationSkillsNotFound():
        state = state.copyWith(
          isLoading: false,
          notFound: true,
          lastError: 'Conversation not found.',
        );
      case ListConversationSkillsError(:final message):
        state = state.copyWith(isLoading: false, lastError: message);
    }
  }
}

/// Family-scoped by conversation id so two open chats don't share
/// state. autoDispose so we drop state on pop.
final projectRulesControllerProvider = StateNotifierProvider.autoDispose
    .family<ProjectRulesController, ProjectRulesState, String>(
  (ref, conversationId) {
    final c = ProjectRulesController(
      ref: ref,
      conversationId: conversationId,
    );
    // ignore: discarded_futures
    c.refresh();
    return c;
  },
);

// ─── Screen ───────────────────────────────────────────────────────

class RulesProjectScreen extends ConsumerWidget {
  const RulesProjectScreen({super.key, required this.conversationId});

  /// Conversation whose loaded skills we're viewing.
  final String conversationId;

  /// Route path — registered in `app.dart`. The conversation id is a
  /// path parameter (UUIDs are opaque and contain no `/`).
  static const String routePath = '/conversations/:id/rules';
  static const String routeName = 'rules-project';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(projectRulesControllerProvider(conversationId));
    final ctrl =
        ref.read(projectRulesControllerProvider(conversationId).notifier);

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
    } else if (state.notFound) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [SizedBox(height: 96), _NotFound()],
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
      body = _GroupedList(skills: state.skills);
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Project rules'),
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

// ─── Grouped list ────────────────────────────────────────────────

class _GroupedList extends StatelessWidget {
  const _GroupedList({required this.skills});
  final List<ConversationSkill> skills;

  @override
  Widget build(BuildContext context) {
    final repo = <ConversationSkill>[];
    final global = <ConversationSkill>[];
    final other = <ConversationSkill>[];
    for (final s in skills) {
      switch (s.scope) {
        case SkillScope.repo:
          repo.add(s);
        case SkillScope.global:
          global.add(s);
        case SkillScope.other:
          other.add(s);
      }
    }

    final children = <Widget>[];
    // UX fix batch 2026-06-04 (#11): a plain-language explainer at the top so
    // a non-power-user understands WHAT this page is — the names below are
    // skill/rule files (e.g. add-javadoc), they're READ-ONLY here, and the
    // agent changes them by editing repo files / opening PRs. Without this the
    // page reads as a confusing wall of jargon with no edit affordance.
    children.add(const _RulesExplainer());

    if (repo.isNotEmpty) {
      children.add(const _SectionHeader(
        title: 'In this repository',
        subtitle:
            "Rules the agent picked up from this repo's "
            '.openhands/microagents/ folder. The agent follows these '
            'automatically; change them by editing those files (it opens a PR).',
        keySuffix: 'repo',
      ));
      for (final s in repo) {
        children.add(_RuleTile(skill: s));
        children.add(const Divider(height: 1));
      }
    } else {
      // Explicit "no repo skills" affordance so the user understands
      // why the section is missing — the conversation could legit
      // have only global skills loaded.
      children.add(const _SectionHeader(
        title: 'In this repository',
        subtitle: "This repo doesn't define any of its own rules yet. Add "
            'markdown files to .openhands/microagents/ in the repo and start '
            'a new chat to load them.',
        keySuffix: 'repo',
      ));
      children.add(const SizedBox(height: 8));
    }

    if (global.isNotEmpty) {
      children.add(const _SectionHeader(
        title: 'From your global rules',
        subtitle:
            'Your personal rules that apply to every project. Edit these '
            'on the Rules → Global screen.',
        keySuffix: 'global',
      ));
      for (final s in global) {
        children.add(_RuleTile(skill: s));
        children.add(const Divider(height: 1));
      }
    }

    // "Other" = org-level / system skills the server injects. This is the
    // noisy section the user called out — collapse it behind a tap so it
    // doesn't dominate the page. Closed by default.
    if (other.isNotEmpty) {
      children.add(_CollapsibleOtherSection(skills: other));
    }

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: children,
    );
  }
}

/// Plain-language header card explaining what the Project Rules page is and
/// why nothing is editable here (UX fix #11). Mirrors the read-only lock icon
/// on each tile with words.
class _RulesExplainer extends StatelessWidget {
  const _RulesExplainer();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      key: const ValueKey('project-rules-explainer'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.info_outline, size: 20, color: scheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'What the agent follows in this chat',
                    style: theme.textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'These are the "rules" (a.k.a. skills/microagents) the '
                    'agent is following right now — each name is a rule file. '
                    'This screen is read-only: rules live in your repo and '
                    'global config, and the agent updates them by editing '
                    'those files (opening a pull request). Tap "Show preview" '
                    'on any rule to read it.',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The "Other" (org/system) group, collapsed behind a tap. This is the noisy
/// system content the user flagged — hidden by default so the page leads with
/// the rules that actually matter (repo + global). UX fix #11.
class _CollapsibleOtherSection extends StatefulWidget {
  const _CollapsibleOtherSection({required this.skills});
  final List<ConversationSkill> skills;

  @override
  State<_CollapsibleOtherSection> createState() =>
      _CollapsibleOtherSectionState();
}

class _CollapsibleOtherSectionState extends State<_CollapsibleOtherSection> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final count = widget.skills.length;
    return Column(
      key: const ValueKey('project-rules-section-other'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          key: const ValueKey('project-rules-other-toggle'),
          onTap: () => setState(() => _expanded = !_expanded),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'System & org rules ($count)',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: scheme.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Built-in rules the platform adds for every chat. '
                        'Usually safe to ignore.',
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                Icon(
                  _expanded ? Icons.expand_less : Icons.expand_more,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
        if (_expanded)
          for (final s in widget.skills) ...[
            _RuleTile(skill: s),
            const Divider(height: 1),
          ],
      ],
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.title,
    required this.subtitle,
    required this.keySuffix,
  });

  final String title;
  final String subtitle;
  final String keySuffix;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      key: ValueKey('project-rules-section-$keySuffix'),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              color: scheme.primary,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            subtitle,
            style: theme.textTheme.bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

// ─── Row tile (read-only — no edit/delete) ────────────────────────

class _RuleTile extends StatefulWidget {
  const _RuleTile({required this.skill});
  final ConversationSkill skill;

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

    return Column(
      key: ValueKey('project-rule-tile-${widget.skill.name}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          title: Text(widget.skill.name),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (triggers.isEmpty)
                Text(
                  'Always-on',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                )
              else
                Wrap(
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
                          horizontal: 4,
                          vertical: 6,
                        ),
                        child: Text(
                          '+${triggers.length - 4} more',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
              if (widget.skill.sourcePath != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    widget.skill.sourcePath!,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontFamily: 'monospace',
                      fontFamilyFallback: const <String>[
                        'Menlo',
                        'Consolas',
                        'Courier',
                      ],
                    ),
                  ),
                ),
            ],
          ),
          trailing: const Icon(Icons.lock_outline, size: 18),
        ),
        InkWell(
          key: ValueKey('project-rule-toggle-${widget.skill.name}'),
          onTap: () => setState(() => _expanded = !_expanded),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 6,
            ),
            child: Row(
              children: [
                Icon(
                  _expanded ? Icons.expand_less : Icons.expand_more,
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
              key: ValueKey('project-rule-preview-${widget.skill.name}'),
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

// ─── Empty / unauthorized / not-found / error states ──────────────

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
            Text('No rules loaded', style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              'This conversation has no global or repo skills active. '
              'Add markdown files to ~/.openhands/microagents/ or to '
              "the repo's .openhands/microagents/ directory.",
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

class _NotFound extends StatelessWidget {
  const _NotFound();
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
            Icon(Icons.help_outline,
                size: 64, color: scheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text('Conversation not found', style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              "We couldn't find this conversation on the server. It "
              'may have been deleted, or it belongs to a different '
              'account.',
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
