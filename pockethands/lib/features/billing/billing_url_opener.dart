// How the Plans screen "opens" a hosted Stripe URL (Commercial PRD §4 T-C5).
//
// `url_launcher` is intentionally NOT a direct dependency of this app (it is
// only transitive — see settings_hub_screen.dart's header and
// provider_credentials_screen.dart). The established convention across the app
// for "open this external link" is to copy it to the clipboard and confirm with
// a SnackBar, so the user can paste it into their browser. The Plans screen
// follows that convention for the hosted Checkout / Customer-Portal URLs.
//
// The opener is a typedef behind a Riverpod provider so widget tests can swap in
// a fake that records the URL without touching the clipboard, and so a future
// task can promote it to a real `url_launcher` call in ONE place without
// editing the screen.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Opens [url] for the user. Returns `true` if it was handled.
typedef BillingUrlOpener = Future<bool> Function(
    BuildContext context, String url);

/// Default opener: copy to clipboard + SnackBar (the app's no-`url_launcher`
/// convention). [context] may be unmounted by the time the clipboard write
/// completes, so the mounted check guards the SnackBar.
Future<bool> defaultBillingUrlOpener(BuildContext context, String url) async {
  await Clipboard.setData(ClipboardData(text: url));
  if (!context.mounted) return true;
  ScaffoldMessenger.of(context).showSnackBar(
    const SnackBar(
      content: Text('Billing link copied — paste it in your browser to '
          'finish in Stripe.'),
    ),
  );
  return true;
}

/// Provider for the opener so it can be overridden in tests / promoted later.
final billingUrlOpenerProvider =
    Provider<BillingUrlOpener>((ref) => defaultBillingUrlOpener);
