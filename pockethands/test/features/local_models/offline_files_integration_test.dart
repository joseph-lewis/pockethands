// Offline-Ask T-L7c (c1) integration — the offline-files pipeline lines up with
// the read-only ASK surface end-to-end:
//
//   OfflineFilesPolicy.select → OfflineFilesService.materialize (to disk under
//   the account-namespaced root) → ReadOnlyToolRegistry bound to that root
//   greps / reads / lists / globs the mirrored files.
//
// Uses an in-memory drift DB + an in-memory byte source (no network), proving
// T-L3's read-only tools operate over a REAL materialized root produced by the
// T-L7b service — which is exactly what the local lane (T-L4/T-L5) will bind to.
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/cache/app_database.dart';
import 'package:pockethands/features/local_models/offline_files_policy.dart';
import 'package:pockethands/features/local_models/offline_files_service.dart';
import 'package:pockethands/features/local_models/read_only_tools.dart';

/// In-memory byte source: hands back the bytes for a known path, throws for an
/// unknown one (which the service records as a skip, not a fatal error).
class _MapSource implements OfflineFileSource {
  _MapSource(this.files);
  final Map<String, String> files;

  @override
  Future<List<int>> readFileBytes(String relPath) async {
    final v = files[relPath];
    if (v == null) throw StateError('missing $relPath');
    return utf8.encode(v);
  }
}

void main() {
  late AppDatabase db;
  late Directory support;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    support = await Directory.systemTemp.createTemp('offline_integ');
  });

  tearDown(() async {
    await db.close();
    if (await support.exists()) await support.delete(recursive: true);
  });

  test('read-only tools grep/read/list/glob over the materialized root',
      () async {
    const account = 'github:42';
    const repoKey = 'github:octocat/Hello-World';
    final files = <String, String>{
      'lib/auth.dart': 'String login() => "ok"; // handles auth here',
      'README.md': '# Hello\nProject docs live here.',
      'lib/util/math.dart': 'int add(int a, int b) => a + b;',
    };

    const policy = OfflineFilesPolicy();
    final selection = policy.select(
      files.entries.map(
        (e) => OfflineFileCandidate(e.key, utf8.encode(e.value).length),
      ),
    );

    final service = OfflineFilesService(OfflineProjectsDao(db));
    final result = await service.materialize(
      appSupportPath: support.path,
      accountId: account,
      repoKey: repoKey,
      selection: selection,
      source: _MapSource(files),
    );
    expect(result.fileCount, 3);

    // The read-only ASK registry binds to the SAME on-disk root.
    final tools = ReadOnlyToolRegistry(result.rootPath);

    // grep finds the auth comment in the mirrored source.
    final hits = tools.grep('auth');
    expect(hits.map((m) => m.file), contains('lib/auth.dart'));

    // read_file returns the mirrored content.
    expect(tools.readFile('README.md'), contains('Project docs live here.'));

    // glob + list_dir see the mirrored tree.
    expect(
      tools.glob('lib/**'),
      containsAll(<String>['lib/auth.dart', 'lib/util/math.dart']),
    );
    expect(tools.listDir('.'), containsAll(<String>['lib', 'README.md']));

    // Safety: the registry over the offline root exposes EXACTLY the 4 read
    // tools — no mutation can ever reach the materialized mirror.
    expect(tools.tools.keys.toSet(), ReadOnlyToolRegistry.toolNames);

    // And the registry row was persisted for the toggle to reflect.
    final row = await OfflineProjectsDao(db).getByKey(account, repoKey);
    expect(row, isNotNull);
    expect(row!.fileCount, 3);
  });
}
