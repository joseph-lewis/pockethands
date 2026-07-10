// InstallManifestService — the Flutter client for the Install Hub manifest gate
// (Install Hub PRD §3 S1 / §4, T4 consuming the T1 server endpoint
// `GET /api/v1/install/targets`).
//
// The Install Hub page (`InstallHubScreen`) lists every installable target found
// in the repo — websites AND apps, with every flavour as its own row. This
// service fetches that manifest and decodes it into typed [InstallTargetEntry] /
// [InstallFlavour] models the screen renders.
//
// Like the APK/web detect gates, every failure mode here (auth, network,
// malformed JSON, a non-2xx) resolves to an EMPTY manifest rather than throwing,
// so a broken probe never surfaces a half-rendered Hub. The result is cached
// server-side per (repo, ref); the [installManifestProvider] family caches it
// again for the screen lifetime so re-entry is instant.

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../core/server/server_config.dart';

/// One flavour/variant of an installable app target (§3 S1). A single-flavour
/// app yields one entry whose [key] is typically `main`/`default`; a
/// multi-flavour app yields one per productFlavor/xcscheme/shorebird entry.
@immutable
class InstallFlavour {
  const InstallFlavour({
    required this.key,
    required this.label,
    this.applicationId,
    this.entrypoint,
  });

  /// Stable flavour key (e.g. `parent`, `driver`, `main`). Used as the
  /// `--flavor <key>` build param + row identity.
  final String key;

  /// Human display label ("Parent", "Driver"). Appended to the app name when
  /// the target has ≥2 flavours ("BusMinder — Parent").
  final String label;

  /// Android applicationId for THIS flavour (apk targets only, optional). Drives
  /// the per-flavour "Open the installed app" intent.
  final String? applicationId;

  /// Flutter entrypoint for THIS flavour (e.g. `lib/main_parent.dart`, optional).
  final String? entrypoint;

