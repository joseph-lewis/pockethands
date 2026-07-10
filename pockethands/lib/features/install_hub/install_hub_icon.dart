// InstallHubIcon — the 56dp rounded-square launcher/favicon icon rendered on
// the LEFT of every Install Hub row (PRD §4 row layout / C3, T6).
//
// C3 spec: "Icons: `Image.network` against S2 with disk cache; graceful
// monogram fallback." This widget:
//
//   * Builds the S2 icon URL (`GET /api/v1/install/icon?repo=...&flavour=...&
//     moduleDir=...`) from the row's identity + the configured server base URL.
//   * Renders it via [Image.network], which uses Flutter's built-in
//     [ImageCache] (memory) plus the platform HTTP disk cache — the same
//     `Image.network` + `errorBuilder` pattern the web A2HS coach's favicon
//     preview (`web_opener.dart` `_FaviconPreview`) already ships, so we do NOT
//     pull in a new `cached_network_image` dependency.
//   * Degrades to a deterministic monogram avatar (first alphanumeric letter of
//     the name on a name-hashed background) when the icon 404s, fails to load,
//     the row carries no [iconToken], or no server URL is configured — so a
//     favicon-less site / icon-less app never shows a broken image.
//
// The monogram palette + hashing mirror `web_opener.dart` `_FaviconPreview` and
// the server's generated launcher-icon palette so an app previews as (close to)
// the icon its installed launcher entry will get.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/server/server_config.dart';

/// The 56dp rounded-square icon for a single Install Hub row. Fetches the
/// per-target/-flavour icon from S2 with a graceful monogram fallback (C3, T6).
class InstallHubIcon extends ConsumerWidget {
  const InstallHubIcon({
    super.key,
    required this.repoFullName,
    required this.name,
    this.moduleDir = '',
    this.flavourKey,
    this.iconToken,
  });

  /// `owner/repo` this row belongs to (drives the S2 `repo` query param).
  final String repoFullName;

  /// Display name — the monogram fallback derives its letter from this.
  final String name;

  /// Posix module dir of the target (S2 `moduleDir` query param).
  final String moduleDir;

  /// The flavour key for app rows (S2 `flavour` query param); null for web rows
  /// and single-flavour apps rendered under their plain name.
  final String? flavourKey;

  /// Opaque icon token from the manifest. When null the server has already
  /// signalled "no resolvable icon" — we skip the network round-trip and render
  /// the monogram directly (C3).
  final String? iconToken;

  /// Rendered icon size (PRD §4: "56dp rounded-square icon").
  static const double size = 56;
  static const double _radius = 14;

  // Mirrors `web_opener.dart` `_FaviconPreview._palette` (and the server's
  // web_pwa `_ICON_PALETTE`) so a favicon-less target previews in the same hue
  // its generated launcher icon will use.
  static const List<Color> _palette = <Color>[
    Color(0xFF4F46E5),
    Color(0xFF0891B2),
    Color(0xFF0D9488),
    Color(0xFF16A34A),
    Color(0xFFCA8A04),
    Color(0xFFEA580C),
    Color(0xFFDC2626),
    Color(0xFFDB2777),
    Color(0xFF9333EA),
    Color(0xFF2563EB),
  ];

  /// First alphanumeric character of [name], uppercased; `'A'` when none.
  String get _initial {
    for (final ch in name.runes) {
      final s = String.fromCharCode(ch);
      if (RegExp(r'[A-Za-z0-9]').hasMatch(s)) return s.toUpperCase();
    }
    return 'A';
  }

  Color get _bg {
    var h = 0;
    for (final c in name.codeUnits) {
      h = (h * 31 + c) & 0x7fffffff;
    }
    return _palette[h % _palette.length];
  }

  /// Build the S2 icon URL, or null when no icon can be fetched (missing token
  /// or no server configured) — the caller renders the monogram instead.
  String? _iconUrl(String baseUrl) {
    if (iconToken == null || iconToken!.isEmpty) return null;
    if (baseUrl.isEmpty) return null;
    final params = <String, String>{
      'repo': repoFullName,
      'moduleDir': moduleDir,
      if (flavourKey != null && flavourKey!.isNotEmpty) 'flavour': flavourKey!,
    };
    final query = Uri(queryParameters: params).query;
    return '$baseUrl/api/v1/install/icon?$query';
  }

  Widget _monogram() {
    return Container(
      key: const Key('install-hub-icon-monogram'),
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: _bg,
        borderRadius: BorderRadius.circular(_radius),
      ),
      alignment: Alignment.center,
      child: Text(
        _initial,
        style: const TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w700,
          fontSize: 26,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final baseUrl = ref.watch(serverConfigProvider).baseUrl;
    final url = _iconUrl(baseUrl);
    if (url == null) {
      return _monogram();
    }
    return ClipRRect(
      key: const Key('install-hub-icon-image'),
      borderRadius: BorderRadius.circular(_radius),
      child: SizedBox(
        width: size,
        height: size,
        // [Image.network] uses Flutter's built-in ImageCache (memory) + the
        // platform HTTP disk cache — the "disk cache" C3 asks for without a new
        // dependency. flutter_test runs offline so the network fetch fails and
        // the errorBuilder falls back to the monogram, keeping the row intact.
        child: Image.network(
          url,
          width: size,
          height: size,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (context, error, stack) => _monogram(),
        ),
      ),
    );
  }
}
