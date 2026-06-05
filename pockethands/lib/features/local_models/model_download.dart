// Offline-Ask PRD §5 T-L2 — download state machine value types.
//
// Pure data: the per-model download state ([ModelDownloadState]) the service
// emits and the UI renders, plus the [RangedDownload] byte-source contract the
// service consumes (real impl = dio; tests inject a fake chunked stream).
import 'package:flutter/foundation.dart';

/// The lifecycle of one model in the manager. `available` = not on device;
/// `downloaded` = present + sha256-verified. `paused`/`failed` keep a resumable
/// `.part` on disk; `queued`→`downloading`→`verifying`→`downloaded` is the
/// happy path (PRD §5 T-L2 "queued → downloading X% → verifying → ready").
enum ModelDownloadStatus {
  available,
  queued,
  downloading,
  verifying,
  downloaded,
  paused,
  failed,
}

/// Immutable snapshot of a model's download progress (PRD §5 T-L2 "percent +
/// downloaded/total + speed + ETA").
@immutable
class ModelDownloadState {
  const ModelDownloadState({
    required this.modelId,
    required this.status,
    this.received = 0,
    this.total = 0,
    this.bytesPerSec,
    this.eta,
    this.error,
  });

  final String modelId;
  final ModelDownloadStatus status;

  /// Bytes written so far (includes the resumed `.part` prefix).
  final int received;

  /// Full expected size in bytes (0 until known).
  final int total;

  /// Instantaneous transfer rate; null until two samples exist.
  final double? bytesPerSec;

  /// Estimated time remaining; null until [bytesPerSec] is known.
  final Duration? eta;

  /// Human-readable failure reason when [status] == failed.
  final String? error;

  /// 0.0–1.0; 0 when [total] is unknown.
  double get fraction =>
      total > 0 ? (received / total).clamp(0.0, 1.0).toDouble() : 0.0;

  int get percent => (fraction * 100).round();

  bool get isActive =>
      status == ModelDownloadStatus.queued ||
      status == ModelDownloadStatus.downloading ||
      status == ModelDownloadStatus.verifying;

  ModelDownloadState copyWith({
    ModelDownloadStatus? status,
    int? received,
    int? total,
    double? bytesPerSec,
    Duration? eta,
    String? error,
    bool clearRate = false,
    bool clearError = false,
  }) =>
      ModelDownloadState(
        modelId: modelId,
        status: status ?? this.status,
        received: received ?? this.received,
        total: total ?? this.total,
        bytesPerSec: clearRate ? null : (bytesPerSec ?? this.bytesPerSec),
        eta: clearRate ? null : (eta ?? this.eta),
        error: clearError ? null : (error ?? this.error),
      );

  @override
  String toString() =>
      'ModelDownloadState($modelId, $status, $received/$total, '
      '${bytesPerSec?.toStringAsFixed(0)} B/s)';
}

/// The byte-source contract the service consumes. The real opener wraps dio
/// with an HTTP Range request; tests provide a fake that yields scripted chunks.
@immutable
class RangedDownload {
  const RangedDownload({
    required this.totalBytes,
    required this.chunks,
    required this.rangeSupported,
  });

  /// FULL file size (not the remaining-bytes count) so the service can render a
  /// correct percent even on a resumed download.
  final int totalBytes;

  /// The remaining bytes, streamed from `rangeStart` onward.
  final Stream<List<int>> chunks;

  /// Whether the server honoured the Range request (HTTP 206). When false on a
  /// resume attempt the service restarts from 0 (PRD §5 T-L2 "otherwise
  /// restart").
  final bool rangeSupported;
}

/// Opens a (possibly ranged) byte stream for [url] starting at [rangeStart].
typedef DownloadOpener = Future<RangedDownload> Function(
  String url, {
  required int rangeStart,
});
