// T-W7 — pure-function coverage for the web build client (GoCode Web App
// Build→Host→Install Sub-PRD §2.2). These are the headless, no-network units:
// the SSE frame parser and the terminal-JSON decoder. The full live deploy is
// the emulator E2E step (T-W10).

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/web_install/web_build_service.dart';

Stream<List<int>> _bytes(String s) =>
    Stream<List<int>>.value(utf8.encode(s));

Stream<List<int>> _chunkedBytes(List<String> chunks) =>
    Stream<List<int>>.fromIterable(chunks.map(utf8.encode));

void main() {
  group('WebBuildService.parseSse', () {
    test('parses stage frames then a terminal ready event', () async {
      const raw =
          'event: cloning\ndata: {"stage":"cloning","status":"cloning"}\n\n'
          'event: building\ndata: {"stage":"building","status":"building"}\n\n'
          'event: ready\ndata: {"status":"ready","slug":"mysite",'
          '"url":"https://mysite.jeltechsolutions.com"}\n\n';
      final events = await WebBuildService.parseSse(_bytes(raw)).toList();
      expect(events, hasLength(3));
      expect(events[0].stage, 'cloning');
      expect(events[1].stage, 'building');
      expect(events.last.isReady, isTrue);
      expect(events.last.isTerminal, isTrue);
      expect(events.last.data['url'], 'https://mysite.jeltechsolutions.com');
    });

    test('passes heartbeats through and ignores comments', () async {
      const raw =
          ': keep-alive\n'
          'event: heartbeat\ndata: {"status":"heartbeat"}\n\n'
          'event: error\ndata: {"status":"error","reason":"build_error"}\n\n';
      final events = await WebBuildService.parseSse(_bytes(raw)).toList();
      expect(events, hasLength(2));
      expect(events[0].isHeartbeat, isTrue);
      expect(events[1].isError, isTrue);
    });

    test('parses frames split across byte chunks and flushes final tail',
        () async {
      final events = await WebBuildService.parseSse(_chunkedBytes(<String>[
        'event: detect',
        'ing\ndata: {"stage":"detect',
        'ing","status":"detecting"}\n\nevent: publishing\n',
        'data: {"stage":"publishing","status":"publishing"}',
      ])).toList();

      expect(events, hasLength(2));
      expect(events.first.stage, WebDeployStage.detecting);
      expect(events.last.stage, WebDeployStage.publishing);
    });
  });

  group('WebDeployResult.fromJson', () {
    test('decodes a ready job with url/slug/timings', () {
      final r = WebDeployResult.fromJson(<String, dynamic>{
        'deployId': 'd1',
        'status': 'ready',
        'slug': 'mysite',
        'url': 'https://mysite.jeltechsolutions.com',
        'kind': 'vite',
        'fileCount': 12,
        'size': 34567,
        'expiresAt': 1700000000,
        'timingsMs': {'cloning': 800, 'building': 4200},
      });
      expect(r.isReady, isTrue);
      expect(r.slug, 'mysite');
      expect(r.url, 'https://mysite.jeltechsolutions.com');
      expect(r.fileCount, 12);
      expect(r.totalServerMs, 5000);
    });

    test('decodes an error job with classified fields', () {
      final r = WebDeployResult.fromJson(<String, dynamic>{
        'deployId': 'd2',
        'status': 'error',
        'stage': 'building',
        'reason': 'build_error',
        'logTail': 'npm ERR! missing script: build',
        'classified': {'kind': 'build_error', 'hint': 'add a build script'},
      });
      expect(r.isError, isTrue);
      expect(r.errorStage, 'building');
      expect(r.classified?['kind'], 'build_error');
    });

    test('a malformed body decodes to an error status, never throws', () {
      final r = WebDeployResult.fromJson('not a map');
      expect(r.status, WebDeployStage.error);
      expect(r.deployId, '');
    });
  });
}
