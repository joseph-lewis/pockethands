// InstallHubScreen — the TestFlight-style install list (Install Hub PRD §4, T4).
//
// Lists every installable target the server's manifest scan found for a repo:
// **Websites** section first, then **Apps** (one row per flavour; a
// single-flavour app renders ONE row with the plain app name — §4).
//
// This iteration ships the SKELETON: header (repo + ref + refresh action) and
// the two sections rendering from [installManifestProvider]. Row TAP behavior
// (install/open state machine, icons) lands in T5/T6 — for now each row is a
// simple `ListTile` with name + description, no action wired yet.
//
// Reached from [InstallAppBarAction] (generalized in a later task) via
// `context.pushNamed(InstallHubScreen.routeName, queryParameters: {...})`.
// `owner/repo` is a query parameter, not a path segment, for the same reason as
// `ProjectDetailScreen`: GitHub repo names contain a `/` that go_router would
// otherwise treat as a path separator.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/cache/app_database.dart' show BackgroundJob;
import '../../core/cache/cache_scope.dart' show activeAccountIdProvider;
import '../apk_install/apk_build_sheet.dart';
import '../web_install/background_jobs_provider.dart';
import '../web_install/web_build_sheet.dart';
import 'install_hub_icon.dart';
import 'install_manifest_service.dart';
import 'install_row_state.dart';

class InstallHubScreen extends ConsumerWidget {
  const InstallHubScreen({
    super.key,
    required this.repoFullName,
    this.gitProvider = 'github',
    this.ref = 'main',
  });

  /// Route path. Registered in `app.dart`.
  static const String routePath = '/install-hub';
  static const String routeName = 'install-hub';

  final String repoFullName;
  final String gitProvider;
  final String ref;

  InstallManifestArgs get _args => InstallManifestArgs(
        repoFullName: repoFullName,
        gitProvider: gitProvider,
        ref: ref,
      );

  @override
  Widget build(BuildContext context, WidgetRef widgetRef) {
    final manifestAsync = widgetRef.watch(installManifestProvider(_args));
    final accountId = widgetRef.watch(activeAccountIdProvider);
    final jobsAsync = widgetRef.watch(
      runningBackgroundJobsForRepoProvider(
        (accountId: accountId, repoFullName: repoFullName),
      ),
    );
    final runningJobs = jobsAsync.valueOrNull ?? const <BackgroundJob>[];

    return Scaffold(
      appBar: AppBar(
        title: Text(repoFullName),
        actions: <Widget>[
          // T8/C4 — the GLOBAL in-progress badge: while any job runs for this
          // repo, show it here too (the persistent app-bar indicator on
          // ProjectDetailScreen already covers "from anywhere in the
          // project" — this is the Hub's own copy, whose tap auto-scrolls to
          // the running row instead of re-opening the sheet).
          if (runningJobs.isNotEmpty)
            _InstallHubGlobalBadge(
              onTap: () => _InstallHubList.scrollToJob(runningJobs.first),
            ),
          IconButton(
            key: const Key('install-hub-refresh'),
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh install targets',
            onPressed: () {
              widgetRef.invalidate(installManifestProvider(_args));
            },
          ),
        ],
      ),
      body: manifestAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => const _InstallHubEmptyState(),
        data: (manifest) {
          if (manifest.isEmpty) return const _InstallHubEmptyState();
          return _InstallHubList(
            manifest: manifest,
            ref: ref,
            repoFullName: repoFullName,
            gitProvider: gitProvider,
            runningJobs: runningJobs,
          );
        },
      ),
    );
  }
}

