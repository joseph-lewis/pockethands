// Client-side Autopilot slash-command parser + dispatcher (PRD §6.2,
// §5.1, T-RP-K2).
//
// PRD §6.2 "Option A — Client-side parsing (recommended)": the chat
// input regex-matches the finite set of `/autopilot*` commands on
// submit and routes matched commands straight to the typed [RalphApi]
// client instead of the normal conversation send. This file is that
// router.
//
// User-facing surface (PRD §5.1 — the `/autopilot*` family + `/auto`):
//
//   /autopilot <text>            → POST  /ralph/start  (needs a PRD file)
//   /auto <text>      (alias)    → POST  /ralph/start  (needs a PRD file)
//   /autopilot-status            → GET   /ralph/status
//   /autopilot-progress          → GET   /ralph/progress
//   /autopilot-stream            → GET   /ralph/stream  (SSE)
//   /autopilot-tail   (alias)    → GET   /ralph/stream
//   /autopilot-watch  (alias)    → GET   /ralph/stream
//   /autopilot-live   (alias)    → GET   /ralph/stream
//   /autopilot-stop [force]      → POST  /ralph/stop
//   /autopilot-answer <id> <txt> → POST  /ralph/answer
//   /autopilot-queue             → GET   /ralph/queue
//   /autopilot-queue-list        → GET   /ralph/queue
//   /autopilot-queue-add         → POST  /ralph/queue/add (needs a PRD)
//   /autopilot-queue-remove <n>  → POST  /ralph/queue/remove
//   /autopilot-queue-clear       → POST  /ralph/queue/clear
//   /autopilot-review [<slug>]   → GET   /ralph/review
//
// The legacy `/ralph*` token family (`/ralph`, `/ralph-status`, …) is
// kept as a HIDDEN back-compat alias set: each `/ralph*` token parses
// identically to its `/autopilot*` counterpart but is never advertised
// in help/UI text (PRD §5.1). This protects muscle-memory, existing
// notifications, and docs. The wire endpoints stay `/ralph/*` and the
// internal identifiers ([RalphApi], `SlashCommandKind`) are unchanged.
//
// The natural-language variants ("morning report", "show me what
// autopilot is doing") are deliberately NOT matched here — per PRD §6.2
// they are the server-side microagents' job. This parser only ever
// matches the exact `/`-prefixed token set.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/conversations/manual_dynamic_workflow_action.dart'
    show suggestMaxAgents;
import 'ralph_api.dart';

// ─── Command vocabulary ─────────────────────────────────────────────

/// The distinct Ralph actions a slash command can map to. Several
/// command tokens collapse onto one kind: `/ralph-queue` and
/// `/ralph-queue-list` both → [queueList]; `/ralph-stream`, `-tail`,
/// `-watch`, `-live` all → [stream].
enum SlashCommandKind {
  /// `/ralph <text>` — start a loop (requires an attached PRD).
  start,

  /// `/ralph-status` — cheap status poll.
  status,

  /// `/ralph-progress` — rich morning-after report.
  progress,

  /// `/ralph-stream` (+ `-tail`/`-watch`/`-live`) — live SSE pane.
  stream,

  /// `/ralph-stop [force]` — stop the loop.
  stop,

  /// `/ralph-answer <id> <text>` — resolve a pending question.
  answer,

  /// `/ralph-queue` / `/ralph-queue-list` — list the queue.
  queueList,

  /// `/ralph-queue-add` — append a PRD (requires an attached PRD).
  queueAdd,

  /// `/ralph-queue-remove <pos|id>` — remove a queued entry.
  queueRemove,

  /// `/ralph-queue-clear` — empty the queue.
  queueClear,

  /// `/ralph-review [<slug>]` — list archives, or open one.
  review,

  /// `/workflow <task>` (+ `/fanout` alias) — explicit Lane B launch of a
  /// Dynamic Workflow (decompose → fan-out → synthesize). Unlike the rest of
  /// this family it does NOT hit the Autopilot REST API: the agent runs it via
  /// the `run_workflow` MCP tool, so dispatch returns a [SlashCommandWorkflowRequested]
  /// for the composer to launch (Dynamic Workflows PRD §3.2 Lane B, T-DW4).
  workflow,
}

// ─── Parsed command ─────────────────────────────────────────────────

