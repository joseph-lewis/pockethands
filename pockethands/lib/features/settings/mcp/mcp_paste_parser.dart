// Paste-JSON parser for the Add-MCP "Paste JSON" mode (PRD §4.1 Mode C) and the
// phone-side paste import (§7.2). One shared code path for both.
//
// Accepts BOTH of the JSON shapes a user is likely to copy-paste:
//
//   1. Cursor / Claude shape (identical across `~/.cursor/mcp.json` and the
//      `mcpServers` block of `~/.claude.json`):
//        { "mcpServers": { "<name>": { command|url, args, env, headers } } }
//
//   2. OpenHands native shape:
//        { "sse_servers":  [ "https://…" | {url, api_key, name?} … ],
//          "shttp_servers": [ "https://…" | {url, api_key, name?} … ],
//          "stdio_servers": [ {name, command, args, env} … ] }
//
// Each server is normalised into a plain entry map shaped exactly the way
// `classifyMcpEntry` (mcp_classify.dart) expects — `{url, headers}` for remote
// entries or `{command, args, env}` for stdio entries — so the caller can run
// every parsed entry straight through the §4.2 portability gate.
//
// The parser is total: malformed JSON, wrong top-level types, and unexpected
// nested shapes are reported via [McpPasteResult.error] / skipped, never thrown.
// (PRD §10.2 test: "rejects malformed JSON gracefully".)

import 'dart:convert';

/// One normalised MCP server parsed out of a pasted JSON blob.
class ParsedMcpEntry {
  const ParsedMcpEntry({required this.name, required this.entry});

  /// Best-effort server name. Taken from the source where available
  /// (`mcpServers` map key, or a `name` field), otherwise synthesised so two
  /// entries never silently collide.
  final String name;

  /// The normalised server map, shaped for [classifyMcpEntry]:
  /// remote → `{'url': ..., 'headers': {...}}`,
  /// stdio  → `{'command': ..., 'args': [...], 'env': {...}}`.
  final Map<String, Object?> entry;

  @override
  String toString() => 'ParsedMcpEntry(name: $name, entry: $entry)';

  @override
  bool operator ==(Object other) =>
      other is ParsedMcpEntry &&
      other.name == name &&
      _mapEquals(other.entry, entry);

  @override
  int get hashCode => Object.hash(name, entry.length);
}

/// Outcome of [parseMcpPasteJson]. Either [ok] with [entries] populated, or a
/// non-null [error] describing why the paste could not be read. The two are
/// mutually exclusive: when [error] is set, [entries] is empty.
class McpPasteResult {
  const McpPasteResult._({required this.entries, this.error});

  /// Successful parse carrying the normalised entries (possibly empty if the
  /// JSON was well-formed but contained no servers).
  const McpPasteResult.success(List<ParsedMcpEntry> entries)
      : this._(entries: entries);

  /// Failed parse: malformed JSON or an unrecognised / wrong-typed top level.
  const McpPasteResult.failure(String error)
      : this._(entries: const <ParsedMcpEntry>[], error: error);

  /// Normalised entries, in source order (Cursor map iteration order, then
  /// OpenHands sse → shttp → stdio).
  final List<ParsedMcpEntry> entries;

  /// Human-readable reason the paste could not be parsed; `null` on success.
  final String? error;

  /// `true` when parsing succeeded (even if [entries] is empty).
  bool get ok => error == null;
}

/// Parse a pasted JSON string into normalised MCP entries (PRD §4.1 Mode C).
///
/// Never throws. Returns [McpPasteResult.failure] for blank input, malformed
/// JSON, or a top-level value that is neither shape; otherwise
/// [McpPasteResult.success] with the normalised entries.
McpPasteResult parseMcpPasteJson(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) {
    return const McpPasteResult.failure('Paste is empty — nothing to import.');
  }

  final Object? decoded;
  try {
    decoded = jsonDecode(trimmed);
  } on FormatException catch (e) {
    return McpPasteResult.failure(
      'That does not look like valid JSON (${e.message}). Paste the full '
      'contents of your mcp.json / .claude.json MCP block.',
    );
  }

  if (decoded is! Map) {
    return const McpPasteResult.failure(
      'Expected a JSON object with an "mcpServers" or "*_servers" key, but '
      'got a different JSON value.',
    );
  }

  final data = _asStringKeyedMap(decoded);
  return parseMcpConfigMap(data);
}

