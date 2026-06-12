// WebSiteOpener + Add-to-Home-Screen coach (GoCode Web App Build→Host→Install
// Sub-PRD §3.6 / §3.6.1, T-W7 + T-W8). After a web app is installed (published
// live), the multi-target Install action flips to "Open"; tapping it visits
// `https://<slug>.jeltechsolutions.com` and offers the Add-to-Home-Screen
// affordance with the site's favicon preview.
//
// Following the app's established convention (see `billing_url_opener.dart`),
// `url_launcher` is NOT a direct dependency: external links are copied to the
// clipboard with a confirming SnackBar so the user can open them in their
// browser. The opener is a typedef behind a Riverpod provider so widget tests
// swap in a fake that records the URL, and a future task can promote it to a
// real `url_launcher` call in ONE place.
//
// T-W8 adds the favicon preview (rendered from the per-site icon the server
// serves — the bundle's own favicon, or the generated `/_pwa/icon.svg`
// fallback, both via `flutter_svg`/`Image.network`) and sharpens the
// platform-specific A2HS guidance: Android opens the site so Chrome's native
// install prompt fires; iOS shows the manual Safari Share → Add to Home Screen
// steps. The injected `apple-touch-icon`/manifest the server emits make the
// resulting home-screen icon the site's own favicon (PRD §3.6.1).

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:url_launcher/url_launcher.dart';

/// Opens [url] for the user. Returns `true` if it was handled.
typedef WebSiteOpener = Future<bool> Function(BuildContext context, String url);

/// Default opener: tries `launchUrl` (external browser); falls back to
/// clipboard-copy + SnackBar when the URL cannot be launched.
Future<bool> defaultWebSiteOpener(BuildContext context, String url) async {
  final uri = Uri.tryParse(url);
  if (uri != null && await canLaunchUrl(uri)) {
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }
  // Fallback when url_launcher cannot handle the URL.
  await Clipboard.setData(ClipboardData(text: url));
  if (!context.mounted) return true;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text('Link copied — open it in your browser:\n$url')),
  );
  return true;
}

/// Provider for the opener so it can be overridden in tests / promoted later.
final webSiteOpenerProvider =
    Provider<WebSiteOpener>((ref) => defaultWebSiteOpener);

/// The server-served generated-icon path for a live site (see
/// `web_pwa.ICON_ROUTE`). Handy when a caller wants the preview to render the
/// exact icon the home screen gets for a favicon-less site.
String generatedIconUrlFor(String siteUrl) =>
    '${siteUrl.replaceAll(RegExp(r'/+$'), '')}/_pwa/icon.svg';

/// Show the Add-to-Home-Screen coach (PRD §3.6.1). A platform-aware sheet that
/// (a) previews the site favicon, (b) opens the live site, and (c) explains how
/// to pin it to the home screen on iOS (Share → Add to Home Screen) and Android
/// (open → Chrome's Install prompt / menu → Add to Home screen). Resolves when
/// dismissed.
///
/// [iconUrl] is an optional favicon-preview source (the site's resolved favicon
/// / apple-touch-icon URL). When omitted, the preview shows a deterministic
/// initial-letter badge that mirrors the server's generated launcher icon. A
/// network load failure degrades to the same badge, so the coach never shows a
/// broken image.
Future<void> showAddToHomeScreenCoach(
  BuildContext context,
  WidgetRef ref, {
  required String url,
  String? appName,
  String? iconUrl,
}) {
  final opener = ref.read(webSiteOpenerProvider);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheetCtx) => _AddToHomeScreenCoach(
      url: url,
      appName: appName,
      iconUrl: iconUrl,
      onOpen: () => opener(sheetCtx, url),
    ),
  );
}

class _AddToHomeScreenCoach extends StatelessWidget {
  const _AddToHomeScreenCoach({
    required this.url,
    required this.onOpen,
    this.iconUrl,
    this.appName,
  });

  final String url;
  final String? appName;
  final String? iconUrl;
  final Future<bool> Function() onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final name = (appName != null && appName!.isNotEmpty) ? appName! : 'site';
    final isIOS = Theme.of(context).platform == TargetPlatform.iOS;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        child: Column(
          key: const ValueKey('web-a2hs-coach'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                _FaviconPreview(appName: name, iconUrl: iconUrl),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Your $name is live',
                        style: text.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        url,
                        style: text.bodySmall
                            ?.copyWith(color: scheme.onSurfaceVariant),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              'Add it to your home screen',
              style: text.titleSmall?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              isIOS
                  ? 'In Safari: tap Share, then "Add to Home Screen". The '
                      'icon above becomes your launcher — no app store needed.'
                  : 'Tap Open: Chrome offers "Install" / "Add to Home screen" '
                      'for this site. The icon above becomes your launcher.',
              style: text.bodyMedium,
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  key: const ValueKey('web-a2hs-close-button'),
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Not now'),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  key: const ValueKey('web-a2hs-open-button'),
                  onPressed: () => onOpen(),
                  icon: Icon(isIOS ? Icons.ios_share : Icons.open_in_new),
                  label: Text(isIOS ? 'Open in Safari' : 'Open & Install'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// A 56×56 rounded favicon preview (PRD §3.6.1). When [iconUrl] is supplied it
/// renders the per-site favicon — an SVG via [SvgPicture.network], a raster via
/// [Image.network] — degrading to a deterministic initial-letter badge on a load
/// failure (or when no URL is given) so the coach never shows a broken image.
/// The badge palette mirrors the server's generated launcher icon, so a
/// favicon-less site previews as the icon its home-screen shortcut will get.
class _FaviconPreview extends StatelessWidget {
  const _FaviconPreview({required this.appName, this.iconUrl});

  final String appName;
  final String? iconUrl;

  static const double _size = 56;
  static const double _radius = 14;

  // Mirrors web_pwa._ICON_PALETTE so the in-app badge matches the server's
  // generated launcher icon for favicon-less sites.
  static const List<Color> _palette = [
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

  String get _initial {
    for (final ch in appName.runes) {
      final s = String.fromCharCode(ch);
      if (RegExp(r'[A-Za-z0-9]').hasMatch(s)) return s.toUpperCase();
    }
    return 'A';
  }

  Color get _bg {
    var h = 0;
    for (final c in appName.codeUnits) {
      h = (h * 31 + c) & 0x7fffffff;
    }
    return _palette[h % _palette.length];
  }

  Widget _badge() => Container(
        key: const ValueKey('web-a2hs-favicon-fallback'),
        width: _size,
        height: _size,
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
            fontSize: 28,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final url = iconUrl;
    if (url == null || url.isEmpty) {
      return _badge();
    }
    final isSvg = url.toLowerCase().split('?').first.endsWith('.svg');
    final Widget image = isSvg
        ? SvgPicture.network(
            url,
            width: _size,
            height: _size,
            placeholderBuilder: (_) => _badge(),
          )
        : Image.network(
            url,
            width: _size,
            height: _size,
            fit: BoxFit.cover,
            errorBuilder: (context, error, stackTrace) => _badge(),
          );
    return ClipRRect(
      key: const ValueKey('web-a2hs-favicon-preview'),
      borderRadius: BorderRadius.circular(_radius),
      child: SizedBox(width: _size, height: _size, child: image),
    );
  }
}