/// The Hub's own animated badge (T8/C4), rendered in the app bar whenever a
/// background job is running for this repo. Tapping it auto-scrolls to the
/// running row via [_InstallHubList.scrollToJob].
class _InstallHubGlobalBadge extends StatelessWidget {
  const _InstallHubGlobalBadge({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return IconButton(
      key: const Key('install-hub-global-badge'),
      tooltip: 'Install in progress — tap to view',
      onPressed: onTap,
      icon: SizedBox(
        width: 20,
        height: 20,
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            CircularProgressIndicator(strokeWidth: 2, color: scheme.primary),
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: scheme.primary,
                shape: BoxShape.circle,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InstallHubEmptyState extends StatelessWidget {
  const _InstallHubEmptyState();

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Text(
          "Nothing installable found in this repo yet.",
          textAlign: TextAlign.center,
        ),
      ),
    );
  }
}

class _InstallHubList extends StatefulWidget {
  const _InstallHubList({
    required this.manifest,
    required this.ref,
    required this.repoFullName,
    this.gitProvider = 'github',
    this.runningJobs = const <BackgroundJob>[],
  });

  final InstallManifest manifest;
  final String ref;
  final String repoFullName;
  final String gitProvider;

  /// Jobs currently running for this repo (T8/C4) — used to auto-scroll to
  /// the matching row when the Hub is (re-)entered while a build/deploy is
  /// in flight, and by the global badge's tap handler.
  final List<BackgroundJob> runningJobs;

  /// The currently-mounted list's state (set/cleared in initState/dispose),
  /// so the app-bar badge (built by the sibling [InstallHubScreen]) can ask
  /// the list to scroll without threading a controller through the tree.
  static _InstallHubListState? _activeState;

  /// Auto-scrolls the mounted Hub list to the row matching [job]'s
  /// `moduleDir` (T8/C4 — tapping the global badge jumps to the running row).
  static void scrollToJob(BackgroundJob job) {
    _activeState?._scrollToModuleDir(job.moduleDir ?? '');
  }

  @override
  State<_InstallHubList> createState() => _InstallHubListState();
}

class _InstallHubListState extends State<_InstallHubList> {
  final Map<String, GlobalKey> _rowKeysByModuleDir = <String, GlobalKey>{};

  InstallManifest get manifest => widget.manifest;
  String get ref => widget.ref;
  String get repoFullName => widget.repoFullName;
  String get gitProvider => widget.gitProvider;

  @override
  void initState() {
    super.initState();
    _InstallHubList._activeState = this;
    // T8/C4 — page re-entry auto-scroll: if a job is already running when the
    // Hub mounts, jump to its row after the first frame lays out.
    if (widget.runningJobs.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _scrollToModuleDir(widget.runningJobs.first.moduleDir ?? '');
        }
      });
    }
  }

  @override
  void didUpdateWidget(_InstallHubList oldWidget) {
    super.didUpdateWidget(oldWidget);
    _InstallHubList._activeState = this;
  }

  @override
  void dispose() {
    if (identical(_InstallHubList._activeState, this)) {
      _InstallHubList._activeState = null;
    }
    super.dispose();
  }

  // Rows are keyed uniquely per (moduleDir, flavourKey) since a multi-flavour
  // target renders several rows sharing one moduleDir; scroll-matching below
  // falls back to the FIRST row whose moduleDir matches the running job.
  GlobalKey _scrollAnchorFor(String moduleDir, String? flavourKey) =>
      _rowKeysByModuleDir.putIfAbsent(
        '$moduleDir::${flavourKey ?? ''}',
        () => GlobalKey(),
      );

  void _scrollToModuleDir(String moduleDir) {
    GlobalKey? match;
    for (final entry in _rowKeysByModuleDir.entries) {
      if (entry.key.startsWith('$moduleDir::')) {
        match = entry.value;
        break;
      }
    }
    final rowContext = match?.currentContext;
    if (rowContext == null) return;
    Scrollable.ensureVisible(
      rowContext,
      duration: const Duration(milliseconds: 300),
      alignment: 0.3,
    );
  }

  @override
  Widget build(BuildContext context) {
    final websites = manifest.websites;
    final apps = manifest.apps;

    return ListView(
      key: const Key('install-hub-list'),
      children: <Widget>[
        if (websites.isNotEmpty) ...<Widget>[
          const _SectionHeader(title: 'Websites', key: Key('install-hub-section-websites')),
          for (final target in websites) ..._rowsFor(context, target),
        ],
        if (apps.isNotEmpty) ...<Widget>[
          const _SectionHeader(title: 'Apps', key: Key('install-hub-section-apps')),
          for (final target in apps) ..._rowsFor(context, target),
        ],
      ],
    );
  }

  /// Single-flavour (or zero-flavour) target → ONE row with the plain name.
  /// 2+ flavours → one row per flavour, name suffixed with " — <label>" (§4).
  List<Widget> _rowsFor(BuildContext context, InstallTargetEntry target) {
    if (!target.hasMultipleFlavours) {
      final flavourKey =
          target.flavours.isNotEmpty ? target.flavours.first.key : null;
      return <Widget>[
        KeyedSubtree(
          key: _scrollAnchorFor(target.moduleDir, flavourKey),
          child: _InstallHubRow(
            name: target.name,
            description: target.description,
            leading: InstallHubIcon(
              repoFullName: repoFullName,
              name: target.name,
              moduleDir: target.moduleDir,
              flavourKey: flavourKey,
              iconToken: target.iconToken,
            ),
            rowKey: _rowKeyFor(target, flavourKey),
            onTap: () => _openInstall(context, target, flavourKey),
          ),
        ),
      ];
    }
    return <Widget>[
      for (final flavour in target.flavours)
        KeyedSubtree(
          key: _scrollAnchorFor(target.moduleDir, flavour.key),
          child: _InstallHubRow(
            name: '${target.name} — ${flavour.label}',
            description: target.description,
            leading: InstallHubIcon(
              repoFullName: repoFullName,
              name: '${target.name} — ${flavour.label}',
              moduleDir: target.moduleDir,
              flavourKey: flavour.key,
              iconToken: target.iconToken,
            ),
            rowKey: _rowKeyFor(target, flavour.key),
            onTap: () => _openInstall(context, target, flavour.key),
          ),
        ),
    ];
  }

  /// The [InstallRowKey] identifying this row for the C2 state machine (T5),
  /// which the row watches to drive its trailing affordance (C4/T7).
  InstallRowKey _rowKeyFor(InstallTargetEntry target, String? flavourKey) {
    return InstallRowKey(
      repoFullName: repoFullName,
      kind: target.kind,
      flavourKey: flavourKey,
      moduleDir: target.moduleDir,
      manifestRef: ref,
    );
  }

  /// Row TAP (C4/T7): open the (already-dismissible, BUGA-1/2/3-wired) build
  /// sheet for this target. Web targets open [WebBuildSheet]; app/APK targets
  /// open [ApkBuildSheet]. Both sheets already implement dismiss → background
  /// → re-attach, so the Hub reuses that behaviour rather than duplicating it.
  Future<void> _openInstall(
    BuildContext context,
    InstallTargetEntry target,
    String? flavourKey,
  ) {
    final moduleDir = target.moduleDir.isEmpty ? null : target.moduleDir;
    if (target.kind == InstallTargetKind.web) {
      return WebBuildSheet.show(
        context,
        repo: repoFullName,
        gitProvider: gitProvider,
        ref: ref,
        moduleDir: moduleDir,
      );
    }
    // NOTE(T7): flavourKey is captured for the flavour-aware APK build params
    // (T3/S3). ApkBuildSheet.show does not yet forward a flavour argument;
    // threading `flavour: flavourKey` through the sheet is a follow-up so the
    // correct productFlavor binary is built. For now the tap opens the sheet.
    return ApkBuildSheet.show(
      context,
      repo: repoFullName,
      gitProvider: gitProvider,
      ref: ref,
      moduleDir: moduleDir,
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, super.key});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.bold,
            ),
      ),
    );
  }
}

