// Shared pure portability classifier for MCP server entries — PRD §4.2
// ("Portability validator — the 'block non-portable' gate", D2).
//
// This is the Flutter/Dart mirror of the server-side
// `agent_config_import.core._is_non_portable_mcp` (T3 extends that to match).
// It is intentionally a stand-alone *pure* function with no Flutter/Riverpod
// imports so it can be reused by:
//   - the Add-MCP transport picker (Mode B stdio + Mode C Paste JSON, §4.1),
//   - the phone-side paste import (§7.2),
//   - any future caller that needs the same decision.
//
// The rule (PRD §4.2):
//   * A `url`-based remote entry (SSE / SHTTP) is PORTABLE — it runs as a URL
//     the sandbox reaches over the network; self-hosted isolation is the
//     user's responsibility (§4.3). Non-portability is scoped to stdio only.
//   * A stdio entry is NON-PORTABLE when ANY of:
//       - `command` is an absolute host path (/Users/, /home/, C:\, C:/),
//       - `command`/`args`/`env` reference a local FS path or
//         localhost / 127.0.0.1,
//       - `command` is a known local-only launcher with no in-sandbox binary
//         (heuristic denylist: marionette, @playwright/mcp, dart/flutter, and
//         bare interpreters like node/python that run a local script).
//   * A stdio entry is PORTABLE only when its command is a recognised
//     self-contained package runner (e.g. `uvx mcp-server-fetch`) with no
//     host-path/localhost refs.
//   * CONSERVATIVE DEFAULT: when we cannot positively recognise a stdio entry
//     as a self-contained runner, treat it as NON-PORTABLE and steer the user
//     to the catalog / request flow (§4.2 last paragraph).

/// Transport detected for an MCP entry. The SHTTP/SSE distinction (PRD §4.1
/// Mode A sub-toggle) is irrelevant to portability, so both collapse to
/// [remote] here; the parser/UI layers keep the finer detail.
enum McpTransport { remote, stdio, unknown }

/// Result of [classifyMcpEntry]. Immutable value object.
class McpClassification {
  const McpClassification({
    required this.transport,
    required this.portable,
    this.reason,
  });

  /// Detected transport for the entry.
  final McpTransport transport;

  /// `true` when the entry can run isolated-per-user on the server as-is.
  final bool portable;

  /// Human-readable reason a non-portable entry was blocked, suitable for the
  /// §4.2 block dialog. `null` when [portable] is `true`.
  final String? reason;

  @override
  String toString() =>
      'McpClassification(transport: $transport, portable: $portable, '
      'reason: $reason)';

  @override
  bool operator ==(Object other) =>
      other is McpClassification &&
      other.transport == transport &&
      other.portable == portable &&
      other.reason == reason;

  @override
  int get hashCode => Object.hash(transport, portable, reason);
}

/// Self-contained package runners whose command downloads + runs a package in
/// the sandbox with no pre-installed host dependency. Conservative allowlist —
/// anything not here is treated as non-portable (§4.2).
const Set<String> _selfContainedRunners = <String>{
  'uvx',
  'npx',
  'bunx',
  'pipx',
};

/// Bare interpreters / launchers that run a LOCAL script or a tool whose
/// system dependencies are not present in the user's sandbox container. These
/// are non-portable even though they aren't host paths themselves.
const Set<String> _localOnlyCommands = <String>{
  'node',
  'python',
  'python3',
  'deno',
  'ruby',
  'go',
  'dart',
  'flutter',
  'marionette_mcp',
};

/// Substrings that, anywhere in command/args, flag a known local-only tool
/// whose deps are absent in the sandbox (PRD §4.2 heuristic denylist).
const List<String> _localOnlyPackagePatterns = <String>[
  '@playwright/mcp',
  'marionette',
];

