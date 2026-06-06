// ApkInstaller — thin Dart wrapper over the native `gocode/apk_install`
// MethodChannel (GoCode Build & Install APK Sub-PRD, T-IA5, §3.4).
//
// This is the Flutter-side counterpart to the Kotlin install layer in
// `android/app/.../MainActivity.kt`. It exposes a typed, mockable surface the
// rest of the app (the Install/Open button + live build sheet in T-IA6) talks
// to, so call-sites never touch a raw [MethodChannel] and widget tests can
// inject a deterministic fake via the Riverpod provider.
//
// Scope (T-IA5 only): the channel wrapper + value types + provider. The APK
// download (dio stream + sha256 verify, modelled on `ModelManagerService`) and
// the Install/Open UI live in T-IA6 — deliberately NOT here.
//
// Honest caveat (PRD §7): none of these methods can silently install. Android
// always shows its own per-install confirmation, and the user grants "allow
// GoCode to install apps" once. [installApk] returning true means "the OS
// installer was launched", not "the app is now installed" — the real outcome is
// confirmed afterward via [isInstalled].

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The version of an installed package, as reported by the platform.
///
/// `versionCode` is the monotonic integer Android uses for upgrade decisions
/// (the §3.5 Install/Update/Open logic); `versionName` is the human string.
@immutable
class InstalledVersion {
  const InstalledVersion({
    required this.versionName,
    required this.versionCode,
  });

  final String? versionName;
  final int versionCode;

  @override
  bool operator ==(Object other) =>
      other is InstalledVersion &&
      other.versionName == versionName &&
      other.versionCode == versionCode;

  @override
  int get hashCode => Object.hash(versionName, versionCode);

  @override
  String toString() =>
      'InstalledVersion(versionName: $versionName, versionCode: $versionCode)';
}

/// Typed error so callers can show a readable message instead of leaking a raw
/// [PlatformException]. Mirrors `ShareIntakeException` / `ImageAttachmentException`
/// for parity across the platform-channel services.
class ApkInstallException implements Exception {
  ApkInstallException(this.message, {this.code});
  final String message;
  final String? code;

  @override
  String toString() =>
      'ApkInstallException(${code == null ? '' : '$code: '}$message)';
}

/// The surface the rest of the app talks to. See [MethodChannelApkInstaller]
/// for the production impl and the test fakes for the in-memory stand-in.
abstract class ApkInstaller {
  /// Whether GoCode may currently request package installs (API 26+:
  /// `canRequestPackageInstalls()`). Pre-26 the platform reports `true`.
  Future<bool> canInstall();

  /// Open the OS "allow this source to install apps" settings page so the user
  /// can grant the one-time permission. Returns when the page has been
  /// launched; the grant is observed afterward by re-calling [canInstall].
  Future<void> requestInstallPermission();

  /// Hand a downloaded APK at [path] (in the app's files dir) to the system
  /// package installer. Returns `true` if the installer was launched; the real
  /// install outcome is confirmed afterward via [isInstalled]. Throws
  /// [ApkInstallException] if the file is missing or the launch fails.
  Future<bool> installApk(String path);

  /// Whether [packageId] is installed on-device (the Install↔Open decision).
  Future<bool> isInstalled(String packageId);

  /// The installed version of [packageId], or `null` if it isn't installed.
  Future<InstalledVersion?> getInstalledVersion(String packageId);

  /// Launch an installed package's main activity. Returns `false` if the
  /// package isn't installed or has no launcher entry.
  Future<bool> openApp(String packageId);
}

/// Production impl backed by the native `gocode/apk_install` MethodChannel
/// (handled in `MainActivity.kt`).
class MethodChannelApkInstaller implements ApkInstaller {
  MethodChannelApkInstaller({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('gocode/apk_install');

  final MethodChannel _channel;

  @override
  Future<bool> canInstall() async {
    try {
      final result = await _channel.invokeMethod<bool>('canInstall');
      return result ?? false;
    } on PlatformException catch (e) {
      throw ApkInstallException(e.message ?? 'canInstall failed', code: e.code);
    }
  }

  @override
  Future<void> requestInstallPermission() async {
    try {
      await _channel.invokeMethod<void>('requestInstallPermission');
    } on PlatformException catch (e) {
      throw ApkInstallException(
        e.message ?? 'requestInstallPermission failed',
        code: e.code,
      );
    }
  }

  @override
  Future<bool> installApk(String path) async {
    try {
      final result =
          await _channel.invokeMethod<bool>('installApk', {'path': path});
      return result ?? false;
    } on PlatformException catch (e) {
      throw ApkInstallException(e.message ?? 'installApk failed', code: e.code);
    }
  }

  @override
  Future<bool> isInstalled(String packageId) async {
    try {
      final result = await _channel
          .invokeMethod<bool>('isInstalled', {'packageId': packageId});
      return result ?? false;
    } on PlatformException catch (e) {
      throw ApkInstallException(e.message ?? 'isInstalled failed', code: e.code);
    }
  }

  @override
  Future<InstalledVersion?> getInstalledVersion(String packageId) async {
    try {
      final result = await _channel.invokeMapMethod<String, Object?>(
        'getInstalledVersion',
        {'packageId': packageId},
      );
      if (result == null) return null;
      // versionCode arrives as a Long from Kotlin → int on the Dart side.
      final code = result['versionCode'];
      return InstalledVersion(
        versionName: result['versionName'] as String?,
        versionCode: code is int ? code : (code as num?)?.toInt() ?? 0,
      );
    } on PlatformException catch (e) {
      throw ApkInstallException(
        e.message ?? 'getInstalledVersion failed',
        code: e.code,
      );
    }
  }

  @override
  Future<bool> openApp(String packageId) async {
    try {
      final result =
          await _channel.invokeMethod<bool>('openApp', {'packageId': packageId});
      return result ?? false;
    } on PlatformException catch (e) {
      throw ApkInstallException(e.message ?? 'openApp failed', code: e.code);
    }
  }
}

/// Riverpod-injectable singleton — overridden by widget/unit tests to inject a
/// deterministic fake (same pattern as `shareIntakeServiceProvider`).
final apkInstallerProvider = Provider<ApkInstaller>((ref) {
  return MethodChannelApkInstaller();
});
