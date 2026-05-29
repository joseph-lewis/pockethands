// Unit tests for the Paste-JSON parser `parseMcpPasteJson` (tracker T2).
// Pins the PRD §10.2 requirement:
//   "Paste-JSON parser accepts both Cursor `mcpServers` and OpenHands
//    `*_servers` shapes; rejects malformed JSON gracefully."
//
// Also asserts each parsed entry feeds cleanly into the §4.2 classifier
// (mcp_classify.dart) — the whole point of the parser is to normalise into
// entries `classifyMcpEntry` can read.
//
// Pure logic — no Flutter widgets, no network, no Riverpod. Runs in
// milliseconds, so it's safe to run on its own per iteration.

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/settings/mcp/mcp_classify.dart';
import 'package:pockethands/features/settings/mcp/mcp_paste_parser.dart';

void main() {
  group('parseMcpPasteJson — Cursor/Claude mcpServers shape', () {
    test('remote URL + stdio entries both parse and normalise', () {
      const json = '''
      {
        "mcpServers": {
          "my-remote": {
            "url": "https://mcp.example.com/shttp",
            "headers": { "Authorization": "Bearer abc" }
          },
          "fetch": {
            "command": "uvx",
            "args": ["mcp-server-fetch"],
            "env": {}
          }
        }
      }
      ''';
      final r = parseMcpPasteJson(json);
      expect(r.ok, isTrue);
      expect(r.error, isNull);
      expect(r.entries.length, 2);

      final byName = {for (final e in r.entries) e.name: e};
      expect(byName.keys, containsAll(<String>['my-remote', 'fetch']));

      // Remote entry keeps url + headers and classifies portable.
      final remote = byName['my-remote']!;
      expect(remote.entry['url'], 'https://mcp.example.com/shttp');
      expect(classifyMcpEntry(remote.entry).transport, McpTransport.remote);
      expect(classifyMcpEntry(remote.entry).portable, isTrue);

      // stdio uvx entry normalises to command/args/env and classifies portable.
      final fetch = byName['fetch']!;
      expect(fetch.entry['command'], 'uvx');
      expect(classifyMcpEntry(fetch.entry).transport, McpTransport.stdio);
      expect(classifyMcpEntry(fetch.entry).portable, isTrue);
    });

    test('non-portable stdio entry parses then classifies blocked', () {
      const json = '''
      { "mcpServers": { "pw": { "command": "npx", "args": ["@playwright/mcp"] } } }
      ''';
      final r = parseMcpPasteJson(json);
      expect(r.ok, isTrue);
      expect(r.entries.single.name, 'pw');
      expect(classifyMcpEntry(r.entries.single.entry).portable, isFalse);
    });

    test('non-object server values are skipped, not crashed on', () {
      const json = '''
      { "mcpServers": { "ok": { "url": "https://a.example/x" }, "bad": 42 } }
      ''';
      final r = parseMcpPasteJson(json);
      expect(r.ok, isTrue);
      expect(r.entries.length, 1);
      expect(r.entries.single.name, 'ok');
    });
  });

  group('parseMcpPasteJson — OpenHands native *_servers shape', () {
    test('sse/shttp/stdio servers all parse and normalise', () {
      const json = '''
      {
        "sse_servers": [ "https://sse.example.com/mcp" ],
        "shttp_servers": [ { "url": "https://shttp.example.com/mcp", "api_key": "k123" } ],
        "stdio_servers": [ { "name": "fetch", "command": "uvx", "args": ["mcp-server-fetch"], "env": {} } ]
      }
      ''';
      final r = parseMcpPasteJson(json);
      expect(r.ok, isTrue);
      expect(r.entries.length, 3);

      final byName = {for (final e in r.entries) e.name: e};
      // sse bare-string URL → host-derived name, remote + portable.
      final sse = byName['sse.example.com']!;
      expect(sse.entry['url'], 'https://sse.example.com/mcp');
      expect(classifyMcpEntry(sse.entry).transport, McpTransport.remote);

      // shttp object with api_key → Bearer header injected, remote + portable.
      final shttp = byName['shttp.example.com']!;
      expect(shttp.entry['url'], 'https://shttp.example.com/mcp');
      expect((shttp.entry['headers'] as Map)['Authorization'], 'Bearer k123');
      expect(classifyMcpEntry(shttp.entry).portable, isTrue);

      // stdio named entry → command/args/env, portable uvx.
      final fetch = byName['fetch']!;
      expect(fetch.entry['command'], 'uvx');
      expect(classifyMcpEntry(fetch.entry).portable, isTrue);
    });

    test('partial native shape (only stdio_servers) parses', () {
      const json = '''
      { "stdio_servers": [ { "command": "marionette_mcp" } ] }
      ''';
      final r = parseMcpPasteJson(json);
      expect(r.ok, isTrue);
      expect(r.entries.length, 1);
      // nameless stdio → synthesised name; non-portable per §4.2 denylist.
      expect(r.entries.single.name, 'stdio-1');
      expect(classifyMcpEntry(r.entries.single.entry).portable, isFalse);
    });

    test('non-string / non-map list items are skipped', () {
      const json = '''
      { "sse_servers": [ 42, { "no_url": true }, "https://ok.example/x" ] }
      ''';
      final r = parseMcpPasteJson(json);
      expect(r.ok, isTrue);
      expect(r.entries.length, 1);
      expect(r.entries.single.entry['url'], 'https://ok.example/x');
    });
  });

  group('parseMcpPasteJson — malformed / unrecognised input', () {
    test('blank paste is rejected gracefully', () {
      final r = parseMcpPasteJson('   ');
      expect(r.ok, isFalse);
      expect(r.error, isNotNull);
      expect(r.entries, isEmpty);
    });

    test('malformed JSON is rejected without throwing', () {
      final r = parseMcpPasteJson('{ "mcpServers": { broken ');
      expect(r.ok, isFalse);
      expect(r.error, isNotNull);
      expect(r.entries, isEmpty);
    });

    test('top-level JSON array is rejected', () {
      final r = parseMcpPasteJson('[1, 2, 3]');
      expect(r.ok, isFalse);
      expect(r.error, isNotNull);
    });

    test('object without any recognised key is rejected', () {
      final r = parseMcpPasteJson('{ "something_else": true }');
      expect(r.ok, isFalse);
      expect(r.error, contains('mcpServers'));
    });

    test('mcpServers with wrong type is rejected gracefully', () {
      final r = parseMcpPasteJson('{ "mcpServers": [1,2,3] }');
      expect(r.ok, isFalse);
      expect(r.error, isNotNull);
      expect(r.entries, isEmpty);
    });
  });

  group('parseMcpConfigMap — already-decoded entry point', () {
    test('decoded map normalises the same as the string path', () {
      final r = parseMcpConfigMap(<String, Object?>{
        'mcpServers': <String, Object?>{
          'r': <String, Object?>{'url': 'https://m.example/x'},
        },
      });
      expect(r.ok, isTrue);
      expect(r.entries.single.entry['url'], 'https://m.example/x');
    });

    test('well-formed but empty config yields zero entries (still ok)', () {
      final r = parseMcpConfigMap(<String, Object?>{'mcpServers': <String, Object?>{}});
      expect(r.ok, isTrue);
      expect(r.entries, isEmpty);
    });
  });
}
