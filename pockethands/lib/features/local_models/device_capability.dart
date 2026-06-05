// Offline-Ask PRD §4.2 / G1 — the device-capability gate.
//
// Two responsibilities, deliberately split:
//   1. The PURE, deterministic policy ([DeviceCapability.canRun] /
//      [isNearLimit] / [filter]) — fully unit-tested with injected values.
//   2. Best-effort runtime DETECTION ([DeviceCapability.detect]) — total RAM is
//      not exposed by any dart:io API, so on Android we parse `/proc/meminfo`
//      and otherwise fall back to a permissive default (modern phones are arm64
//      with ≥ the smallest tier's RAM). Detection is best-effort ON PURPOSE:
//      the capability *policy* is what gates downloads, and it stays testable.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'model_catalog.dart';

/// A snapshot of what the device can run. Value-equal so providers cache it.
@immutable
class DeviceCapability {
  const DeviceCapability({
    required this.totalRamMb,
    required this.isArm64,
  });

  final int totalRamMb;
  final bool isArm64;

  /// Headroom (MB) we want ABOVE a model's stated min-RAM before we stop
  /// warning the user it's near the line.
  static const int nearLimitHeadroomMb = 1024;

  /// A model is runnable when the device is arm64 (the only arch the native
  /// engine ships, PRD §4.1) AND has at least the model's min RAM.
  bool canRun(LocalModelInfo m) => isArm64 && totalRamMb >= m.minRamMb;

  /// Runnable but with < [nearLimitHeadroomMb] of headroom ⇒ surface a "near
  /// your device's limit" warning (PRD §4.2 "warns near the line").
  bool isNearLimit(LocalModelInfo m) =>
      canRun(m) && totalRamMb < m.minRamMb + nearLimitHeadroomMb;

  /// Only the models this device can run (hides incompatible ones, PRD §4.2).
  List<LocalModelInfo> filter(Iterable<LocalModelInfo> models) =>
      models.where(canRun).toList();

  /// Best-effort runtime detection. Never throws — any failure degrades to the
  /// permissive [_fallback] so the manager still renders.
  static Future<DeviceCapability> detect() async {
    try {
      final arm64 = _detectArm64();
      final ram = await _detectTotalRamMb();
      if (ram != null) {
        return DeviceCapability(totalRamMb: ram, isArm64: arm64);
      }
    } catch (_) {
      // fall through to permissive default
    }
    return _fallback();
  }

  /// Permissive default used when detection is unavailable (notably iOS, where
  /// total RAM isn't readable without a plugin): assume a capable arm64 phone
  /// with enough RAM for the mid tiers. Erring permissive is safe — the actual
  /// model load (a later task) surfaces real OOM; this gate is advisory.
  static DeviceCapability _fallback() =>
      const DeviceCapability(totalRamMb: 6144, isArm64: true);

  static bool _detectArm64() {
    // No dart:io arch API. Mobile targets we ship (iOS/Android release) are
    // arm64-only; treat them as arm64. Desktop/test hosts report their real
    // 64-bit-ness via the pointer size heuristic only loosely, so we keep the
    // mobile assumption and let the (injectable) policy be what tests check.
    if (Platform.isIOS || Platform.isAndroid) return true;
    return true; // dev hosts: don't block the manager in debug
  }

  static Future<int?> _detectTotalRamMb() async {
    if (!Platform.isAndroid && !Platform.isLinux) return null;
    final f = File('/proc/meminfo');
    if (!await f.exists()) return null;
    final line = (await f.readAsLines()).firstWhere(
      (l) => l.startsWith('MemTotal:'),
      orElse: () => '',
    );
    if (line.isEmpty) return null;
    // Format: "MemTotal:       8123456 kB"
    final match = RegExp(r'(\d+)\s*kB').firstMatch(line);
    if (match == null) return null;
    final kb = int.tryParse(match.group(1)!);
    if (kb == null) return null;
    return kb ~/ 1024;
  }
}

/// Best-effort device capability, cached for the app run. Tests override this
/// with a fixed [DeviceCapability] to exercise the filter/warn policy.
final deviceCapabilityProvider = FutureProvider<DeviceCapability>((ref) async {
  return DeviceCapability.detect();
});