/// A slash command recognised by [SlashCommandParser.parse].
class ParsedSlashCommand {
  const ParsedSlashCommand({
    required this.kind,
    required this.command,
    required this.args,
  });

  /// The Ralph action this command maps to.
  final SlashCommandKind kind;

  /// The matched command token, lower-cased and without the leading
  /// slash — e.g. `ralph-queue-add`. Aliases keep their typed form
  /// (`ralph-tail`), so the caller can tell which alias was used.
  final String command;

  /// Everything after the command token, trimmed. Empty when the
  /// command was typed bare (e.g. just `/ralph-status`).
  final String args;

  bool get hasArgs => args.isNotEmpty;

  @override
  String toString() => 'ParsedSlashCommand(/$command, args: "$args")';
}

/// Stateless regex parser for the `/ralph*` command family (PRD §6.2).
class SlashCommandParser {
  SlashCommandParser._();

  /// Command tokens longest-first so `/autopilot-queue-add` can never be
  /// shadowed by `/autopilot-queue`, nor `/autopilot-status` by
  /// `/autopilot` (the `$`-anchored pattern also enforces this, but the
  /// ordering is kept as belt-and-braces).
  ///
  /// The `autopilot*` family is the current user-facing surface (PRD
  /// §5.1). The legacy `ralph*` family is kept as a HIDDEN back-compat
  /// alias set — it parses identically but is never advertised in
  /// help/UI text. `/auto` is the short start alias.
  static const List<String> _tokens = <String>[
    // ── Autopilot family (current user-facing names) ──
    'autopilot-queue-remove',
    'autopilot-queue-clear',
    'autopilot-queue-list',
    'autopilot-queue-add',
    'autopilot-queue',
    'autopilot-status',
    'autopilot-progress',
    'autopilot-stream',
    'autopilot-tail',
    'autopilot-watch',
    'autopilot-live',
    'autopilot-stop',
    'autopilot-answer',
    'autopilot-review',
    'autopilot',
    // ── Ralph family (hidden back-compat aliases) ──
    'ralph-queue-remove',
    'ralph-queue-clear',
    'ralph-queue-list',
    'ralph-queue-add',
    'ralph-queue',
    'ralph-status',
    'ralph-progress',
    'ralph-stream',
    'ralph-tail',
    'ralph-watch',
    'ralph-live',
    'ralph-stop',
    'ralph-answer',
    'ralph-review',
    'ralph',
    // ── `/auto` — short start alias ──
    'auto',
    // ── Dynamic Workflows (Lane B) — explicit fan-out launch ──
    'workflow',
    'fanout',
  ];

  /// `^/(<token>)(\s+<args>)?$` — case-insensitive, args may span
  /// multiple lines. Input is trimmed before matching so trailing
  /// whitespace from the composer never breaks a bare command.
  static final RegExp _pattern = RegExp(
    '^/(${_tokens.join('|')})(?:\\s+([\\s\\S]+))?\$',
    caseSensitive: false,
  );

  static const Map<String, SlashCommandKind> _kinds = <String, SlashCommandKind>{
    // ── Autopilot family (current user-facing names) ──
    'autopilot': SlashCommandKind.start,
    'auto': SlashCommandKind.start,
    'autopilot-status': SlashCommandKind.status,
    'autopilot-progress': SlashCommandKind.progress,
    'autopilot-stream': SlashCommandKind.stream,
    'autopilot-tail': SlashCommandKind.stream,
    'autopilot-watch': SlashCommandKind.stream,
    'autopilot-live': SlashCommandKind.stream,
    'autopilot-stop': SlashCommandKind.stop,
    'autopilot-answer': SlashCommandKind.answer,
    'autopilot-queue': SlashCommandKind.queueList,
    'autopilot-queue-list': SlashCommandKind.queueList,
    'autopilot-queue-add': SlashCommandKind.queueAdd,
    'autopilot-queue-remove': SlashCommandKind.queueRemove,
    'autopilot-queue-clear': SlashCommandKind.queueClear,
    'autopilot-review': SlashCommandKind.review,
    // ── Ralph family (hidden back-compat aliases) ──
    'ralph': SlashCommandKind.start,
    'ralph-status': SlashCommandKind.status,
    'ralph-progress': SlashCommandKind.progress,
    'ralph-stream': SlashCommandKind.stream,
    'ralph-tail': SlashCommandKind.stream,
    'ralph-watch': SlashCommandKind.stream,
    'ralph-live': SlashCommandKind.stream,
    'ralph-stop': SlashCommandKind.stop,
    'ralph-answer': SlashCommandKind.answer,
    'ralph-queue': SlashCommandKind.queueList,
    'ralph-queue-list': SlashCommandKind.queueList,
    'ralph-queue-add': SlashCommandKind.queueAdd,
    'ralph-queue-remove': SlashCommandKind.queueRemove,
    'ralph-queue-clear': SlashCommandKind.queueClear,
    'ralph-review': SlashCommandKind.review,
    // ── Dynamic Workflows (Lane B) ──
    'workflow': SlashCommandKind.workflow,
    'fanout': SlashCommandKind.workflow,
  };

