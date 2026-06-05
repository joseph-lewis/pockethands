// Offline-Ask PRD §4.2 / T-L2 — the curated, swappable model catalog.
//
// The catalog is DATA (an asset JSON), not code, so the recommended-model list
// can evolve without an app update. This file owns the in-memory model
// ([LocalModelInfo]) + the parser ([ModelCatalog.parse]) + the asset loader
// ([modelCatalogProvider]). Nothing here downloads or inspects the device —
// capability filtering lives in `device_capability.dart`, the download state
// machine in `model_manager_service.dart`.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// How reliable a model's native tool-calling is for ASK-mode read/grep tools
/// (PRD §4.2 — badged per model so users don't expect agentic behaviour from a
/// 270M model). Non-`full` models still work via a prompt-based fallback.
enum ModelToolSupport {
  full,
  basic,
  weak;

  static ModelToolSupport fromJson(String? v) {
    switch (v) {
      case 'full':
        return ModelToolSupport.full;
      case 'basic':
        return ModelToolSupport.basic;
      case 'weak':
        return ModelToolSupport.weak;
      default:
        // Unknown / missing tool badge ⇒ assume weakest so the UI never
        // over-promises tool reliability.
        return ModelToolSupport.weak;
    }
  }

  String get jsonValue => name;
}

/// One curated GGUF model entry (PRD §4.2). Immutable, value-equal.
@immutable
class LocalModelInfo {
  const LocalModelInfo({
    required this.id,
    required this.displayName,
    required this.company,
    required this.url,
    required this.sizeBytes,
    required this.minRamMb,
    required this.tools,
    required this.tier,
    required this.sha256,
    required this.recommended,
  });

  /// Stable catalog id (e.g. `gemma-4-e2b`) — the PK in `local_models`.
  final String id;
  final String displayName;
  final String company;

  /// Download URL of the GGUF file. Pinned against HuggingFace at release time.
  final String url;

  /// Approximate on-disk size (Q4) — used for the disk-usage UI + ETA math.
  final int sizeBytes;

  /// Minimum total device RAM (MB) the device-capability check requires.
  final int minRamMb;

  final ModelToolSupport tools;

  /// Human label for the tier card grouping (e.g. "★ Recommended").
  final String tier;

  /// Expected sha256 of the downloaded file. Empty ⇒ checksum-verify skipped
  /// (with a warning) until the catalog URL is pinned.
  final String sha256;

  /// The single default ★ pick surfaced first in the manager.
  final bool recommended;

  bool get hasChecksum => sha256.isNotEmpty;

  factory LocalModelInfo.fromJson(Map<String, dynamic> j) {
    final id = j['id'];
    final url = j['url'];
    if (id is! String || id.isEmpty) {
      throw const FormatException('model entry missing string "id"');
    }
    if (url is! String || url.isEmpty) {
      throw FormatException('model "$id" missing string "url"');
    }
    final size = j['sizeBytes'];
    final ram = j['minRamMb'];
    if (size is! int || size <= 0) {
      throw FormatException('model "$id" has non-positive "sizeBytes"');
    }
    if (ram is! int || ram <= 0) {
      throw FormatException('model "$id" has non-positive "minRamMb"');
    }
    return LocalModelInfo(
      id: id,
      displayName: (j['displayName'] as String?) ?? id,
      company: (j['company'] as String?) ?? 'Unknown',
      url: url,
      sizeBytes: size,
      minRamMb: ram,
      tools: ModelToolSupport.fromJson(j['tools'] as String?),
      tier: (j['tier'] as String?) ?? '',
      sha256: ((j['sha256'] as String?) ?? '').trim(),
      recommended: (j['recommended'] as bool?) ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'displayName': displayName,
        'company': company,
        'url': url,
        'sizeBytes': sizeBytes,
        'minRamMb': minRamMb,
        'tools': tools.jsonValue,
        'tier': tier,
        'sha256': sha256,
        'recommended': recommended,
      };

  @override
  bool operator ==(Object other) =>
      other is LocalModelInfo &&
      other.id == id &&
      other.url == url &&
      other.sizeBytes == sizeBytes &&
      other.minRamMb == minRamMb &&
      other.tools == tools &&
      other.sha256 == sha256 &&
      other.recommended == recommended;

  @override
  int get hashCode =>
      Object.hash(id, url, sizeBytes, minRamMb, tools, sha256, recommended);
}

/// The parsed catalog. [models] preserves asset order except the ★ recommended
/// model is surfaced first (PRD §4.2).
@immutable
class ModelCatalog {
  const ModelCatalog(this.models);

  final List<LocalModelInfo> models;

  /// Parse a catalog JSON string. Throws [FormatException] on malformed input
  /// or a structurally-invalid entry (caught by the catalog-parsing unit test).
  static ModelCatalog parse(String jsonStr) {
    final dynamic root = json.decode(jsonStr);
    if (root is! Map<String, dynamic>) {
      throw const FormatException('catalog root must be a JSON object');
    }
    final list = root['models'];
    if (list is! List) {
      throw const FormatException('catalog missing "models" array');
    }
    final parsed = <LocalModelInfo>[];
    final seen = <String>{};
    for (final e in list) {
      if (e is! Map<String, dynamic>) {
        throw const FormatException('each model entry must be a JSON object');
      }
      final info = LocalModelInfo.fromJson(e);
      if (!seen.add(info.id)) {
        throw FormatException('duplicate model id "${info.id}" in catalog');
      }
      parsed.add(info);
    }
    parsed.sort((a, b) {
      if (a.recommended != b.recommended) return a.recommended ? -1 : 1;
      return 0; // otherwise keep asset order (stable sort)
    });
    return ModelCatalog(parsed);
  }

  LocalModelInfo? byId(String id) {
    for (final m in models) {
      if (m.id == id) return m;
    }
    return null;
  }
}

/// Loads + parses the bundled catalog asset. Async + cached by Riverpod so the
/// asset is read once per app run. Tests can override this provider with a
/// fixed [ModelCatalog].
final modelCatalogProvider = FutureProvider<ModelCatalog>((ref) async {
  return loadModelCatalog();
});

/// Reads `assets/local_models/catalog.json` and parses it. Extracted from the
/// provider so non-Riverpod call-sites + tests can exercise it directly.
Future<ModelCatalog> loadModelCatalog([AssetBundle? bundle]) async {
  final raw = await (bundle ?? rootBundle)
      .loadString('assets/local_models/catalog.json');
  return ModelCatalog.parse(raw);
}
