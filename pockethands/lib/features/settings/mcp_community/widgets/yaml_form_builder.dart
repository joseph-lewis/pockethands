// Builds the YAML body that gets POSTed to
// `/api/users/me/mcp-community/submissions` from a structured form
// state. Hand-rolled emitter — output is trivial (strings + nested
// maps + lists) and avoids adding a `yaml` package dep just for
// this. See PRD §4 for the contract.

import 'package:flutter/foundation.dart';

@immutable
class HealthcheckSpec {
  const HealthcheckSpec({
    required this.test,
    required this.interval,
    required this.timeout,
  });

  /// List form, e.g. `['CMD', 'curl', '-fsS', 'http://localhost:4500/health']`.
  final List<String> test;

  /// Docker duration string, e.g. `30s`, `1m`.
  final String interval;
  final String timeout;
}

@immutable
class CommunityMcpFormData {
  const CommunityMcpFormData({
    required this.name,
    required this.image,
    required this.port,
    required this.description,
    required this.category,
    required this.resourceType,
    required this.resourceTemplate,
    this.envPassthrough = const <String>[],
    this.volumes = const <String>[],
    this.command,
    this.healthcheck,
  });

  final String name;
  final String image;
  final int port;
  final String description;

  /// 'A' | 'B' | 'C'. Category D is server-blocked for community.
  final String category;
  final String resourceType;
  final String resourceTemplate;
  final List<String> envPassthrough;
  final List<String> volumes;

  /// One argv entry per element. Null/empty means omit the key.
  final List<String>? command;

  final HealthcheckSpec? healthcheck;
}

class YamlFormBuilder {
  const YamlFormBuilder();

  /// Serialise a [CommunityMcpFormData] into a YAML string the
  /// server's `POST .../submissions` will accept.
  String build(CommunityMcpFormData data) {
    final b = StringBuffer();
    b.writeln('name: ${_scalar(data.name)}');
    b.writeln('image: ${_scalar(data.image)}');
    b.writeln('port: ${data.port}');
    b.writeln('description: ${_scalar(data.description)}');
    b.writeln('isolation:');
    b.writeln('  category: ${_scalar(data.category)}');
    b.writeln('  per_user_resource:');
    b.writeln('    type: ${_scalar(data.resourceType)}');
    b.writeln('    template: ${_scalar(data.resourceTemplate)}');
    if (data.envPassthrough.isNotEmpty) {
      b.writeln('env_passthrough:');
      for (final v in data.envPassthrough) {
        b.writeln('  - ${_scalar(v)}');
      }
    }
    if (data.volumes.isNotEmpty) {
      b.writeln('volumes:');
      for (final v in data.volumes) {
        b.writeln('  - ${_scalar(v)}');
      }
    }
    final cmd = data.command;
    if (cmd != null && cmd.isNotEmpty) {
      b.writeln('command:');
      for (final c in cmd) {
        b.writeln('  - ${_scalar(c)}');
      }
    }
    final hc = data.healthcheck;
    if (hc != null && hc.test.isNotEmpty) {
      b.writeln('healthcheck:');
      b.writeln('  test:');
      for (final t in hc.test) {
        b.writeln('    - ${_scalar(t)}');
      }
      b.writeln('  interval: ${_scalar(hc.interval)}');
      b.writeln('  timeout: ${_scalar(hc.timeout)}');
    }
    return b.toString();
  }

  /// Quote a string scalar when YAML requires it. We err on the side
  /// of quoting — single-quoted form, with embedded `'` doubled per
  /// the YAML 1.2 spec. Leaves `${user_safe_id}` etc. intact since
  /// it's emitted literally (PRD §4 edge cases).
  static String _scalar(String value) {
    if (value.isEmpty) return "''";
    if (_needsQuoting(value)) {
      return "'${value.replaceAll("'", "''")}'";
    }
    return value;
  }

  static bool _needsQuoting(String value) {
    if (value.trim() != value) return true;
    // Leading `-` collides with YAML's list-item indicator; quote to
    // disambiguate flag-style argv entries (e.g. `--port`, `-fsS`).
    if (value.startsWith('-')) return true;
    // Strings beginning with a digit (e.g. Docker durations like `30s`
    // or numeric-prefixed tokens) are quoted defensively so YAML
    // parsers can't coerce them to numbers or timestamps.
    final firstCode = value.codeUnitAt(0);
    if (firstCode >= 0x30 && firstCode <= 0x39) return true;
    const specials = [
      ':',
      '#',
      '&',
      '*',
      '!',
      '|',
      '>',
      "'",
      '"',
      '%',
      '@',
      '`',
      ',',
      '[',
      ']',
      '{',
      '}',
    ];
    for (final ch in specials) {
      if (value.contains(ch)) return true;
    }
    // Bare-bool / null lookalikes need quoting too.
    final lower = value.toLowerCase();
    if (const ['yes', 'no', 'true', 'false', 'null', '~'].contains(lower)) {
      return true;
    }
    // Numeric-looking strings need quoting (otherwise YAML parses as int).
    if (double.tryParse(value) != null) return true;
    return false;
  }
}