  /// Parses [text] into a [ParsedSlashCommand], or returns `null` when
  /// it is not a recognised `/ralph*` command (the composer then sends
  /// it through the normal chat path).
  static ParsedSlashCommand? parse(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty || !trimmed.startsWith('/')) return null;
    final match = _pattern.firstMatch(trimmed);
    if (match == null) return null;
    final command = match.group(1)!.toLowerCase();
    final kind = _kinds[command];
    if (kind == null) return null; // defensive — every token is mapped.
    return ParsedSlashCommand(
      kind: kind,
      command: command,
      args: (match.group(2) ?? '').trim(),
    );
  }

  /// True when [text] looks like a Ralph slash command — a cheap
  /// pre-check for the composer's submit handler.
  static bool isSlashCommand(String text) => parse(text) != null;
}

// ─── Attachment ─────────────────────────────────────────────────────

/// A PRD markdown file attached alongside `/ralph` or
/// `/ralph-queue-add`. Mirrors the file the user picks with the
/// shared attach widget (T-RP-K3.5).
class SlashCommandAttachment {
  const SlashCommandAttachment({
    required this.prdMarkdown,
    required this.filename,
  });

  /// The raw PRD text (NOT base64 — [RalphApi] encodes it).
  final String prdMarkdown;

  /// The original filename, e.g. `auth-refactor-prd.md`.
  final String filename;
}

// ─── Results ────────────────────────────────────────────────────────

/// Outcome of [SlashCommandHandler.dispatch]. Sealed so the composer
/// can `switch` over every variant exhaustively.
sealed class SlashCommandResult {
  const SlashCommandResult();
}

/// The command ran and the API call succeeded. [message] is a short
/// human-readable summary the composer surfaces back into the chat.
class SlashCommandSuccess extends SlashCommandResult {
  const SlashCommandSuccess(this.kind, this.message);

  final SlashCommandKind kind;
  final String message;

  @override
  String toString() => 'SlashCommandSuccess($kind, $message)';
}

/// The command could not run — bad arguments, or the API replied with
/// an error. [message] explains why, ready to show to the user.
class SlashCommandFailure extends SlashCommandResult {
  const SlashCommandFailure(this.message, {this.kind, this.statusCode});

  final String message;
  final SlashCommandKind? kind;

  /// HTTP status when the failure came from the server (else `null`).
  final int? statusCode;

  @override
  String toString() => 'SlashCommandFailure($message)';
}

/// The command needs a PRD file attached before it can run (`/ralph`
/// and `/ralph-queue-add`). The composer should prompt the user to
/// pick one with the shared attach widget, then re-dispatch.
class SlashCommandNeedsPrd extends SlashCommandResult {
  const SlashCommandNeedsPrd(this.kind, this.message);

  final SlashCommandKind kind;
  final String message;

  @override
  String toString() => 'SlashCommandNeedsPrd($kind)';
}

/// `/ralph-stream` (+ aliases) opened a live SSE connection. The
/// composer hands [events] to the stream screen (T-RP-K3.2).
class SlashCommandStreamOpened extends SlashCommandResult {
  const SlashCommandStreamOpened(this.events);

  final Stream<RalphStreamEvent> events;

  @override
  String toString() => 'SlashCommandStreamOpened()';
}

