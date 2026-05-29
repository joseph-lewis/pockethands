// Unit tests for the §4.2 portability classifier `classifyMcpEntry`
// (tracker T1). Pins the PRD §10.2 truth table:
//   "remote ok, stdio-local blocked, uvx-package allowed, localhost blocked,
//    Windows path blocked."
// Plus the conservative-default and denylist branches that back those rules.
//
// Pure logic — no Flutter widgets, no network, no Riverpod. Runs in
// milliseconds, so it's safe to run on its own per iteration.

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/settings/mcp/mcp_classify.dart';

void main() {
  group('classifyMcpEntry — §4.2 truth table', () {
    test('remote URL entry is portable', () {
      final r = classifyMcpEntry(<String, Object?>{
        'url': 'https://mcp.example.com/shttp',
        'headers': <String, Object?>{'Authorization': 'Bearer xyz'},
      });
      expect(r.transport, McpTransport.remote);
      expect(r.portable, isTrue);
      expect(r.reason, isNull);
    });

    test('stdio absolute host path (/Users/...) is blocked', () {
      final r = classifyMcpEntry(<String, Object?>{
        'command': '/Users/joe/bin/my-mcp',
        'args': <String>[],
      });
      expect(r.transport, McpTransport.stdio);
      expect(r.portable, isFalse);
      expect(r.reason, isNotNull);
    });

    test('uvx self-contained package is allowed', () {
      final r = classifyMcpEntry(<String, Object?>{
        'command': 'uvx',
        'args': <String>['mcp-server-fetch'],
        'env': <String, Object?>{},
      });
      expect(r.transport, McpTransport.stdio);
      expect(r.portable, isTrue);
      expect(r.reason, isNull);
    });

    test('stdio referencing localhost is blocked', () {
      final r = classifyMcpEntry(<String, Object?>{
        'command': 'uvx',
        'args': <String>['mcp-proxy', '--url', 'http://localhost:8080'],
      });
      expect(r.transport, McpTransport.stdio);
      expect(r.portable, isFalse);
      expect(r.reason, contains('localhost'));
    });

    test('stdio referencing 127.0.0.1 in env is blocked', () {
      final r = classifyMcpEntry(<String, Object?>{
        'command': 'uvx',
        'args': <String>['mcp-server-fetch'],
        'env': <String, Object?>{'BASE_URL': 'http://127.0.0.1:9000'},
      });
      expect(r.portable, isFalse);
      expect(r.reason, isNotNull);
    });

    test('Windows host path (C:\\) command is blocked', () {
      final r = classifyMcpEntry(<String, Object?>{
        'command': r'C:\tools\mcp.exe',
      });
      expect(r.transport, McpTransport.stdio);
      expect(r.portable, isFalse);
      expect(r.reason, isNotNull);
    });

    test('Windows forward-slash host path (C:/) command is blocked', () {
      final r = classifyMcpEntry(<String, Object?>{
        'command': 'C:/tools/mcp.exe',
      });
      expect(r.portable, isFalse);
    });
  });

  group('classifyMcpEntry — denylist + conservative default', () {
    test('npx @playwright/mcp is blocked (local-only deps)', () {
      final r = classifyMcpEntry(<String, Object?>{
        'command': 'npx',
        'args': <String>['@playwright/mcp'],
      });
      expect(r.transport, McpTransport.stdio);
      expect(r.portable, isFalse);
      expect(r.reason, isNotNull);
    });

    test('marionette_mcp command is blocked', () {
      final r = classifyMcpEntry(<String, Object?>{
        'command': 'marionette_mcp',
      });
      expect(r.portable, isFalse);
    });

    test('dart run launcher is blocked', () {
      final r = classifyMcpEntry(<String, Object?>{
        'command': 'dart',
        'args': <String>['run', 'some_mcp'],
      });
      expect(r.portable, isFalse);
    });

    test('host-path arg with portable runner is still blocked', () {
      final r = classifyMcpEntry(<String, Object?>{
        'command': 'npx',
        'args': <String>['/Users/joe/local-server.js'],
      });
      expect(r.portable, isFalse);
    });

    test('unrecognised stdio command is conservatively blocked', () {
      final r = classifyMcpEntry(<String, Object?>{
        'command': 'some-random-binary',
        'args': <String>['--serve'],
      });
      expect(r.transport, McpTransport.stdio);
      expect(r.portable, isFalse);
      expect(r.reason, isNotNull);
    });
  });

  group('classifyMcpEntry — degenerate shapes', () {
    test('entry with neither url nor command is unknown + non-portable', () {
      final r = classifyMcpEntry(<String, Object?>{});
      expect(r.transport, McpTransport.unknown);
      expect(r.portable, isFalse);
      expect(r.reason, isNotNull);
    });

    test('empty url falls through to command handling', () {
      final r = classifyMcpEntry(<String, Object?>{
        'url': '   ',
        'command': 'uvx',
        'args': <String>['mcp-server-fetch'],
      });
      expect(r.transport, McpTransport.stdio);
      expect(r.portable, isTrue);
    });

    test('classification value equality holds', () {
      const a = McpClassification(
        transport: McpTransport.remote,
        portable: true,
      );
      const b = McpClassification(
        transport: McpTransport.remote,
        portable: true,
      );
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
    });
  });
}
