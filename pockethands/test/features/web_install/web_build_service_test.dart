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

    // I1b — build-stage coverage. The live server-side "build runs to
    // completion" leg is deferred to I1b-HUMAN (needs a redeployed WSL image
    // with the iter-212 GIT_TERMINAL_PROMPT fix); this exercises the client's
    // build-stage state machine end-to-end from parsed SSE frames.
    test('building stage progresses through to a ready terminal event',
        () async {
      const raw =
          'event: cloning\ndata: {"stage":"cloning","status":"cloning"}\n\n'
          'event: detecting\ndata: {"stage":"detecting","status":"detecting"}\n\n'
          'event: building\ndata: {"stage":"building","status":"building"}\n\n'
          'event: publishing\ndata: {"stage":"publishing","status":"publishing"}\n\n'
          'event: ready\ndata: {"status":"ready","slug":"mysite",'
          '"url":"https://mysite.jeltechsolutions.com",'
          '"timingsMs":{"cloning":300,"detecting":100,"building":4200,"publishing":200}}\n\n';
      final events = await WebBuildService.parseSse(_bytes(raw)).toList();
      expect(events, hasLength(5));
      final buildIdx =
          events.indexWhere((e) => e.stage == WebDeployStage.building);
      expect(buildIdx, greaterThan(-1));
      expect(events[buildIdx].isTerminal, isFalse);
      final terminal = WebDeployResult.fromJson(events.last.data);
      expect(terminal.isReady, isTrue);
      expect(terminal.timingsMs['building'], 4200);
      expect(terminal.totalServerMs, 4800);
    });

    test('building stage fails and surfaces a classified build_error',
        () async {
      const raw =
          'event: cloning\ndata: {"stage":"cloning","status":"cloning"}\n\n'
          'event: building\ndata: {"stage":"building","status":"building"}\n\n'
          'event: error\ndata: {"status":"error","stage":"building",'
          '"reason":"build_error","logTail":"npm ERR! missing script: build",'
          '"classified":{"kind":"build_error","hint":"add a build script"}}\n\n';
      final events = await WebBuildService.parseSse(_bytes(raw)).toList();
      expect(events, hasLength(3));
      expect(events.last.isError, isTrue);
      expect(events.last.isTerminal, isTrue);
      final terminal = WebDeployResult.fromJson(events.last.data);
      expect(terminal.isError, isTrue);
      expect(terminal.errorStage, WebDeployStage.building);
      expect(terminal.classified?['kind'], 'build_error');
      expect(terminal.errorReason, 'build_error');
    });

    // I1c — publish-stage coverage. The live server-side "publish + URL
    // responds" leg is deferred to a HUMAN device/live-server check (same
    // WSL-deploy blocker as I1b-HUMAN); this exercises the client's
    // publishing-stage state machine end-to-end from parsed SSE frames,
    // proving the terminal `ready` event's `url`/`expiresAt`/`createdAt`
    // fields (what the Open-menu deploy metadata reads, I1d) decode
    // correctly off a realistic publish-stage SSE sequence.
    test('publishing stage progresses to ready with a live url + expiry',
        () async {
      const raw =
          'event: cloning\ndata: {"stage":"cloning","status":"cloning"}\n\n'
          'event: detecting\ndata: {"stage":"detecting","status":"detecting"}\n\n'
          'event: building\ndata: {"stage":"building","status":"building"}\n\n'
          'event: publishing\ndata: {"stage":"publishing","status":"publishing"}\n\n'
          'event: ready\ndata: {"status":"ready","slug":"mysite",'
          '"url":"https://mysite.jeltechsolutions.com","fileCount":9,'
          '"size":45678,"createdAt":1700000000,"expiresAt":1707776000,'
          '"timingsMs":{"cloning":300,"detecting":100,"building":4200,'
          '"publishing":650}}\n\n';
      final events = await WebBuildService.parseSse(_bytes(raw)).toList();
      expect(events, hasLength(5));
      final publishIdx =
          events.indexWhere((e) => e.stage == WebDeployStage.publishing);
      expect(publishIdx, greaterThan(-1));
      expect(events[publishIdx].isTerminal, isFalse);
      final terminal = WebDeployResult.fromJson(events.last.data);
      expect(terminal.isReady, isTrue);
      expect(terminal.url, 'https://mysite.jeltechsolutions.com');
      expect(terminal.slug, 'mysite');
      expect(terminal.createdAt, 1700000000);
      expect(terminal.expiresAt, 1707776000);
      expect(terminal.timingsMs['publishing'], 650);
      expect(terminal.totalServerMs, 5250);
    });

    test('publishing stage fails and surfaces a classified publish_error',
        () async {
      const raw =
          'event: cloning\ndata: {"stage":"cloning","status":"cloning"}\n\n'
          'event: building\ndata: {"stage":"building","status":"building"}\n\n'
          'event: publishing\ndata: {"stage":"publishing","status":"publishing"}\n\n'
          'event: error\ndata: {"status":"error","stage":"publishing",'
          '"reason":"publish_error","logTail":"rsync: connection refused",'
          '"classified":{"kind":"publish_error","hint":"host unreachable"}}\n\n';
      final events = await WebBuildService.parseSse(_bytes(raw)).toList();
      expect(events, hasLength(4));
      expect(events.last.isError, isTrue);
      expect(events.last.isTerminal, isTrue);
      final terminal = WebDeployResult.fromJson(events.last.data);
      expect(terminal.isError, isTrue);
      expect(terminal.errorStage, WebDeployStage.publishing);
      expect(terminal.classified?['kind'], 'publish_error');
      expect(terminal.errorReason, 'publish_error');
      // The result never carries a live url on a publish failure.
      expect(terminal.url, isNull);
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
