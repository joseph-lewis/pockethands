import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

/// Opens [url] for the user. Returns true if successful.
typedef SiteOpener = Future<bool> Function(BuildContext context, String url);

/// Default implementation using url_launcher.
Future<bool> defaultSiteOpener(BuildContext context, String url) async {
  final uri = Uri.tryParse(url);
  if (uri != null && await canLaunchUrl(uri)) {
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }
  return false;
}

/// Provider for site opener strategy (swappable in tests).
final siteOpenerStrategyProvider = Provider<SiteOpener>(
  (ref) => defaultSiteOpener,
);
