// WebSiteOpener + Add-to-Home-Screen coach (GoCode Web App Build→Host→Install
// Sub-PRD §3.6 / §3.6.1, T-W7). After a web app is installed (published live),
// the multi-target Install action flips to "Open"; tapping it visits
// `https://<slug>.jeltechsolutions.com` and offers the Add-to-Home-Screen
// affordance.
//
// Following the app's established convention (see `billing_url_opener.dart`),
// `url_launcher` is NOT a direct dependency: external links are copied to the
// clipboard with a confirming SnackBar so the user can open them in their
// browser. The opener is a typedef behind a Riverpod provider so widget tests
// swap in a fake that records the URL, and a future task can promote it to a
// real `url_launcher` call in ONE place.
//
// The full per-platform A2HS coach with the site favicon preview is T-W8; here
// we ship the in-app affordance (the coach sheet + the manual iOS/Android steps)
// so the Install→Open→A2HS loop is complete and testable.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Opens [url] for the user. Returns `true` if it was handled.
typedef WebSiteOpener = Future<bool> Function(BuildContext context, String url);

/// Default opener: copy to clipboard + SnackBar (the app's no-`url_launcher`
/// convention). [context] may be unmounted by the time the clipboard write
/// completes, so the mounted check guards the SnackBar.
Future<bool> defaultWebSiteOpener(BuildContext context, String url) async {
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

/// Show the Add-to-Home-Screen coach (PRD §3.6.1). A platform-aware sheet that
/// (a) opens the live site and (b) explains how to pin it to the home screen on
/// iOS (Share → Add to Home Screen) and Android (Chrome menu → Install/Add to
/// Home screen). Resolves when dismissed. The richer favicon-preview + native
/// Chrome A2HS deep-link is layered on in T-W8.
Future<void> showAddToHomeScreenCoach(
  BuildContext context,
  WidgetRef ref, {
  required String url,
  String? appName,
}) {
  final opener = ref.read(webSiteOpenerProvider);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheetCtx) => _AddToHomeScreenCoach(
      url: url,
      appName: appName,
      onOpen: () => opener(sheetCtx, url),
    ),
  );
}

class _AddToHomeScreenCoach extends StatelessWidget {
  const _AddToHomeScreenCoach({
    required this.url,
    required this.onOpen,
    this.appName,
  });

  final String url;
  final String? appName;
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
                Icon(Icons.public, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Your $name is live',
                    style:
                        text.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              url,
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              overflow: TextOverflow.ellipsis,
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
                      'site\'s icon becomes your launcher — no app store needed.'
                  : 'In Chrome: open the ⋮ menu, then "Install app" / "Add to '
                      'Home screen". The site\'s icon becomes your launcher.',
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
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('Open site'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