/// Normalise an already-decoded JSON map into MCP entries. Exposed separately
/// so callers that already hold a decoded map (e.g. a settings round-trip) can
/// reuse the normalisation without re-encoding to a string. Never throws.
McpPasteResult parseMcpConfigMap(Map<String, Object?> data) {
  // --- Cursor / Claude shape: { "mcpServers": { "<name>": {...} } } -------
  final mcpServers = data['mcpServers'];
  if (mcpServers != null) {
    if (mcpServers is! Map) {
      return const McpPasteResult.failure(
        '"mcpServers" must be a JSON object mapping each server name to its '
        'config.',
      );
    }
    final entries = <ParsedMcpEntry>[];
    mcpServers.forEach((key, value) {
      if (value is Map) {
        entries.add(ParsedMcpEntry(
          name: '$key',
          entry: _normaliseServer(_asStringKeyedMap(value)),
        ));
      }
    });
    return McpPasteResult.success(entries);
  }

  // --- OpenHands native shape: { "sse_servers": [...], ... } --------------
  const remoteKeys = <String>['sse_servers', 'shttp_servers'];
  const stdioKey = 'stdio_servers';
  final hasNativeKey =
      data.containsKey(stdioKey) || remoteKeys.any(data.containsKey);
  if (hasNativeKey) {
    final entries = <ParsedMcpEntry>[];
    for (final key in remoteKeys) {
      final list = data[key];
      if (list is List) {
        _appendRemoteServers(list, key, entries);
      }
    }
    final stdioList = data[stdioKey];
    if (stdioList is List) {
      _appendStdioServers(stdioList, entries);
    }
    return McpPasteResult.success(entries);
  }

  return const McpPasteResult.failure(
    'No "mcpServers" (Cursor/Claude) or "sse_servers"/"shttp_servers"/'
    '"stdio_servers" (OpenHands) key found — this JSON is not an MCP config.',
  );
}

/// Normalise a single Cursor/Claude `mcpServers` value into a classifier entry.
/// A `url` makes it remote; otherwise it is treated as stdio. Unknown extra
/// keys are dropped so the entry matches exactly what [classifyMcpEntry] reads.
Map<String, Object?> _normaliseServer(Map<String, Object?> server) {
  final url = server['url'];
  if (url is String && url.trim().isNotEmpty) {
    final out = <String, Object?>{'url': url};
    final headers = server['headers'];
    if (headers is Map) out['headers'] = _asStringKeyedMap(headers);
    return out;
  }
  return <String, Object?>{
    'command': server['command'] ?? '',
    'args': server['args'] is List ? server['args'] : const <Object?>[],
    'env': server['env'] is Map
        ? _asStringKeyedMap(server['env'] as Map)
        : const <String, Object?>{},
  };
}

/// Append OpenHands `sse_servers` / `shttp_servers` items as remote entries.
/// Each item is either a bare URL string or an object `{url, api_key, name?}`.
void _appendRemoteServers(
  List<Object?> list,
  String sourceKey,
  List<ParsedMcpEntry> out,
) {
  final prefix = sourceKey == 'sse_servers' ? 'sse' : 'shttp';
  for (var i = 0; i < list.length; i++) {
    final item = list[i];
    String? url;
    String? apiKey;
    String? name;
    if (item is String) {
      url = item;
    } else if (item is Map) {
      final m = _asStringKeyedMap(item);
      if (m['url'] is String) url = m['url'] as String;
      if (m['api_key'] is String) apiKey = m['api_key'] as String;
      if (m['name'] is String) name = m['name'] as String;
    } else {
      continue;
    }
    if (url == null || url.trim().isEmpty) continue;
    final entry = <String, Object?>{'url': url};
    if (apiKey != null && apiKey.isNotEmpty) {
      entry['headers'] = <String, Object?>{'Authorization': 'Bearer $apiKey'};
    }
    out.add(ParsedMcpEntry(
      name: name ?? _nameFromUrl(url) ?? '$prefix-${i + 1}',
      entry: entry,
    ));
  }
}

/// Append OpenHands `stdio_servers` items as stdio entries.
/// Each item is an object `{name, command, args, env}`.
void _appendStdioServers(List<Object?> list, List<ParsedMcpEntry> out) {
  for (var i = 0; i < list.length; i++) {
    final item = list[i];
    if (item is! Map) continue;
    final m = _asStringKeyedMap(item);
    final name = m['name'] is String && (m['name'] as String).isNotEmpty
        ? m['name'] as String
        : 'stdio-${i + 1}';
    out.add(ParsedMcpEntry(
      name: name,
      entry: <String, Object?>{
        'command': m['command'] ?? '',
        'args': m['args'] is List ? m['args'] : const <Object?>[],
        'env': m['env'] is Map
            ? _asStringKeyedMap(m['env'] as Map)
            : const <String, Object?>{},
      },
    ));
  }
}

/// Derive a short name from a URL host, e.g. `https://mcp.example.com/x`
/// → `mcp.example.com`. Returns `null` if no host can be read.
String? _nameFromUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri != null && uri.host.isNotEmpty) return uri.host;
  return null;
}

/// Coerce a decoded JSON `Map` (whose keys are `Object?`) into a
/// `Map<String, Object?>` with stringified keys, so downstream code never
/// trips over `Map<dynamic, dynamic>`.
Map<String, Object?> _asStringKeyedMap(Map<Object?, Object?> m) {
  final out = <String, Object?>{};
  m.forEach((k, v) => out['$k'] = v);
  return out;
}

bool _mapEquals(Map<String, Object?> a, Map<String, Object?> b) {
  if (a.length != b.length) return false;
  for (final key in a.keys) {
    if (!b.containsKey(key) || b[key].toString() != a[key].toString()) {
      return false;
    }
  }
  return true;
}
