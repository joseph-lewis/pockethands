// Unit tests for the YAML form builder. PRD §4 specifies the exact
// shape of the emitted YAML, including edge cases (empty optionals
// omitted, special characters quoted, ${user_safe_id} emitted
// literally).

import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/mcp_community/widgets/yaml_form_builder.dart';

void main() {
  const builder = YamlFormBuilder();

  test('emits the minimal category-C YAML from §4', () {
    final yaml = builder.build(
      const CommunityMcpFormData(
        name: 'my-cool-mcp',
        image: 'ghcr.io/me/my-cool-mcp:0.1.0',
        port: 4500,
        description: 'A cool MCP that does X for Y users in their workflow.',
        category: 'C',
        resourceType: 'container_per_user',
        resourceTemplate: 'oh-mcp-my-cool-mcp-\${user_safe_id}',
      ),
    );
    // The example in the PRD — but quoted-as-needed since `:` triggers
    // quoting, and our builder picks single-quoted scalars.
    expect(yaml, contains('name: my-cool-mcp\n'));
    expect(yaml, contains("image: 'ghcr.io/me/my-cool-mcp:0.1.0'\n"));
    expect(yaml, contains('port: 4500\n'));
    expect(yaml, contains('isolation:\n'));
    expect(yaml, contains('  category: C\n'));
    expect(yaml, contains('  per_user_resource:\n'));
    expect(yaml, contains('    type: container_per_user\n'));
    expect(
      yaml,
      contains(r"    template: 'oh-mcp-my-cool-mcp-${user_safe_id}'"),
    );
  });

  test('omits empty env_passthrough, volumes, command, healthcheck', () {
    final yaml = builder.build(
      const CommunityMcpFormData(
        name: 'mini',
        image: 'ghcr.io/me/mini:1',
        port: 4501,
        description: 'mini desc',
        category: 'A',
        resourceType: 'vault_dir',
        resourceTemplate: 'vaults/\${user_safe_id}',
      ),
    );
    expect(yaml.contains('env_passthrough'), isFalse);
    expect(yaml.contains('volumes'), isFalse);
    expect(yaml.contains('command'), isFalse);
    expect(yaml.contains('healthcheck'), isFalse);
  });

  test('emits env_passthrough and volumes as YAML lists', () {
    final yaml = builder.build(
      const CommunityMcpFormData(
        name: 'list-mcp',
        image: 'ghcr.io/me/list:1',
        port: 4502,
        description: 'lists',
        category: 'B',
        resourceType: 'container_per_user_per_project',
        resourceTemplate:
            'oh-mcp-list-\${user_safe_id}-\${project_safe_id}',
        envPassthrough: ['MY_API_TOKEN', 'OTHER_VAR'],
        volumes: ['mydata:/data', 'mycache:/cache'],
      ),
    );
    expect(yaml, contains('env_passthrough:\n'));
    expect(yaml, contains('  - MY_API_TOKEN\n'));
    expect(yaml, contains('  - OTHER_VAR\n'));
    expect(yaml, contains('volumes:\n'));
    expect(yaml, contains("  - 'mydata:/data'\n"));
    expect(yaml, contains("  - 'mycache:/cache'\n"));
  });

  test('emits command and healthcheck blocks when supplied', () {
    final yaml = builder.build(
      CommunityMcpFormData(
        name: 'full-mcp',
        image: 'ghcr.io/me/full:1',
        port: 4503,
        description: 'full',
        category: 'C',
        resourceType: 'container_per_user',
        resourceTemplate: r'oh-mcp-full-${user_safe_id}',
        command: const ['/bin/server', '--port', '4503'],
        healthcheck: const HealthcheckSpec(
          test: ['CMD', 'curl', '-fsS', 'http://localhost:4503/health'],
          interval: '30s',
          timeout: '5s',
        ),
      ),
    );
    expect(yaml, contains('command:\n'));
    expect(yaml, contains('  - /bin/server\n'));
    expect(yaml, contains("  - '--port'\n")); // leading dash → quoted
    expect(yaml, contains("  - '4503'\n"));
    expect(yaml, contains('healthcheck:\n'));
    expect(yaml, contains('  test:\n'));
    expect(yaml, contains('    - CMD\n'));
    expect(yaml, contains('    - curl\n'));
    expect(yaml, contains("    - '-fsS'\n"));
    expect(
      yaml,
      contains("    - 'http://localhost:4503/health'\n"),
    );
    expect(yaml, contains("  interval: '30s'\n"));
    expect(yaml, contains("  timeout: '5s'\n"));
  });

  test('quotes strings containing YAML specials', () {
    final yaml = builder.build(
      const CommunityMcpFormData(
        name: 'special',
        image: 'tag:with:colons',
        port: 4504,
        description: "this # contains, all the bad chars: [yes]",
        category: 'C',
        resourceType: 'container_per_user',
        resourceTemplate: 'oh-special',
      ),
    );
    expect(yaml, contains("image: 'tag:with:colons'\n"));
    expect(
      yaml,
      contains(
        "description: 'this # contains, all the bad chars: [yes]'\n",
      ),
    );
  });

  test(r'emits ${user_safe_id} literally (no client-side substitution)', () {
    final yaml = builder.build(
      const CommunityMcpFormData(
        name: 'literal',
        image: 'ghcr.io/me/literal:1',
        port: 4505,
        description: 'literal',
        category: 'C',
        resourceType: 'container_per_user',
        resourceTemplate: r'oh-mcp-literal-${user_safe_id}',
      ),
    );
    expect(yaml, contains(r'${user_safe_id}'));
  });

  test('quotes empty strings and reserved bool/null lookalikes', () {
    final yaml = builder.build(
      const CommunityMcpFormData(
        name: 'edge',
        image: 'i:1',
        port: 4506,
        description: 'yes',
        category: 'C',
        resourceType: '',
        resourceTemplate: 'true',
      ),
    );
    // The empty resourceType should become '' (quoted empty).
    expect(yaml, contains("    type: ''\n"));
    // 'true' and 'yes' both need quoting so YAML doesn't parse as bool.
    expect(yaml, contains("    template: 'true'\n"));
    expect(yaml, contains("description: 'yes'\n"));
  });

  test('escapes embedded single quotes by doubling them', () {
    final yaml = builder.build(
      const CommunityMcpFormData(
        name: 'quoty',
        image: 'i:1',
        port: 4507,
        description: "what's up?",
        category: 'C',
        resourceType: 'container_per_user',
        resourceTemplate: 'oh-mcp-quoty',
      ),
    );
    expect(yaml, contains("description: 'what''s up?'\n"));
  });

  test('quotes numeric-looking strings so YAML does not coerce them to int',
      () {
    final yaml = builder.build(
      const CommunityMcpFormData(
        name: 'numeric',
        image: '1234',
        port: 4508,
        description: 'd',
        category: 'C',
        resourceType: 'container_per_user',
        resourceTemplate: '12345',
      ),
    );
    expect(yaml, contains("image: '1234'\n"));
    expect(yaml, contains("    template: '12345'\n"));
  });
}
