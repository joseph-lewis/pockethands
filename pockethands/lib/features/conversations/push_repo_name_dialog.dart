// Push-repo name dialog — the sleek, validated "name your project" prompt for
// the local-first push flow (PRD §2.6, deliverable 6 step 3).
//
// When the user taps **Push** on a local-first project that has NO remote yet,
// the GitBar asks for a repository name before it can create the remote and
// push (the create + provider-selection steps land in the following tracker
// tasks). This file owns ONLY that prompt: a tasteful [AlertDialog] with a
// single text field, live inline validation, and a Create button that is
// disabled until the name is valid.
//
// Per the resolved open question O1 the dialog is PRE-FILLED with a sanitized
// slug derived from the chat title (passed in as [initialName]); the user can
// freely edit it. The pure helpers [sanitizeRepoName] and [repoNameError] are
// exported so they can be unit-tested without pumping a widget.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Stable keys for the dialog widgets — asserted by the widget tests and the
/// GitBar wiring.
const Key kPushRepoNameDialogKey = ValueKey('push-repo-name-dialog');
const Key kPushRepoNameFieldKey = ValueKey('push-repo-name-field');
const Key kPushRepoNameCancelKey = ValueKey('push-repo-name-cancel');
const Key kPushRepoNameCreateKey = ValueKey('push-repo-name-create');

/// Max length for a repository name (GitHub caps at 100; GitLab is similar).
const int kRepoNameMaxLength = 100;

/// The characters a GitHub/GitLab repository name may contain: letters, digits,
/// `.`, `-`, `_`. (Both providers reject spaces and other punctuation, and the
/// server further normalises, but we validate up-front so the user gets an
/// inline error before any network call.)
final RegExp _repoNameAllowed = RegExp(r'^[A-Za-z0-9._-]+$');

/// Turn arbitrary text (typically the chat title) into a safe default
/// repository slug: lower-cased, non-alphanumerics collapsed to single dashes,
/// leading/trailing dashes trimmed, capped at [kRepoNameMaxLength]. Returns an
/// empty string when nothing usable remains (the field then starts empty).
String sanitizeRepoName(String input) {
  var slug = input
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9._-]+'), '-')
      .replaceAll(RegExp(r'-+'), '-')
      .replaceAll(RegExp(r'^[-._]+|[-._]+$'), '');
  if (slug.length > kRepoNameMaxLength) {
    slug = slug
        .substring(0, kRepoNameMaxLength)
        .replaceAll(RegExp(r'[-._]+$'), '');
  }
  return slug;
}

/// Validate a candidate repository name. Returns `null` when valid, otherwise a
/// short human-readable error suitable for inline display. Pure — unit-tested
/// directly.
String? repoNameError(String raw) {
  final name = raw.trim();
  if (name.isEmpty) return 'Enter a name for the repository.';
  if (name.length > kRepoNameMaxLength) {
    return 'Keep it under $kRepoNameMaxLength characters.';
  }
  if (name == '.' || name == '..') return "Name can't be '.' or '..'.";
  if (!_repoNameAllowed.hasMatch(name)) {
    return 'Use only letters, numbers, and . - _ (no spaces).';
  }
  return null;
}

/// Show the sleek push-repo name dialog. Resolves to the trimmed, validated
/// repository name the user confirmed, or `null` if they cancelled / dismissed.
Future<String?> showPushRepoNameDialog(
  BuildContext context, {
  String? initialName,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _PushRepoNameDialog(initialName: initialName ?? ''),
  );
}

class _PushRepoNameDialog extends StatefulWidget {
  const _PushRepoNameDialog({required this.initialName});

  final String initialName;

  @override
  State<_PushRepoNameDialog> createState() => _PushRepoNameDialogState();
}

class _PushRepoNameDialogState extends State<_PushRepoNameDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialName);

  /// Whether the user has interacted yet — we don't show an error for the
  /// pristine pre-filled field, only once they touch it (or hit Create).
  bool _dirty = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String? get _error => repoNameError(_controller.text);

  void _submit() {
    final err = _error;
    if (err != null) {
      setState(() => _dirty = true);
      return;
    }
    Navigator.of(context).pop(_controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    final showError = _dirty && error != null;
    return AlertDialog(
      key: kPushRepoNameDialogKey,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: const Text('Name your project'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            'Pick a name for the new repository. You can change it before it '
            'is created.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 16),
          TextField(
            key: kPushRepoNameFieldKey,
            controller: _controller,
            autofocus: true,
            textInputAction: TextInputAction.done,
            maxLength: kRepoNameMaxLength,
            inputFormatters: <TextInputFormatter>[
              // Block whitespace as it's typed so the field can't hold an
              // invalid name; remaining invalid chars surface as inline errors.
              FilteringTextInputFormatter.deny(RegExp(r'\s')),
            ],
            decoration: InputDecoration(
              labelText: 'Repository name',
              hintText: 'awesome-project',
              border: const OutlineInputBorder(),
              errorText: showError ? error : null,
            ),
            onChanged: (_) => setState(() => _dirty = true),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          key: kPushRepoNameCancelKey,
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: kPushRepoNameCreateKey,
          onPressed: error == null ? _submit : null,
          child: const Text('Create'),
        ),
      ],
    );
  }
}
