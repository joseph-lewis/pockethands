// Offline-Ask T-L5 (sub-step c2) — widget tests for the UNIFIED model picker
// and the lane badges (PRD T-L5 acceptance):
//   - the picker lists BOTH a downloaded local model AND cloud models;
//   - the local entry shows the "Local" badge, cloud entries the "Cloud" badge;
//   - selecting the local one binds a `local` profile;
//   - the per-chat model badge ([LaneBadge]) reflects the selected lane.
//
// Pure presentation — no drift / network / native engine, so bounded pumps with
// no async to settle. The on-device ROUTING (applyProfileSelection → chat_screen)
// is out of scope here (needs the native engine, T-L5b); this asserts the
// SELECTION surface + profile binding only.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/conversations/profiles_service.dart';
import 'package:pockethands/features/local_models/model_catalog.dart';
import 'package:pockethands/features/local_models/unified_model_picker.dart';

LocalModelInfo _model({String id = 'gemma-4-e2b'}) => LocalModelInfo(
      id: id,
      displayName: 'Gemma 4 E2B',
      company: 'Google',
      url: 'https://example.com/$id.gguf',
      sizeBytes: 2 << 30,
      minRamMb: 4096,
      tools: ModelToolSupport.full,
      tier: '★ Recommended',
      sha256: '',
      recommended: true,
    );

const _cloud = LlmProfile(name: 'opus', model: 'openai/cp/claude-opus-4-7');

void main() {
  Widget harness({
    required List<ModelPickerEntry> entries,
    String? selectedId,
    required ValueChanged<ModelPickerEntry> onSelected,
  }) =>
      MaterialApp(
        home: Scaffold(
          body: UnifiedModelPicker(
            entries: entries,
            selectedId: selectedId,
            onSelected: onSelected,
          ),
        ),
      );

  testWidgets('lists both a cloud profile and a downloaded local model',
      (tester) async {
    await tester.pumpWidget(harness(
      entries: [
        ModelPickerEntry.cloud(_cloud),
        ModelPickerEntry.local(_model()),
      ],
      onSelected: (_) {},
    ));
    await tester.pump();

    // Both lanes present, grouped under their section headers.
    expect(find.text('Cloud'), findsWidgets); // section header + badge label
    expect(find.text('On-device (read-only)'), findsOneWidget);
    expect(find.text('opus'), findsOneWidget); // cloud profile row
    expect(find.text('Gemma 4 E2B'), findsOneWidget); // local model row
  });

  testWidgets('local entry shows the Local badge, cloud entry the Cloud badge',
      (tester) async {
    await tester.pumpWidget(harness(
      entries: [
        ModelPickerEntry.cloud(_cloud),
        ModelPickerEntry.local(_model()),
      ],
      onSelected: (_) {},
    ));
    await tester.pump();

    expect(find.byKey(const ValueKey('lane-badge-local')), findsOneWidget);
    expect(find.byKey(const ValueKey('lane-badge-server')), findsOneWidget);
    // The badge text carries the 🟢/☁️ glyph + the lane word.
    expect(find.textContaining('🟢 Local'), findsOneWidget);
    expect(find.textContaining('☁️ Cloud'), findsOneWidget);
  });

  testWidgets('selecting the local entry yields a local-kind entry that binds '
      'a local profile', (tester) async {
    ModelPickerEntry? picked;
    await tester.pumpWidget(harness(
      entries: [
        ModelPickerEntry.cloud(_cloud),
        ModelPickerEntry.local(_model()),
      ],
      onSelected: (e) => picked = e,
    ));
    await tester.pump();

    await tester.tap(find.text('Gemma 4 E2B'));
    await tester.pump();

    expect(picked, isNotNull);
    expect(picked!.kind, ProfileKind.local);

    // Binding the selected local entry produces a `local` LlmProfile whose
    // localModelId is the routing key resolveChatLane consumes.
    final profile = localProfileFromEntry(picked!);
    expect(profile.kind, ProfileKind.local);
    expect(profile.localModelId, 'gemma-4-e2b');
    expect(profile.model, 'gemma-4-e2b');
  });

  testWidgets('selecting a cloud entry fires onSelected with a server entry',
      (tester) async {
    ModelPickerEntry? picked;
    await tester.pumpWidget(harness(
      entries: [
        ModelPickerEntry.cloud(_cloud),
        ModelPickerEntry.local(_model()),
      ],
      onSelected: (e) => picked = e,
    ));
    await tester.pump();

    await tester.tap(find.text('opus'));
    await tester.pump();

    expect(picked, isNotNull);
    expect(picked!.kind, ProfileKind.server);
    expect(picked!.id, 'opus');
  });

  testWidgets('the selected entry is check-marked', (tester) async {
    await tester.pumpWidget(harness(
      entries: [
        ModelPickerEntry.cloud(_cloud),
        ModelPickerEntry.local(_model()),
      ],
      selectedId: 'gemma-4-e2b',
      onSelected: (_) {},
    ));
    await tester.pump();

    expect(
        find.byKey(const ValueKey('model-entry-selected')), findsOneWidget);
  });

  testWidgets('LaneBadge reflects the per-chat lane', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            LaneBadge(kind: ProfileKind.local),
            LaneBadge(kind: ProfileKind.server),
          ],
        ),
      ),
    ));
    await tester.pump();

    expect(find.textContaining('🟢 Local'), findsOneWidget);
    expect(find.textContaining('☁️ Cloud'), findsOneWidget);
  });
}
