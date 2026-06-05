// Offline-Ask PRD §4.6 / T-L7 — per-project offline files: the pure-Dart
// SELECTION POLICY + account-namespaced root path builder (sub-step T-L7a).
//
// T-L7 ("Make available offline") downloads a repo's *text* files into an
// account-namespaced app-private dir `…/offline/<account_id>/<repo_key>/` that
// the read-only ASK tools (T-L3, read_only_tools.dart) grep/read. This file is
// the headless, network-free FOUNDATION of that task: it decides WHICH files
// are eligible — skip binaries/large blobs, honor .gitignore-style excludes,
// enforce per-file size + total count/byte caps (PRD §4.6) — and builds the
// account-namespaced root path that mirrors the scheme the read-only tools
// already bind to (`ReadOnlyToolRegistry.rootPath`).
//
// The drift `offline_projects` table + download orchestration + the per-project
// "Make available offline" toggle UI are the following sub-steps (T-L7b/T-L7c)
// and build on this policy. Keeping selection pure (no networking, no real
// filesystem walk) makes it a clean red-on-regression unit-test target
// (PRD §8: include/exclude rules, size/count caps, account namespacing).

import 'package:path/path.dart' as p;

/// One file considered for the offline mirror: its POSIX root-relative path
/// and size in bytes. Produced by the (future) repo file lister; consumed by
/// [OfflineFilesPolicy.select] which never touches the disk itself.
class OfflineFileCandidate {
  const OfflineFileCandidate(this.relPath, this.bytes);

  /// POSIX-style path relative to the repo root, e.g. `lib/main.dart`.
  final String relPath;

  /// Size of the file in bytes.
  final int bytes;

  @override
  String toString() => 'OfflineFileCandidate($relPath, $bytes B)';
}

/// Why a candidate was left OUT of the offline mirror. Surfaced so the UI/tests
/// can explain exactly which rule dropped a file.
enum OfflineExcludeReason {
  /// A path segment matched an excluded directory (`.git`, `node_modules`, …).
  excludedPath,

  /// The file extension is a known binary type (image/archive/lib/model/…).
  binaryExtension,

  /// The file is larger than [OfflineFilesPolicy.maxFileBytes].
  tooLarge,

  /// The total included-file COUNT cap was already reached.
  totalFilesCapReached,

  /// Including this file would exceed the total included-BYTES cap.
  totalBytesCapReached,
}

/// A single excluded candidate paired with the reason it was dropped.
class OfflineExclusion {
  const OfflineExclusion(this.file, this.reason);
  final OfflineFileCandidate file;
  final OfflineExcludeReason reason;

  @override
  String toString() => 'OfflineExclusion(${file.relPath}, ${reason.name})';
}

/// The deterministic result of applying [OfflineFilesPolicy.select] to a set of
/// candidates: what to mirror, what was dropped (with reasons), and the running
/// totals the UI shows ("612 files • 18 MB").
class OfflineSelection {
  OfflineSelection(this.included, this.excluded);

  /// Files to mirror, in deterministic (path-sorted) order.
  final List<OfflineFileCandidate> included;

  /// Files left out, each with the rule that dropped it.
  final List<OfflineExclusion> excluded;

  /// Number of files that will be mirrored.
  int get includedCount => included.length;

  /// Total bytes that will be mirrored.
  int get includedBytes =>
      included.fold(0, (sum, f) => sum + f.bytes);
}

/// The pure-Dart policy that decides which repo files become offline-available
/// and where the per-account mirror lives. Construct once (defaults are
/// mobile-sane per PRD §4.6) or override caps/excludes for tests.
class OfflineFilesPolicy {
  const OfflineFilesPolicy({
    this.maxFileBytes = defaultMaxFileBytes,
    this.maxTotalFiles = defaultMaxTotalFiles,
    this.maxTotalBytes = defaultMaxTotalBytes,
    this.excludedDirSegments = defaultExcludedDirSegments,
    this.binaryExtensions = defaultBinaryExtensions,
  });

  /// Per-file ceiling: anything larger is treated as a blob and skipped
  /// (default 1 MiB — source files are far smaller; large files are usually
  /// data/binaries we do not want the model grepping).
  final int maxFileBytes;

  /// Cap on the number of mirrored files (default 5000).
  final int maxTotalFiles;

  /// Cap on total mirrored bytes (default 200 MiB).
  final int maxTotalBytes;

  /// Directory names that exclude any file beneath them, matched against ANY
  /// segment of the relative path (`.gitignore`-style, pragmatic subset).
  final Set<String> excludedDirSegments;

  /// File extensions (lowercase, leading dot) treated as binary and skipped.
  final Set<String> binaryExtensions;

  static const int defaultMaxFileBytes = 1 << 20; // 1 MiB
  static const int defaultMaxTotalFiles = 5000;
  static const int defaultMaxTotalBytes = 200 << 20; // 200 MiB

  /// Common build/dependency/VCS dirs no one wants grepped offline.
  static const Set<String> defaultExcludedDirSegments = {
    '.git',
    '.hg',
    '.svn',
    'node_modules',
    'build',
    'dist',
    'out',
    '.dart_tool',
    '.idea',
    '.vscode',
    '.gradle',
    'Pods',
    'DerivedData',
    '__pycache__',
    '.venv',
    'venv',
    'target',
    'vendor',
    'coverage',
  };

