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

import 'install_hub_icon.dart';
import 'install_manifest_service.dart';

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

    return Scaffold(
      appBar: AppBar(
        title: Text(repoFullName),
        actions: <Widget>[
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
          );
        },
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

class _InstallHubList extends StatelessWidget {
  const _InstallHubList({
    required this.manifest,
    required this.ref,
    required this.repoFullName,
  });

  final InstallManifest manifest;
  final String ref;
  final String repoFullName;

  @override
  Widget build(BuildContext context) {
    final websites = manifest.websites;
    final apps = manifest.apps;

    return ListView(
      key: const Key('install-hub-list'),
      children: <Widget>[
        if (websites.isNotEmpty) ...<Widget>[
          const _SectionHeader(title: 'Websites', key: Key('install-hub-section-websites')),
          for (final target in websites) ..._rowsFor(target),
        ],
        if (apps.isNotEmpty) ...<Widget>[
          const _SectionHeader(title: 'Apps', key: Key('install-hub-section-apps')),
          for (final target in apps) ..._rowsFor(target),
        ],
      ],
    );
  }

  /// Single-flavour (or zero-flavour) target → ONE row with the plain name.
  /// 2+ flavours → one row per flavour, name suffixed with " — <label>" (§4).
  List<Widget> _rowsFor(InstallTargetEntry target) {
    if (!target.hasMultipleFlavours) {
      final flavourKey =
          target.flavours.isNotEmpty ? target.flavours.first.key : null;
      return <Widget>[
        _InstallHubRow(
          name: target.name,
          description: target.description,
          leading: InstallHubIcon(
            repoFullName: repoFullName,
            name: target.name,
            moduleDir: target.moduleDir,
            flavourKey: flavourKey,
            iconToken: target.iconToken,
          ),
        ),
      ];
    }
    return <Widget>[
      for (final flavour in target.flavours)
        _InstallHubRow(
          name: '${target.name} — ${flavour.label}',
          description: target.description,
          leading: InstallHubIcon(
            repoFullName: repoFullName,
            name: '${target.name} — ${flavour.label}',
            moduleDir: target.moduleDir,
            flavourKey: flavour.key,
            iconToken: target.iconToken,
          ),
        ),
    ];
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

class _InstallHubRow extends StatelessWidget {
  const _InstallHubRow({
    required this.name,
    this.description,
    required this.leading,
  });

  final String name;
  final String? description;

  /// The 56dp row icon (real S2 icon with monogram fallback — T6).
  final Widget leading;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: leading,
      title: Text(name),
      subtitle: (description != null && description!.isNotEmpty)
          ? Text(description!)
          : null,
    );
  }
}