/// `/workflow <task>` (+ `/fanout`) requested an explicit Dynamic Workflow
/// launch (Lane B, T-DW4). Unlike the other variants this carries no API
/// result — the workflow runs through the `run_workflow` MCP tool, not the
/// Autopilot REST API. The composer takes [task] + the auto-suggested
/// [suggestedMaxAgents] cap, shows the cost-guardrail confirm sheet, and (on
/// confirm) frames the message into a `run_workflow` call and sends it.
class SlashCommandWorkflowRequested extends SlashCommandResult {
  const SlashCommandWorkflowRequested({
    required this.task,
    required this.suggestedMaxAgents,
  });

  /// The free-text task after `/workflow` / `/fanout`, trimmed.
  final String task;

  /// The launch-time `maxAgents` cap suggested from the task size (the confirm
  /// sheet surfaces it; the user can still cancel).
  final int suggestedMaxAgents;

  @override
  String toString() =>
      'SlashCommandWorkflowRequested(maxAgents: $suggestedMaxAgents)';
}

// ─── Handler ────────────────────────────────────────────────────────

/// Routes a [ParsedSlashCommand] to the matching [RalphApi] call.
///
/// Per-call [baseUrl] / [projectId] (rather than constructor-bound)
/// mirrors [RalphApi]'s own style — one handler instance serves every
/// conversation. Construct via [slashCommandHandlerProvider].
class SlashCommandHandler {
  const SlashCommandHandler({required RalphApi api}) : _api = api;

  final RalphApi _api;

  /// Dispatches [command] to its REST endpoint and wraps the outcome.
  ///
  /// [attachment] is the PRD file the user picked — required for
  /// [SlashCommandKind.start] and [SlashCommandKind.queueAdd]; ignored
  /// otherwise. When one of those commands is dispatched without an
  /// attachment the result is a [SlashCommandNeedsPrd] so the composer
  /// can prompt for the file.
  Future<SlashCommandResult> dispatch(
    ParsedSlashCommand command, {
    required String baseUrl,
    required String projectId,
    SlashCommandAttachment? attachment,
  }) async {
    try {
      // `await` inside the try so a RalphApiException from any async
      // branch is caught here (a bare `return _fn(...)` would let the
      // future's error escape uncaught).
      switch (command.kind) {
        case SlashCommandKind.start:
          return await _start(command, baseUrl, projectId, attachment);
        case SlashCommandKind.status:
          return await _status(baseUrl, projectId);
        case SlashCommandKind.progress:
          return await _progress(baseUrl, projectId);
        case SlashCommandKind.stream:
          return await _stream(baseUrl, projectId);
        case SlashCommandKind.stop:
          return await _stop(command, baseUrl, projectId);
        case SlashCommandKind.answer:
          return await _answer(command, baseUrl, projectId);
        case SlashCommandKind.queueList:
          return await _queueList(baseUrl, projectId);
        case SlashCommandKind.queueAdd:
          return await _queueAdd(baseUrl, projectId, attachment);
        case SlashCommandKind.queueRemove:
          return await _queueRemove(command, baseUrl, projectId);
        case SlashCommandKind.queueClear:
          return await _queueClear(baseUrl, projectId);
        case SlashCommandKind.review:
          return await _review(command, baseUrl, projectId);
        case SlashCommandKind.workflow:
          return _workflow(command);
      }
    } on RalphApiException catch (e) {
      return SlashCommandFailure(e.message,
          kind: command.kind, statusCode: e.statusCode);
    }
  }

  // ── /ralph ──────────────────────────────────────────────────────

  Future<SlashCommandResult> _start(
    ParsedSlashCommand command,
    String baseUrl,
    String projectId,
    SlashCommandAttachment? attachment,
  ) async {
    if (attachment == null) {
      return const SlashCommandNeedsPrd(
        SlashCommandKind.start,
        'Attach a PRD markdown file to start an Autopilot loop.',
      );
    }
    final result = await _api.start(
      baseUrl: baseUrl,
      projectId: projectId,
      prdMarkdown: attachment.prdMarkdown,
      branchSuffix: _slugify(command.args),
    );
    final eta = result.expectedCompletionEtaMin;
    return SlashCommandSuccess(
      SlashCommandKind.start,
      'Autopilot started on ${result.branch} — ${result.trackerCount} '
      'tasks${eta == null ? '' : ', ETA ~$eta min'}.',
    );
  }

  // ── /ralph-status ───────────────────────────────────────────────