bool _looksLikeHostPath(String s) {
  return s.startsWith('/Users/') ||
      s.startsWith('/home/') ||
      s.startsWith(r'C:\') ||
      s.startsWith('C:/');
}

bool _looksLikeLocalNetworkRef(String s) {
  final lower = s.toLowerCase();
  return lower.contains('localhost') || lower.contains('127.0.0.1');
}

/// Last path segment of [command], tolerant of both `/` and `\` separators,
/// lower-cased for matching against the allow/deny sets.
String _commandBasename(String command) {
  var base = command;
  final fwd = base.lastIndexOf('/');
  if (fwd >= 0) base = base.substring(fwd + 1);
  final back = base.lastIndexOf(r'\');
  if (back >= 0) base = base.substring(back + 1);
  return base.toLowerCase();
}

/// Classify a single normalised MCP entry for portability (PRD §4.2).
///
/// [entry] is one server map, e.g. `{'url': 'https://...', 'headers': {...}}`
/// (remote) or `{'command': 'uvx', 'args': [...], 'env': {...}}` (stdio).
/// The function is total and never throws — a shape it can't read becomes a
/// non-portable [McpTransport.unknown] result rather than an exception.
McpClassification classifyMcpEntry(Map<String, Object?> entry) {
  // --- Remote (url-based) → always portable (§4.2 / §4.3). --------------
  final url = entry['url'];
  if (url is String && url.trim().isNotEmpty) {
    return const McpClassification(
      transport: McpTransport.remote,
      portable: true,
    );
  }

  // --- stdio path -------------------------------------------------------
  final command = entry['command'];
  if (command is! String || command.trim().isEmpty) {
    return const McpClassification(
      transport: McpTransport.unknown,
      portable: false,
      reason: 'Entry has neither a URL nor a command, so its transport '
          'could not be determined.',
    );
  }
  final cmd = command.trim();

  // Gather every string we might inspect for host-path / localhost refs.
  final args = <String>[];
  final rawArgs = entry['args'];
  if (rawArgs is List) {
    for (final a in rawArgs) {
      if (a is String) args.add(a);
    }
  }
  final envValues = <String>[];
  final rawEnv = entry['env'];
  if (rawEnv is Map) {
    for (final v in rawEnv.values) {
      if (v is String) envValues.add(v);
    }
  }

  // (1) command is an absolute host path.
  if (_looksLikeHostPath(cmd)) {
    return McpClassification(
      transport: McpTransport.stdio,
      portable: false,
      reason: 'The command is an absolute path on your own machine '
          '("${cmd.length > 60 ? '${cmd.substring(0, 60)}…' : cmd}"), '
          'which does not exist in the server sandbox.',
    );
  }

  // (2) host-path / localhost references anywhere in command / args / env.
  for (final s in <String>[cmd, ...args, ...envValues]) {
    if (_looksLikeHostPath(s)) {
      return const McpClassification(
        transport: McpTransport.stdio,
        portable: false,
        reason: 'This entry references a path on your own machine, which '
            'does not exist in the server sandbox.',
      );
    }
    if (_looksLikeLocalNetworkRef(s)) {
      return const McpClassification(
        transport: McpTransport.stdio,
        portable: false,
        reason: 'This entry points at localhost / 127.0.0.1, which on the '
            'server refers to the sandbox, not your machine.',
      );
    }
  }

  // (3) known local-only launcher / package.
  final base = _commandBasename(cmd);
  if (_localOnlyCommands.contains(base)) {
    return McpClassification(
      transport: McpTransport.stdio,
      portable: false,
      reason: '"$base" runs a local tool whose dependencies are not '
          'installed in the server sandbox.',
    );
  }
  for (final s in <String>[cmd, ...args]) {
    final lower = s.toLowerCase();
    for (final pat in _localOnlyPackagePatterns) {
      if (lower.contains(pat)) {
        return McpClassification(
          transport: McpTransport.stdio,
          portable: false,
          reason: 'This looks like a tool that runs on your own machine '
              '("$pat"); a server-side version may be available under '
              'Recommended MCPs.',
        );
      }
    }
  }

  // (4) recognised self-contained package runner → portable.
  if (_selfContainedRunners.contains(base)) {
    return const McpClassification(
      transport: McpTransport.stdio,
      portable: true,
    );
  }

  // (5) conservative default — unrecognised stdio command is non-portable.
  return const McpClassification(
    transport: McpTransport.stdio,
    portable: false,
    reason: 'This stdio command is not a recognised self-contained package '
        'runner, so it may not work in the server sandbox. Request it and '
        "we'll look at adding a server-side version.",
  );
}
