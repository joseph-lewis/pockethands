// Offline-Ask PRD §4.6 / T-L7a — selection policy + account-namespaced root.
// Pure-Dart, no I/O: exercises the include/exclude rules, the size/count/byte
// caps, the binary sniff, and the account-namespaced path builder (incl. a
// red-on-leak isolation assertion and `..` traversal rejection).
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pockethands/features/local_models/offline_files_policy.dart';

OfflineFileCandidate _f(String path, [int bytes = 100]) =>
    OfflineFileCandidate(path, bytes);

void main() {
  group('OfflineFilesPolicy.select — include/exclude rules', () {
    const policy = OfflineFilesPolicy();

    test('includes ordinary text/source files (path-sorted, deterministic)',
        () {
      final sel = policy.select([
        _f('lib/main.dart'),
        _f('README.md'),
        _f('lib/a.dart'),
      ]);
      expect(sel.excluded, isEmpty);
      expect(sel.included.map((f) => f.relPath),
          ['README.md', 'lib/a.dart', 'lib/main.dart']);
      expect(sel.includedCount, 3);
      expect(sel.includedBytes, 300);
    });

    test('drops files under excluded dirs (.git, node_modules, build, …)', () {
      final sel = policy.select([
        _f('.git/config'),
        _f('node_modules/pkg/index.js'),
        _f('build/app.o'),
        _f('lib/keep.dart'),
        _f('sub/.dart_tool/x.json'),
      ]);
      expect(sel.included.map((f) => f.relPath), ['lib/keep.dart']);
      expect(
        sel.excluded
            .where((e) => e.reason == OfflineExcludeReason.excludedPath)
            .map((e) => e.file.relPath),
        containsAll(<String>[
          '.git/config',
          'node_modules/pkg/index.js',
          'sub/.dart_tool/x.json',
        ]),
      );
    });

    test('drops known binary extensions but keeps text', () {
      final sel = policy.select([
        _f('assets/logo.png'),
        _f('model.gguf'),
        _f('lib/code.dart'),
        _f('fonts/Inter.ttf'),
      ]);
      expect(sel.included.map((f) => f.relPath), ['lib/code.dart']);
      expect(
        sel.excluded
            .where((e) => e.reason == OfflineExcludeReason.binaryExtension)
            .length,
        3,
      );
    });

    test('drops files over the per-file size cap', () {
      const policy = OfflineFilesPolicy(maxFileBytes: 1000);
      final sel = policy.select([
        _f('big.txt', 5000),
        _f('ok.txt', 999),
        _f('edge.txt', 1000),
      ]);
      expect(sel.included.map((f) => f.relPath), ['edge.txt', 'ok.txt']);
      expect(
        sel.excluded.single.reason,
        OfflineExcludeReason.tooLarge,
      );
      expect(sel.excluded.single.file.relPath, 'big.txt');
    });
  });

  group('OfflineFilesPolicy.select — caps', () {
    test('enforces the total file-count cap deterministically', () {
      const policy = OfflineFilesPolicy(maxTotalFiles: 2);
      final sel = policy.select([
        _f('c.txt'),
        _f('a.txt'),
        _f('b.txt'),
      ]);
      // Sorted order ⇒ a,b included; c dropped on the count cap.
      expect(sel.included.map((f) => f.relPath), ['a.txt', 'b.txt']);
      expect(sel.excluded.single.reason,
          OfflineExcludeReason.totalFilesCapReached);
      expect(sel.excluded.single.file.relPath, 'c.txt');
    });

    test('enforces the total byte cap', () {
      const policy = OfflineFilesPolicy(maxTotalBytes: 250);
      final sel = policy.select([
        _f('a.txt', 100),
        _f('b.txt', 100),
        _f('c.txt', 100),
      ]);
      expect(sel.includedBytes, 200);
      expect(sel.included.map((f) => f.relPath), ['a.txt', 'b.txt']);
      expect(sel.excluded.single.reason,
          OfflineExcludeReason.totalBytesCapReached);
    });
  });

  group('OfflineFilesPolicy helpers', () {
    const policy = OfflineFilesPolicy();

    test('isExcludedPath matches any path segment', () {
      expect(policy.isExcludedPath('a/node_modules/b.js'), isTrue);
      expect(policy.isExcludedPath('lib/main.dart'), isFalse);
    });

    test('hasBinaryExtension is case-insensitive', () {
      expect(policy.hasBinaryExtension('IMG.PNG'), isTrue);
      expect(policy.hasBinaryExtension('notes.md'), isFalse);
      expect(policy.hasBinaryExtension('Makefile'), isFalse);
    });

    test('looksBinary flags a NUL byte in the sampled prefix', () {
      expect(OfflineFilesPolicy.looksBinary([104, 105, 0, 1]), isTrue);
      expect(OfflineFilesPolicy.looksBinary('hello'.codeUnits), isFalse);
    });
  });

  group('OfflineFilesPolicy.offlineRootPath — account namespacing', () {
    test('namespaces by account + repo and sanitizes the `github:` colon', () {
      final root = OfflineFilesPolicy.offlineRootPath(
        appSupportPath: '/app/support',
        accountId: 'github:12345',
        repoKey: 'octocat/hello-world',
      );
      expect(root,
          p.join('/app/support', 'offline', 'github_12345', 'octocat_hello-world'));
    });

    test('two accounts never resolve to the same root (red-on-leak)', () {
      final a = OfflineFilesPolicy.offlineRootPath(
        appSupportPath: '/s',
        accountId: 'github:1',
        repoKey: 'r',
      );
      final b = OfflineFilesPolicy.offlineRootPath(
        appSupportPath: '/s',
        accountId: 'github:2',
        repoKey: 'r',
      );
      expect(a, isNot(equals(b)));
    });

    test('rejects `..` traversal in the repo key and empty ids', () {
      expect(
        () => OfflineFilesPolicy.offlineRootPath(
          appSupportPath: '/s',
          accountId: 'github:1',
          repoKey: '..',
        ),
        throwsArgumentError,
      );
      expect(
        () => OfflineFilesPolicy.offlineRootPath(
          appSupportPath: '/s',
          accountId: '',
          repoKey: 'r',
        ),
        throwsArgumentError,
      );
    });

    test('a `/`-bearing repo key collapses to a single safe segment', () {
      final root = OfflineFilesPolicy.offlineRootPath(
        appSupportPath: '/s',
        accountId: 'github:1',
        repoKey: 'a/../b',
      );
      // No path separator survives ⇒ cannot escape the account dir.
      expect(p.split(root).last, 'a_.._b');
      expect(root, isNot(contains('${p.separator}b')));
    });
  });
}