  Future<SlashCommandResult> _status(String baseUrl, String projectId) async {
    final s = await _api.status(baseUrl: baseUrl, projectId: projectId);
    final queued =
        s.queuePendingCount > 0 ? ' (+${s.queuePendingCount} queued)' : '';
    return SlashCommandSuccess(
      SlashCommandKind.status,
      'Autopilot ${s.status} — ${s.trackerDone}/${s.trackerTotal} tasks, '
      'iter ${s.iterCurrent}$queued.',
    );
  }

  // ── /ralph-progress ─────────────────────────────────────────────

  Future<SlashCommandResult> _progress(
      String baseUrl, String projectId) async {
    final p = await _api.progress(baseUrl: baseUrl, projectId: projectId);
    final attention = p.attentionItems.isEmpty
        ? ''
        : ' — ${p.attentionItems.length} item(s) need attention';
    return SlashCommandSuccess(
      SlashCommandKind.progress,
      'Autopilot progress: ${p.progress.tasksDone}/${p.progress.tasksTotal} '
      'tasks, ${p.progress.itersRun} iters, ${p.commits.length} '
      'commits$attention.',
    );
  }

  // ── /ralph-stream (+ aliases) ───────────────────────────────────

  Future<SlashCommandResult> _stream(String baseUrl, String projectId) async {
    final events = await _api.stream(baseUrl: baseUrl, projectId: projectId);
    return SlashCommandStreamOpened(events);
  }

  // ── /ralph-stop ─────────────────────────────────────────────────

  Future<SlashCommandResult> _stop(
    ParsedSlashCommand command,
    String baseUrl,
    String projectId,
  ) async {
    // `/ralph-stop force` (or `now`) → hard kill; default is graceful.
    final lowered = command.args.toLowerCase();
    final graceful = !(lowered == 'force' || lowered == 'now');
    await _api.stop(
        baseUrl: baseUrl, projectId: projectId, graceful: graceful);
    return SlashCommandSuccess(
      SlashCommandKind.stop,
      graceful
          ? 'Stopping Autopilot after the current iter finishes.'
          : 'Autopilot stopped immediately.',
    );
  }

  // ── /ralph-answer ───────────────────────────────────────────────

  Future<SlashCommandResult> _answer(
    ParsedSlashCommand command,
    String baseUrl,
    String projectId,
  ) async {
    // First whitespace-delimited token is the question id; the rest is
    // the free-text answer.
    final match = RegExp(r'^(\S+)\s+([\s\S]+)$').firstMatch(command.args);
    if (match == null) {
      return const SlashCommandFailure(
        'Usage: /autopilot-answer <question-id> <your answer>',
        kind: SlashCommandKind.answer,
      );
    }
    await _api.answer(
      baseUrl: baseUrl,
      projectId: projectId,
      questionId: match.group(1)!,
      answerMarkdown: match.group(2)!.trim(),
    );
    return SlashCommandSuccess(
      SlashCommandKind.answer,
      'Answered ${match.group(1)} — Autopilot will resume on the next iter.',
    );
  }

  // ── /ralph-queue, /ralph-queue-list ─────────────────────────────

  Future<SlashCommandResult> _queueList(
      String baseUrl, String projectId) async {
    final queue =
        await _api.queueList(baseUrl: baseUrl, projectId: projectId);
    if (queue.entries.isEmpty) {
      return const SlashCommandSuccess(
        SlashCommandKind.queueList,
        'The Autopilot queue is empty.',
      );
    }
    final next = queue.entries.first;
    return SlashCommandSuccess(
      SlashCommandKind.queueList,
      '${queue.entries.length} PRD(s) queued — next: '
      '${next.prdTitle ?? next.prdPath}.',
    );
  }

  // ── /ralph-queue-add ────────────────────────────────────────────

  Future<SlashCommandResult> _queueAdd(
    String baseUrl,
    String projectId,
    SlashCommandAttachment? attachment,
  ) async {
    if (attachment == null) {
      return const SlashCommandNeedsPrd(
        SlashCommandKind.queueAdd,
        'Attach a PRD markdown file to add it to the Autopilot queue.',
      );
    }
    final entry = await _api.queueAdd(
      baseUrl: baseUrl,
      projectId: projectId,
      prdMarkdown: attachment.prdMarkdown,
      prdFilename: attachment.filename,
    );
    return SlashCommandSuccess(
      SlashCommandKind.queueAdd,
      'Queued ${entry.prdTitle ?? entry.prdPath}.',
    );
  }

