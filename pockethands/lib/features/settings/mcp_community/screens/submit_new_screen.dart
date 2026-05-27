// "Submit New" tab — form that builds a CommunityMcpFormData,
// renders a live YAML preview, and POSTs to the server. This
// skeleton establishes the route + scaffold; subsequent iters
// add the field-by-field form per PRD §3.4.
//
// Navigation (POCKETHANDS_NAV_OVERHAUL T-NV-S2): this is a tab BODY hosted
// inside `McpCommunityScreen`, which owns the `Scaffold` + `AppBar` and the
// platform back arrow. The shell is reached via `pushNamed` (from the MCP
// Catalog screen), so its AppBar renders the back button automatically via
// the default `automaticallyImplyLeading`. Do NOT add an `AppBar` here — a
// nested AppBar inside the shell's `TabBarView` would double-stack and break
// the layout. Back navigation for this surface is locked in by
// `test/.../mcp_community/screens/submit_new_screen_test.dart`.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets/yaml_form_builder.dart';
import '../widgets/yaml_preview.dart';

class SubmitNewScreen extends ConsumerStatefulWidget {
  const SubmitNewScreen({super.key});

  static const String routePath = '/settings/mcp-community/submit';
  static const String routeName = 'mcp-community-submit';

  @override
  ConsumerState<SubmitNewScreen> createState() => _SubmitNewScreenState();
}

class _SubmitNewScreenState extends ConsumerState<SubmitNewScreen> {
  static const _placeholder = CommunityMcpFormData(
    name: 'my-cool-mcp',
    image: 'ghcr.io/me/my-cool-mcp:0.1.0',
    port: 4500,
    description: 'A cool MCP that does X for Y users in their workflow.',
    category: 'C',
    resourceType: 'container_per_user',
    resourceTemplate: r'oh-mcp-my-cool-mcp-${user_safe_id}',
  );

  late final YamlFormBuilder _builder;

  @override
  void initState() {
    super.initState();
    _builder = const YamlFormBuilder();
  }

  @override
  Widget build(BuildContext context) {
    final yaml = _builder.build(_placeholder);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          'Submit a community MCP',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        Text(
          'The form will be wired up in a subsequent iteration. Below '
          'is a preview of the YAML body the server expects.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 16),
        YamlPreview(yaml: yaml),
      ],
    );
  }
}