class _InstallHubRow extends ConsumerWidget {
  const _InstallHubRow({
    required this.name,
    this.description,
    required this.leading,
    required this.rowKey,
    this.onTap,
  });

  final String name;
  final String? description;

  /// The 56dp row icon (real S2 icon with monogram fallback — T6).
  final Widget leading;

  /// Identity of this row for the C2 state machine (T5). Drives the trailing
  /// affordance below via [installRowStateProvider].
  final InstallRowKey rowKey;

  /// Row TAP handler (C4/T7): opens the dismissible build sheet for the target.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // C4/T7: the trailing affordance reacts to the running-jobs stream, so
    // dismissing the sheet (BUGA-1 auto-background) makes the row flip to the
    // progress ring, and re-entering the Hub re-attaches instantly (the
    // provider re-reads the drift streams). No duplicated job registry (§6).
    final state = ref.watch(installRowStateProvider(rowKey));

    return ListTile(
      leading: leading,
      title: Text(name),
      subtitle: (description != null && description!.isNotEmpty)
          ? Text(description!)
          : null,
      trailing: _TrailingAffordance(state: state, onTap: onTap),
      onTap: onTap,
    );
  }
}

/// The row's trailing button/ring, driven by the C2 state (C4/T7). While a
/// background job runs the row shows a live progress ring (BUGA-3 stall-aware
/// percent lives on the sheet; the Hub row shows the indeterminate ring so it
/// is meaningful even before the first SSE tick).
class _TrailingAffordance extends StatelessWidget {
  const _TrailingAffordance({required this.state, this.onTap});

  final InstallRowState state;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    switch (state) {
      case InstallRowState.installing:
        return const SizedBox(
          key: Key('install-hub-row-progress'),
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2.5),
        );
      case InstallRowState.installed:
        return TextButton(
          key: const Key('install-hub-row-open'),
          onPressed: onTap,
          child: const Text('Open'),
        );
      case InstallRowState.updateAvailable:
        return TextButton(
          key: const Key('install-hub-row-update'),
          onPressed: onTap,
          child: const Text('Update'),
        );
      case InstallRowState.installable:
        return TextButton(
          key: const Key('install-hub-row-install'),
          onPressed: onTap,
          child: const Text('Install'),
        );
    }
  }
}