  // ── /ralph-queue-remove ─────────────────────────────────────────

  Future<SlashCommandResult> _queueRemove(
    ParsedSlashCommand command,
    String baseUrl,
    String projectId,
  ) async {
    if (command.args.isEmpty) {
      return const SlashCommandFailure(
        'Usage: /autopilot-queue-remove <position|id>',
        kind: SlashCommandKind.queueRemove,
      );
    }
    final removed = await _api.queueRemove(
      baseUrl: baseUrl,
      projectId: projectId,
      target: command.args,
    );
    return SlashCommandSuccess(
      SlashCommandKind.queueRemove,
      'Removed ${removed.prdTitle ?? removed.prdPath} from the queue.',
    );
  }

  // ── /ralph-queue-clear ──────────────────────────────────────────

  Future<SlashCommandResult> _queueClear(
      String baseUrl, String projectId) async {
    final cleared =
        await _api.queueClear(baseUrl: baseUrl, projectId: projectId);
    return SlashCommandSuccess(
      SlashCommandKind.queueClear,
      cleared == 0
          ? 'The Autopilot queue was already empty.'
          : 'Cleared $cleared PRD(s) from the Autopilot queue.',
    );
  }

  // ── /ralph-review ───────────────────────────────────────────────

  Future<SlashCommandResult> _review(
    ParsedSlashCommand command,
    String baseUrl,
    String projectId,
  ) async {
    // With a slug → open that archive's report; bare → list archives.
    final slug = command.args.isEmpty ? null : command.args;
    final result = await _api.review(
      baseUrl: baseUrl,
      projectId: projectId,
      archive: slug,
    );
    switch (result) {
      case RalphReviewArchiveList(:final archives):
        if (archives.isEmpty) {
          return const SlashCommandSuccess(
            SlashCommandKind.review,
            'No archived Autopilot runs yet.',
          );
        }
        return SlashCommandSuccess(
          SlashCommandKind.review,
          '${archives.length} archived run(s): '
          '${archives.map((a) => a.slug).join(', ')}.',
        );
      case RalphReviewReport(:final report):
        return SlashCommandSuccess(
          SlashCommandKind.review,
          'Archive $slug — ${report.progress.tasksDone}/'
          '${report.progress.tasksTotal} tasks, '
          '${report.commits.length} commits.',
        );
    }
  }

  // ── /workflow, /fanout (Dynamic Workflows, Lane B) ──────────────

  /// `/workflow <task>` / `/fanout <task>` — explicit Lane B launch (T-DW4).
  /// This is a CLIENT-side hand-off, not a REST call: the workflow runs via the
  /// `run_workflow` MCP tool, so we just validate the task is present and return
  /// it (with the auto-suggested `maxAgents` cap) for the composer to confirm +
  /// launch. Synchronous — no `await`, no [RalphApi] — but kept inside
  /// [dispatch]'s try so its signature matches the other branches.
  SlashCommandResult _workflow(ParsedSlashCommand command) {
    if (command.args.isEmpty) {
      return const SlashCommandFailure(
        'Usage: /workflow <task> — describe the wide job to fan out.',
        kind: SlashCommandKind.workflow,
      );
    }
    return SlashCommandWorkflowRequested(
      task: command.args,
      suggestedMaxAgents: suggestMaxAgents(command.args),
    );
  }

  // ── helpers ─────────────────────────────────────────────────────

  /// Turns the free-text after `/ralph` into a git-branch-safe suffix
  /// (`ralph/<ts>-<suffix>`). Returns `null` when nothing usable is
  /// left, so [RalphApi.start] falls back to its timestamp-only branch.
  static String? _slugify(String input) {
    final slug = input
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    if (slug.isEmpty) return null;
    if (slug.length <= 40) return slug;
    return slug.substring(0, 40).replaceAll(RegExp(r'-+$'), '');
  }
}

/// Riverpod-injectable handler, built on [ralphApiProvider] so every
/// dispatched command carries the active account's JWT.
final slashCommandHandlerProvider = Provider<SlashCommandHandler>((ref) {
  return SlashCommandHandler(api: ref.watch(ralphApiProvider));
});
