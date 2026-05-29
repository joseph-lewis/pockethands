// "Request a global MCP" form — PRD §6.1 (tracker T14).
//
// A user lands here to ask the admin to add a tool that isn't in the catalog.
// Two entry points, per §6.1:
//   1. the §4.2 non-portable block dialog's "Request this MCP" CTA, which hands
//      over a [McpRequestPrefill] (the rejected entry's name, transport, and
//      raw JSON) so the form opens already populated; and
//   2. the "Don't see what you need? Request an MCP" button on the Recommended
//      MCPs screen (`global_mcps_screen.dart`), which opens an empty form.
//
// Fields (PRD §6.1 — "keep it light"):
//   - MCP name / tool        (required)
//   - Where it lives / install (required, free text)
//   - Transport              (optional radio: remote / stdio / unknown)
//   - Why you want it        (optional free text)
// The requesting `user_safe_id`, timestamp, and `raw_entry_json` (when opened
// from the block dialog) are captured server-side / from the prefill, not typed.
//
// On submit, the form POSTs to the T11 endpoint via [McpRequestService]; on
// success it pops back with a confirmation snackbar. Per-user isolation: the
// service rides the active account's JWT, so the row is created only under the
// caller's identity (AGENTS.md rule #3 / PRD §8).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/server/server_config.dart';
import 'mcp_block_dialog.dart';
import 'mcp_request_service.dart';

/// "Request a global MCP" form (PRD §6.1 / tracker T14).
class McpRequestFormScreen extends ConsumerStatefulWidget {
  const McpRequestFormScreen({super.key, this.prefill});

  /// Optional pre-fill handed over by the §4.2 block dialog's "Request this
  /// MCP" CTA. `null` when the form is opened cold from the Recommended MCPs
  /// screen's "Request an MCP" button.
  final McpRequestPrefill? prefill;

  /// Route path — registered in `app.dart`. The prefill is passed via the
  /// route's `extra` so the same path serves both entry points.
  static const String routePath = '/settings/mcp/request';
  static const String routeName = 'mcp-request';

  @override
  ConsumerState<McpRequestFormScreen> createState() =>
      _McpRequestFormScreenState();
}

class _McpRequestFormScreenState extends ConsumerState<McpRequestFormScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _source;
  late final TextEditingController _reason;

  /// The optional transport radio: `remote` / `stdio` / `unknown`. `null` =
  /// "not specified" (the field is genuinely optional per §6.1), distinct from
  /// the prefill's `unknown` which is an actual selection.
  String? _transportHint;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    final p = widget.prefill;
    _name = TextEditingController(text: p?.mcpName ?? '');
    _source = TextEditingController();
    // The classifier reason is a useful seed for "why you want it" when the
    // form arrives pre-filled from the block dialog.
    _reason = TextEditingController(text: p?.reason ?? '');
    final hint = p?.transportHint;
    if (hint == 'remote' || hint == 'stdio' || hint == 'unknown') {
      _transportHint = hint;
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _source.dispose();
    _reason.dispose();
    super.dispose();
  }

  Future<void> _onSubmit() async {
    final form = _formKey.currentState;
    if (form == null || !form.validate()) return;

    setState(() => _submitting = true);
    final service = ref.read(mcpRequestServiceProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final r = await service.submitRequest(
      baseUrl: baseUrl,
      mcpName: _name.text.trim(),
      sourceInfo: _source.text.trim(),
      transportHint: _transportHint,
      reason: _reason.text.trim(),
      rawEntryJson: widget.prefill?.rawEntryJson,
    );
    if (!mounted) return;
    setState(() => _submitting = false);
    final messenger = ScaffoldMessenger.of(context);
    switch (r) {
      case SubmitMcpRequestOk():
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              'Thanks — your request for "${_name.text.trim()}" was sent.',
            ),
          ),
        );
        Navigator.of(context).maybePop();
      case SubmitMcpRequestRateLimited(:final message):
        messenger.showSnackBar(SnackBar(content: Text(message)));
      case SubmitMcpRequestUnauthorized():
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Your session expired. Please sign in again.'),
          ),
        );
      case SubmitMcpRequestError(:final message):
        messenger.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Request a global MCP')),
      body: SafeArea(
        child: Form(
          key: _formKey,
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                "Tell us about a tool you'd like added for everyone. We'll "
                'review requests and add the ones that fit into the catalog.',
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
              const SizedBox(height: 16),
              TextFormField(
                key: const ValueKey('mcp-request-name'),
                controller: _name,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'MCP name / tool',
                  hintText: 'e.g. Linear, Figma, Stripe',
                  border: OutlineInputBorder(),
                ),
                validator: (v) => (v == null || v.trim().isEmpty)
                    ? 'Enter the name of the tool'
                    : null,
              ),
              const SizedBox(height: 16),
              TextFormField(
                key: const ValueKey('mcp-request-source'),
                controller: _source,
                minLines: 2,
                maxLines: 4,
                textInputAction: TextInputAction.newline,
                keyboardType: TextInputType.multiline,
                decoration: const InputDecoration(
                  labelText: 'Where it lives / how to install',
                  hintText:
                      'npm package, repo URL, docs URL, or "my own server '
                      'at https://…"',
                  border: OutlineInputBorder(),
                  alignLabelWithHint: true,
                ),
                validator: (v) => (v == null || v.trim().isEmpty)
                    ? 'Tell us where to find it'
                    : null,
              ),
              const SizedBox(height: 16),
              Text('Transport (optional)', style: theme.textTheme.labelLarge),
              for (final option in const [
                ('remote', 'Remote URL'),
                ('stdio', 'stdio command'),
                ('unknown', 'Not sure'),
              ])
                // RadioListTile.groupValue / onChanged are deprecated in
                // Flutter 3.41+ in favour of a `RadioGroup` ancestor, but the
                // migration is non-trivial on this SDK and the APIs still work
                // — suppress the info-level warnings, matching
                // `server_settings_screen.dart`.
                // ignore: deprecated_member_use
                RadioListTile<String>(
                  key: ValueKey('mcp-request-transport-${option.$1}'),
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: option.$1,
                  // ignore: deprecated_member_use
                  groupValue: _transportHint,
                  title: Text(option.$2),
                  // ignore: deprecated_member_use
                  onChanged: _submitting
                      ? null
                      : (v) => setState(() => _transportHint = v),
                ),
              const SizedBox(height: 16),
              TextFormField(
                key: const ValueKey('mcp-request-reason'),
                controller: _reason,
                minLines: 2,
                maxLines: 4,
                textInputAction: TextInputAction.newline,
                keyboardType: TextInputType.multiline,
                decoration: const InputDecoration(
                  labelText: 'Why you want it (optional)',
                  border: OutlineInputBorder(),
                  alignLabelWithHint: true,
                ),
              ),
              const SizedBox(height: 24),
              FilledButton.icon(
                key: const ValueKey('mcp-request-submit'),
                onPressed: _submitting ? null : _onSubmit,
                icon: _submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.send_outlined),
                label: const Text('Send request'),
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }
}
