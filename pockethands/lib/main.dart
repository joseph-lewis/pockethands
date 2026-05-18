// PocketHands — Flutter mobile client for self-hosted OpenHands.
//
// Entry point. Wraps the app in `ProviderScope` so Riverpod providers are
// available everywhere, then renders the routed app shell from `app.dart`.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';

void main() {
  runApp(const ProviderScope(child: PocketHandsApp()));
}