  factory InstallFlavour.fromJson(Map<String, dynamic> json) {
    return InstallFlavour(
      key: (json['key'] as String?)?.trim() ?? '',
      label: (json['label'] as String?)?.trim() ?? '',
      applicationId: (json['applicationId'] as String?)?.trim(),
      entrypoint: (json['entrypoint'] as String?)?.trim(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'key': key,
        'label': label,
        if (applicationId != null) 'applicationId': applicationId,
        if (entrypoint != null) 'entrypoint': entrypoint,
      };
}

/// Kind of an installable target (§3 S1).
enum InstallTargetKind { web, apk }

/// One installable target found in the repo tree (§3 S1) — a website or an app.
/// A monorepo yields several; an app with N flavours carries N [flavours].
@immutable
class InstallTargetEntry {
  const InstallTargetEntry({
    required this.kind,
    required this.moduleDir,
    required this.name,
    this.description,
    this.flavours = const <InstallFlavour>[],
    this.iconToken,
  });

  /// `web` | `apk`.
  final InstallTargetKind kind;

  /// Posix module dir relative to repo root; `''` for the repo root itself.
  final String moduleDir;

  /// Display name (repo/module name, or the app's launcher name).
  final String name;

  /// Optional one-liner / module dir shown under the name.
  final String? description;

  /// The target's flavours (§4: single-flavour app → one row with plain name;
  /// 2+ flavours → one row EACH with the flavour label appended). Websites carry
  /// zero or one flavour.
  final List<InstallFlavour> flavours;

  /// Opaque token the icon endpoint (S2) resolves back to a PNG (optional). When
  /// absent the Hub falls back to a monogram (C3).
  final String? iconToken;

  /// True when this target should render one row per flavour (§4).
  bool get hasMultipleFlavours => flavours.length >= 2;

  factory InstallTargetEntry.fromJson(Map<String, dynamic> json) {
    final rawKind = (json['kind'] as String?)?.trim().toLowerCase();
    final kind =
        rawKind == 'apk' ? InstallTargetKind.apk : InstallTargetKind.web;
    final rawFlavours = json['flavours'];
    final flavours = <InstallFlavour>[];
    if (rawFlavours is List) {
      for (final f in rawFlavours) {
        if (f is Map<String, dynamic>) {
          flavours.add(InstallFlavour.fromJson(f));
        } else if (f is Map) {
          flavours.add(
            InstallFlavour.fromJson(Map<String, dynamic>.from(f)),
          );
        }
      }
    }
    return InstallTargetEntry(
      kind: kind,
      moduleDir: (json['moduleDir'] as String?) ?? '',
      name: (json['name'] as String?)?.trim() ?? '',
      description: (json['description'] as String?)?.trim(),
      flavours: flavours,
      iconToken: (json['iconToken'] as String?)?.trim(),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'kind': kind == InstallTargetKind.apk ? 'apk' : 'web',
        'moduleDir': moduleDir,
        'name': name,
        if (description != null) 'description': description,
        'flavours': flavours.map((f) => f.toJson()).toList(),
        if (iconToken != null) 'iconToken': iconToken,
      };
}

/// The full manifest the Install Hub renders: an ordered list of targets.
@immutable
class InstallManifest {
  const InstallManifest({required this.targets});

  final List<InstallTargetEntry> targets;

  /// Empty manifest — the safe result for every failure mode (§6 "err toward
  /// hiding").
  static const InstallManifest empty = InstallManifest(targets: <InstallTargetEntry>[]);

  bool get isEmpty => targets.isEmpty;

  /// Web targets, in manifest order (§4: Websites section renders first).
  List<InstallTargetEntry> get websites =>
      targets.where((t) => t.kind == InstallTargetKind.web).toList();

  /// App targets, in manifest order (§4: Apps section renders second).
  List<InstallTargetEntry> get apps =>
      targets.where((t) => t.kind == InstallTargetKind.apk).toList();
}

/// Fetches + decodes the install-target manifest for a repo. Mirrors
/// [ApkDetectService] / [WebDetectService]: never throws, resolves failures to
/// [InstallManifest.empty].
class InstallManifestService {
  InstallManifestService({required Dio dio}) : _dio = dio;

  final Dio _dio;

  Future<InstallManifest> fetch({
    required String baseUrl,
    required String repoFullName,
    String gitProvider = 'github',
    String ref = 'main',
  }) async {
    if (repoFullName.trim().isEmpty) return InstallManifest.empty;
    try {
      final resp = await _dio.get<dynamic>(
        '$baseUrl/api/v1/install/targets',
        queryParameters: <String, dynamic>{
          'repo': repoFullName,
          'git_provider': gitProvider,
          'ref': ref,
        },
      );
      final code = resp.statusCode ?? 0;
      if (code < 200 || code >= 300) return InstallManifest.empty;
      return _decode(resp.data);
    } on DioException catch (e) {
      if (kDebugMode) {
        debugPrint('InstallManifestService.fetch DioException: ${e.message}');
      }
      return InstallManifest.empty;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('InstallManifestService.fetch error: $e');
      }
      return InstallManifest.empty;
    }
  }

  InstallManifest _decode(dynamic data) {
    // The endpoint returns either a bare list `[...]` or a wrapper
    // `{"targets": [...]}` — accept both defensively.
    List<dynamic>? rawList;
    if (data is List) {
      rawList = data;
    } else if (data is Map && data['targets'] is List) {
      rawList = data['targets'] as List<dynamic>;
    }
    if (rawList == null) return InstallManifest.empty;
    final entries = <InstallTargetEntry>[];
    for (final item in rawList) {
      if (item is Map<String, dynamic>) {
        entries.add(InstallTargetEntry.fromJson(item));
      } else if (item is Map) {
        entries.add(InstallTargetEntry.fromJson(Map<String, dynamic>.from(item)));
      }
    }
    return InstallManifest(targets: entries);
  }
}

/// DI seam for the service (production = a Dio with the auth interceptor).
final installManifestServiceProvider = Provider<InstallManifestService>((ref) {
  return InstallManifestService(dio: ref.watch(authenticatedDioProvider));
});

/// Params for [installManifestProvider].
@immutable
class InstallManifestArgs {
  const InstallManifestArgs({
    required this.repoFullName,
    this.gitProvider = 'github',
    this.ref = 'main',
  });

  final String repoFullName;
  final String gitProvider;
  final String ref;

  @override
  bool operator ==(Object other) =>
      other is InstallManifestArgs &&
      other.repoFullName == repoFullName &&
      other.gitProvider == gitProvider &&
      other.ref == ref;

  @override
  int get hashCode => Object.hash(repoFullName, gitProvider, ref);
}

/// Screen-lifetime cache of the manifest for a repo. Resolves to
/// [InstallManifest.empty] on any failure (never throws).
final installManifestProvider = FutureProvider.family<InstallManifest, InstallManifestArgs>(
  (ref, args) async {
    final service = ref.watch(installManifestServiceProvider);
    final baseUrl = ref.watch(serverConfigProvider).baseUrl;
    if (baseUrl.isEmpty) return InstallManifest.empty;
    return service.fetch(
      baseUrl: baseUrl,
      repoFullName: args.repoFullName,
      gitProvider: args.gitProvider,
      ref: args.ref,
    );
  },
);
