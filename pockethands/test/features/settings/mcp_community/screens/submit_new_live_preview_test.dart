// Widget test for the Submit New form's live YAML preview (PRD §5 T-MP-12).
//
// The preview is `YamlPreview(yaml: _builder.build(_formData))`. The form's
// TextFormFields update their controllers on each keystroke, but that does
// not by itself rebuild the State — so T-MP-12 attaches controller listeners
// that call setState. This test proves the preview re-renders as the user
// edits a text field (here, the Name field, which also flows into the
// per-user resource template), without depending on the dropdown.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/mcp_community/screens/submit_new_screen.dart';
import 'package:pockethands/features/settings/mcp_community/widgets/yaml_preview.dart';

void main() {
  /// Returns the YAML string currently rendered in the preview panel.
  String previewYaml(WidgetTester tester) {
    final selectable = tester.widget<SelectableText>(
      find.descendant(
        of: find.byType(YamlPreview),
        matching: find.byType(SelectableText),
      ),
    );
    return selectable.data ?? '';
  }

  testWidgets('YAML preview re-renders live as the Name field changes',
      (tester) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: Scaffold(body: SubmitNewScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Empty form: the name scalar is the empty-string quote and the template
    // falls back to the `my-mcp` placeholder.
    expect(previewYaml(tester), contains("name: ''"));
    expect(previewYaml(tester), contains('oh-mcp-my-mcp-'));

    // Type into the Name field — the first TextFormField in the column.
    await tester.enterText(find.byType(TextFormField).first, 'foo-mcp');
    await tester.pump();

    final yaml = previewYaml(tester);
    expect(yaml, contains('name: foo-mcp'),
        reason: 'the preview must update live with the typed name');
    expect(yaml, contains('oh-mcp-foo-mcp-'),
        reason: 'the derived resource template must track the name field');

    expect(tester.takeException(), isNull);
  });
}
