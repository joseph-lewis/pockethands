// "Submit New" tab — a real Form that collects the fields a community
// MCP submission needs (name / description / image / port / category),
// holds them in StatefulWidget state, assembles a [CommunityMcpFormData]
// from that state, and renders a YAML preview of the submission body the
// server expects.
//
// Scope note (PRD §5): T-MP-10 builds the form skeleton + state. Per-field
// validation is T-MP-11; live preview re-render on every keystroke is
// T-MP-12; the Submit button + service wiring is T-MP-13..T-MP-15. This
// iteration deliberately stops at "form fields backed by state + a derived
// preview" so those follow-up tasks have a clean seam to build on.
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
  final _formKey = GlobalKey<FormState>();
  final _builder = const YamlFormBuilder();

  final _nameController = TextEditingController();
  final _descriptionController = TextEditingController();
  final _imageController = TextEditingController();
  final _portController = TextEditingController();

  /// 'A' | 'B' | 'C' | 'D'. Defaults to 'C' — the cat-C "one container per
  /// opt-in user" shape that's the recommended default for new MCPs
  /// (see `pockethands/mcp-catalog/SCHEMA.md`).
  String _category = 'C';

  @override
  void dispose() {
    _nameController.dispose();
    _descriptionController.dispose();
    _imageController.dispose();
    _portController.dispose();
    super.dispose();
  }

  /// Assemble the current form state into the dataclass the YAML builder +
  /// (in a later task) the submit call consume. Derives the per-user resource
  /// `type`/`template` from the chosen category + name so the skeleton form
  /// only has to surface the five user-editable fields.
  CommunityMcpFormData get _formData {
    final name = _nameController.text.trim();
    return CommunityMcpFormData(
      name: name,
      image: _imageController.text.trim(),
      port: int.tryParse(_portController.text.trim()) ?? 0,
      description: _descriptionController.text.trim(),
      category: _category,
      resourceType: _resourceTypeForCategory(_category),
      resourceTemplate:
          'oh-mcp-${name.isEmpty ? 'my-mcp' : name}-\${user_safe_id}',
    );
  }

  /// Map an isolation category to a sensible default `per_user_resource.type`.
  /// Categories A/B are legacy; C (container per user) is the default.
  static String _resourceTypeForCategory(String category) {
    switch (category) {
      case 'A':
        return 'shared_container_per_user_dir';
      case 'B':
        return 'container_per_user_per_project';
      case 'D':
        return 'reserved';
      case 'C':
      default:
        return 'container_per_user';
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Form(
      key: _formKey,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Submit a community MCP',
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          Text(
            'Describe the MCP you want to add. A preview of the YAML body the '
            'server expects is shown below.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _nameController,
            decoration: const InputDecoration(
              labelText: 'Name',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _descriptionController,
            minLines: 2,
            maxLines: 3,
            decoration: const InputDecoration(
              labelText: 'Description',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _imageController,
            decoration: const InputDecoration(
              labelText: 'Image',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _portController,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Port',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: _category,
            decoration: const InputDecoration(
              labelText: 'Category',
              border: OutlineInputBorder(),
            ),
            items: const [
              DropdownMenuItem(value: 'A', child: Text('A')),
              DropdownMenuItem(value: 'B', child: Text('B')),
              DropdownMenuItem(value: 'C', child: Text('C')),
              DropdownMenuItem(value: 'D', child: Text('D')),
            ],
            onChanged: (value) {
              if (value == null) return;
              setState(() => _category = value);
            },
          ),
          const SizedBox(height: 16),
          Text(
            'YAML preview',
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 8),
          YamlPreview(yaml: _builder.build(_formData)),
        ],
      ),
    );
  }
}
