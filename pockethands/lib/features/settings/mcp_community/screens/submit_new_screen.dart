// "Submit New" tab — a real Form that collects the fields a community
// MCP submission needs (name / description / image / port / category),
// holds them in StatefulWidget state, assembles a [CommunityMcpFormData]
// from that state, and renders a YAML preview of the submission body the
// server expects.
//
// Scope note (PRD §5): T-MP-10 builds the form skeleton + state. T-MP-11
// (this iteration) adds the per-field validators (name regex / description
// length / image ref / port range) + category help text. Live preview
// re-render on every keystroke is T-MP-12; the Submit button + service
// wiring is T-MP-13..T-MP-15. Validation runs via
// `AutovalidateMode.onUserInteraction` so inline errors appear as the user
// edits; the actual `_formKey.currentState!.validate()` call on submit is
// wired in T-MP-13.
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
import 'package:go_router/go_router.dart';

import '../../../../app.dart' show kSignInRoute;
import '../../../../core/server/server_config.dart';
import '../mcp_community_screen.dart';
import '../mcp_community_service.dart';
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

  /// True while a `create(...)` POST is in flight (T-MP-13). Disables the
  /// Submit button and swaps its label for a spinner so the user can't
  /// double-submit.
  bool _isSubmitting = false;

  /// The exact name value the server last rejected with a 409 conflict
  /// (T-MP-14). While this equals the current name field text, the name
  /// validator surfaces an inline "already exists" error; editing the name to
  /// anything else clears the error automatically (the validator compares
  /// against this stored value, so no listener juggling is needed).
  String? _conflictingName;

  @override
  void initState() {
    super.initState();
    // T-MP-12 — live YAML preview. Each keystroke in a text field has to
    // rebuild so `YamlPreview(yaml: _builder.build(_formData))` re-renders.
    // TextFormField updates its controller but does NOT call setState on this
    // State, so without these listeners the preview would only refresh when
    // the category dropdown changes. (The dropdown's onChanged already calls
    // setState.) Listeners are cleared when the controllers are disposed.
    for (final controller in _textControllers) {
      controller.addListener(_onFieldChanged);
    }
  }

  /// The four text-entry controllers, in form order. Used to attach the
  /// live-preview listener and to dispose them together.
  List<TextEditingController> get _textControllers => [
    _nameController,
    _descriptionController,
    _imageController,
    _portController,
  ];

  /// Rebuilds so the YAML preview reflects the latest field values.
  void _onFieldChanged() {
    if (mounted) setState(() {});
  }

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

  // ---- Field validators (T-MP-11) -----------------------------------------

  /// Catalog name rule — mirrors the server `catalog_schema.py` `_NAME_RE`
  /// shape: a leading lowercase letter then 1–30 more lowercase / digit /
  /// hyphen chars (2–31 total). PRD §5 T-MP-11 fixes the exact pattern.
  static final RegExp _nameRe = RegExp(r'^[a-z][a-z0-9-]{1,30}$');

  /// Docker image ref with an explicit tag (`registry/name:tag`). The literal
  /// string `built-locally` is also accepted (handled separately).
  static final RegExp _imageRe = RegExp(r'^[a-z0-9./_-]+:[a-zA-Z0-9._-]+$');

  static String? _validateName(String? value) {
    final v = (value ?? '').trim();
    if (v.isEmpty) return 'Required';
    if (!_nameRe.hasMatch(v)) return 'lowercase, hyphens, 2-31 chars';
    return null;
  }

  static String? _validateDescription(String? value) {
    final v = (value ?? '').trim();
    if (v.isEmpty) return 'Required';
    if (v.length > 200) return '≤200 characters';
    return null;
  }

  static String? _validateImage(String? value) {
    final v = (value ?? '').trim();
    if (v.isEmpty) return 'Required';
    if (v == 'built-locally') return null;
    if (!_imageRe.hasMatch(v)) {
      return "Docker image ref (name:tag) or 'built-locally'";
    }
    return null;
  }

  static String? _validatePort(String? value) {
    final v = (value ?? '').trim();
    if (v.isEmpty) return 'Required';
    final port = int.tryParse(v);
    if (port == null) return 'Enter a whole number';
    if (port < 1024 || port > 65535) return 'Port must be 1024–65535';
    return null;
  }

  /// Name-field validator that layers the server's 409 conflict (T-MP-14) on
  /// top of the static format rule. The format check runs first; only a
  /// well-formed name that exactly matches the last-rejected value shows the
  /// "already exists" error, so re-typing a different name clears it.
  String? _validateNameField(String? value) {
    final base = _validateName(value);
    if (base != null) return base;
    if (_conflictingName != null && (value ?? '').trim() == _conflictingName) {
      return 'An MCP with this name already exists.';
    }
    return null;
  }

  // ---- Submit wiring (T-MP-13) ---------------------------------------------

  /// True when every field currently passes its validator. Drives the Submit
  /// button's enabled state without forcing inline errors to appear: the
  /// validators are pure functions of the field text, so we probe them
  /// directly. Re-evaluated on every build — the controller listeners (live
  /// preview) and the dropdown's `onChanged` already `setState` on each edit.
  bool get _isFormValid =>
      _validateNameField(_nameController.text) == null &&
      _validateDescription(_descriptionController.text) == null &&
      _validateImage(_imageController.text) == null &&
      _validatePort(_portController.text) == null;

  /// Submit handler (T-MP-13). Re-validates (surfacing inline errors if the
  /// button was somehow pressed while invalid), flips the in-flight flag so
  /// the button disables + shows a spinner, then POSTs the YAML body via
  /// `mcpCommunityServiceProvider.create(...)`. The returned result is routed
  /// to [_handleCreateResult] for per-status feedback (T-MP-14); the success
  /// branch's form-clear + "View" SnackBar is wired in T-MP-15.
  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() => _isSubmitting = true);
    final service = ref.read(mcpCommunityServiceProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final yamlBody = _builder.build(_formData);
    CreateSubmissionResult result;
    try {
      result = await service.create(baseUrl: baseUrl, yamlBody: yamlBody);
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
    if (!mounted) return;
    _handleCreateResult(result);
  }

  /// Map a [CreateSubmissionResult] to user feedback (T-MP-14). Errors surface
  /// as SnackBars except 409, which shows an inline error on the name field.
  /// Called synchronously after a `mounted` re-check, so it's safe to touch
  /// `context` here.
  void _handleCreateResult(CreateSubmissionResult result) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    switch (result) {
      case CreateSubmissionOk():
        // T-MP-15 — success: reset the form to a blank slate so it can't be
        // accidentally re-submitted, then surface a confirmation SnackBar
        // (AC-SUB-3 copy) whose "View" action jumps to the user's submission
        // list so they can watch the review status.
        _clearForm();
        messenger?.showSnackBar(
          SnackBar(
            content: const Text(
              "Submission received — review pending. "
              "View it in 'My Submissions'.",
            ),
            action: SnackBarAction(
              label: 'View',
              onPressed: _viewMySubmissions,
            ),
          ),
        );
      case CreateSubmissionUnauthorized():
        messenger?.showSnackBar(
          SnackBar(
            content: const Text('Please sign in again.'),
            action: SnackBarAction(
              label: 'Sign in',
              onPressed: () {
                if (mounted) context.pushReplacement(kSignInRoute);
              },
            ),
          ),
        );
      case CreateSubmissionForbidden():
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Submissions are temporarily disabled by an admin.'),
          ),
        );
      case CreateSubmissionNameConflict():
        // Surface the duplicate-name error inline on the name field rather
        // than as a SnackBar, then re-run validation to display it.
        setState(() => _conflictingName = _nameController.text.trim());
        _formKey.currentState?.validate();
      case CreateSubmissionValidationFailed(:final errors):
        final detail =
            errors.isNotEmpty ? errors.join('; ') : 'check your input.';
        messenger?.showSnackBar(
          SnackBar(content: Text('Validation failed: $detail')),
        );
      case CreateSubmissionRateLimited():
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Too many submissions. Try again in a few minutes.'),
          ),
        );
      case CreateSubmissionError(:final message):
        messenger?.showSnackBar(
          SnackBar(
            content: Text(message),
            action: SnackBarAction(label: 'Try again', onPressed: _submit),
          ),
        );
    }
  }

  /// Reset every field back to its pristine state after a successful submit
  /// (T-MP-15). Order matters: `FormState.reset()` restores each
  /// `TextFormField` to the controller value captured when the field
  /// registered — and once the user has typed, that captured value is their
  /// entered text, not the empty string (a Flutter `reset()` quirk). So
  /// `reset()` must run FIRST to drop the form's interaction/validation state,
  /// then the controllers are cleared so the blank value wins; doing it the
  /// other way round lets `reset()` re-populate the just-cleared fields.
  /// Clearing the controllers fires the live-preview listeners (which
  /// `setState`). The category falls back to the recommended cat-C default and
  /// the stored 409 conflict is forgotten.
  void _clearForm() {
    _formKey.currentState?.reset();
    for (final controller in _textControllers) {
      controller.clear();
    }
    setState(() {
      _category = 'C';
      _conflictingName = null;
    });
  }

  /// Navigate to the user's submission list (T-MP-15 "View" action). When this
  /// screen is hosted as the "Submit New" tab, the `McpCommunityScreen` shell's
  /// `DefaultTabController` is an ancestor — switch to tab 0 ("My Submissions")
  /// without growing the nav stack. When reached as a standalone route (the
  /// T-MP-16 FAB / a deep link) there's no controller, so push the community
  /// shell, which defaults to the My Submissions tab.
  void _viewMySubmissions() {
    if (!mounted) return;
    final tabController = DefaultTabController.maybeOf(context);
    if (tabController != null) {
      tabController.animateTo(0);
    } else {
      context.pushNamed(McpCommunityScreen.routeName);
    }
  }

  /// Help text shown for each isolation category (PRD §5 T-MP-11). Surfaced
  /// in the dropdown menu items and as `helperText` under the field.
  static const Map<String, String> _categoryHelp = {
    'A': 'shared container, per-user data dir',
    'B': 'container per user per project (e.g. DB connection)',
    'C': 'container per user (e.g. browser sessions)',
    'D': 'reserved',
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Form(
      key: _formKey,
      autovalidateMode: AutovalidateMode.onUserInteraction,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Submit a community MCP', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          Text(
            'Describe the MCP you want to add. A preview of the YAML body the '
            'server expects is shown below.',
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          TextFormField(
            controller: _nameController,
            validator: _validateNameField,
            decoration: const InputDecoration(
              labelText: 'Name',
              border: OutlineInputBorder(),
              helperText: 'lowercase, hyphens, 2-31 chars',
            ),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _descriptionController,
            minLines: 2,
            maxLines: 3,
            maxLength: 200,
            validator: _validateDescription,
            decoration: const InputDecoration(
              labelText: 'Description',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _imageController,
            validator: _validateImage,
            decoration: const InputDecoration(
              labelText: 'Image',
              border: OutlineInputBorder(),
              helperText: "Docker image ref (name:tag) or 'built-locally'",
            ),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _portController,
            keyboardType: TextInputType.number,
            validator: _validatePort,
            decoration: const InputDecoration(
              labelText: 'Port',
              border: OutlineInputBorder(),
              helperText: 'MCP server listen port inside the container',
            ),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: _category,
            isExpanded: true,
            decoration: InputDecoration(
              labelText: 'Category',
              border: const OutlineInputBorder(),
              helperText: _categoryHelp[_category],
            ),
            items: [
              for (final entry in _categoryHelp.entries)
                DropdownMenuItem(
                  value: entry.key,
                  child: Text(
                    '${entry.key} — ${entry.value}',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: (value) {
              if (value == null) return;
              setState(() => _category = value);
            },
          ),
          const SizedBox(height: 16),
          Text('YAML preview', style: theme.textTheme.titleSmall),
          const SizedBox(height: 8),
          YamlPreview(yaml: _builder.build(_formData)),
          const SizedBox(height: 16),
          // Submit button (T-MP-13): the last item in the scrollable form,
          // wrapped in SafeArea so it clears the bottom inset (and sits above
          // the keyboard once the user scrolls to it). Disabled while the form
          // is invalid OR a create() request is in flight.
          SafeArea(
            top: false,
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: (_isFormValid && !_isSubmitting) ? _submit : null,
                child: _isSubmitting
                    ? const SizedBox(
                        height: 20,
                        width: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Submit'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