  /// Extensions that are binary/blobby — images, archives, native libs, model
  /// files, fonts, media, compiled artifacts.
  static const Set<String> defaultBinaryExtensions = {
    '.png', '.jpg', '.jpeg', '.gif', '.bmp', '.ico', '.webp', '.tiff', '.svgz',
    '.pdf', '.zip', '.gz', '.tar', '.tgz', '.bz2', '.xz', '.7z', '.rar',
    '.so', '.dylib', '.a', '.o', '.dll', '.exe', '.bin', '.class', '.jar',
    '.gguf', '.onnx', '.pt', '.pth', '.safetensors', '.ckpt', '.tflite',
    '.woff', '.woff2', '.ttf', '.otf', '.eot',
    '.mp3', '.mp4', '.wav', '.ogg', '.flac', '.mov', '.avi', '.mkv', '.webm',
    '.heic', '.heif', '.psd', '.sketch', '.wasm', '.db', '.sqlite', '.dat',
  };

  /// True when [relPath] sits under (or is) an excluded directory segment.
  bool isExcludedPath(String relPath) {
    final segments = p.posix.split(_posix(relPath));
    for (final seg in segments) {
      if (excludedDirSegments.contains(seg)) return true;
    }
    return false;
  }

  /// True when [relPath]'s extension is a known binary type.
  bool hasBinaryExtension(String relPath) {
    final ext = p.extension(_posix(relPath)).toLowerCase();
    return ext.isNotEmpty && binaryExtensions.contains(ext);
  }

  /// Apply every rule to [candidates] and return the deterministic
  /// [OfflineSelection]. Candidates are processed in path-sorted order so the
  /// result (and which files the count/byte caps drop) is stable.
  OfflineSelection select(Iterable<OfflineFileCandidate> candidates) {
    final sorted = candidates.toList()
      ..sort((a, b) => a.relPath.compareTo(b.relPath));
    final included = <OfflineFileCandidate>[];
    final excluded = <OfflineExclusion>[];
    var runningBytes = 0;

    for (final c in sorted) {
      if (isExcludedPath(c.relPath)) {
        excluded.add(OfflineExclusion(c, OfflineExcludeReason.excludedPath));
        continue;
      }
      if (hasBinaryExtension(c.relPath)) {
        excluded.add(OfflineExclusion(c, OfflineExcludeReason.binaryExtension));
        continue;
      }
      if (c.bytes > maxFileBytes) {
        excluded.add(OfflineExclusion(c, OfflineExcludeReason.tooLarge));
        continue;
      }
      if (included.length >= maxTotalFiles) {
        excluded
            .add(OfflineExclusion(c, OfflineExcludeReason.totalFilesCapReached));
        continue;
      }
      if (runningBytes + c.bytes > maxTotalBytes) {
        excluded
            .add(OfflineExclusion(c, OfflineExcludeReason.totalBytesCapReached));
        continue;
      }
      included.add(c);
      runningBytes += c.bytes;
    }
    return OfflineSelection(included, excluded);
  }

  /// Heuristic binary sniff for when the extension is unknown: a NUL byte in
  /// the sampled prefix means "not text". Lets the downloader skip a binary
  /// blob that slipped past the extension list. [prefix] should be the first
  /// few KiB of the file.
  static bool looksBinary(List<int> prefix) {
    for (final b in prefix) {
      if (b == 0) return true;
    }
    return false;
  }

  /// Build the account-namespaced offline ROOT for [repoKey] under
  /// [appSupportPath] — the directory the read-only tools bind their
  /// [ReadOnlyToolRegistry.rootPath] to. Mirrors `…/offline/<account>/<repo>`.
  ///
  /// Both ids are sanitized into a single safe path segment (so `github:123`
  /// becomes `github_123` and a `/`-bearing repo key collapses to one segment),
  /// which makes cross-account collision and `..` traversal impossible by
  /// construction (PRD §4.6 account namespacing; safety guard mirrors
  /// read_only_tools' confinement intent).
  static String offlineRootPath({
    required String appSupportPath,
    required String accountId,
    required String repoKey,
  }) {
    final account = _sanitizeSegment(accountId);
    final repo = _sanitizeSegment(repoKey);
    if (account.isEmpty) {
      throw ArgumentError.value(accountId, 'accountId', 'empty after sanitize');
    }
    if (repo.isEmpty) {
      throw ArgumentError.value(repoKey, 'repoKey', 'empty after sanitize');
    }
    return p.join(appSupportPath, 'offline', account, repo);
  }

  static String _posix(String path) => path.replaceAll(r'\', '/');

  /// Collapse [raw] to a single filesystem-safe path segment: keep
  /// `[A-Za-z0-9._-]`, replace everything else (including `/`, `\`, `:`) with
  /// `_`, and refuse the traversal segments `.`/`..` outright.
  static String _sanitizeSegment(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (cleaned == '.' || cleaned == '..') {
      throw ArgumentError.value(raw, 'segment', 'traversal segment not allowed');
    }
    return cleaned;
  }
}
