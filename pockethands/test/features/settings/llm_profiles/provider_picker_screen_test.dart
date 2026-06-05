// Widget tests for ProviderPickerScreen (PRD POCKETHANDS LLM Profiles
// overhaul, T-LP-5 / AC-1).
//
// Covers the two things the tracker line requires:
//   1. Render — all five built-in provider tiles show with their icon,
//      title, subtitle and a trailing chevron under an "Add LLM provider"
//      AppBar.
//   2. Tap dispatch — tapping a tile invokes the handler with the matching
//      typed LlmProviderTemplate. The default handler pushes a GoRoute that
//      doesn't exist until T-LP-7, so the tests inject `onProviderSelected`
//      to assert dispatch without a router (mirrors settings_hub's note that
//      the per-tile navigation fires only on tap).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/llm_profiles/llm_provider.dart';
import 'package:pockethands/features/settings/llm_profiles/provider_picker_screen.dart';

void main() {
  group('ProviderPickerScreen', () {
    testWidgets('renders an AppBar titled "Add LLM provider"',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: ProviderPickerScreen()),
      );
      await tester.pumpAndSettle();

      expect(find.byType(Scaffold), findsOneWidget);
      expect(find.widgetWithText(AppBar, 'Add LLM provider'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('renders one tile per built-in provider with icon, '
        'title, subtitle and chevron', (tester) async {
      // Tall viewport so every tile builds eagerly and is findable.
      tester.view.physicalSize = const Size(400, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        const MaterialApp(home: ProviderPickerScreen()),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ListTile), findsNWidgets(kBuiltInProviders.length));
      // Trailing chevrons: one per tile.
      expect(
        find.byIcon(Icons.chevron_right),
        findsNWidgets(kBuiltInProviders.length),
      );

      for (final template in kBuiltInProviders) {
        expect(find.text(template.displayName), findsOneWidget,
            reason: 'missing title for ${template.provider}');
        expect(find.text(template.description), findsOneWidget,
            reason: 'missing subtitle for ${template.provider}');
        expect(find.byIcon(template.icon), findsWidgets,
            reason: 'missing leading icon for ${template.provider}');
        expect(
          find.byKey(ValueKey('provider-tile-${template.provider.routeId}')),
          findsOneWidget,
          reason: 'missing keyed tile for ${template.provider}',
        );
      }
    });

    testWidgets('tapping a tile dispatches the matching typed template',
        (tester) async {
      tester.view.physicalSize = const Size(400, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final selected = <LlmProviderTemplate>[];
      await tester.pumpWidget(
        MaterialApp(
          home: ProviderPickerScreen(onProviderSelected: selected.add),
        ),
      );
      await tester.pumpAndSettle();

      // Tap the OpenAI tile specifically and assert the typed arg.
      await tester.tap(
        find.byKey(const ValueKey('provider-tile-openai')),
      );
      await tester.pumpAndSettle();

      expect(selected, hasLength(1));
      expect(selected.single.provider, LlmProvider.openai);
      expect(selected.single.displayName, 'OpenAI');
    });

    testWidgets('every tile dispatches its own provider', (tester) async {
      tester.view.physicalSize = const Size(400, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final selected = <LlmProviderTemplate>[];
      await tester.pumpWidget(
        MaterialApp(
          home: ProviderPickerScreen(onProviderSelected: selected.add),
        ),
      );
      await tester.pumpAndSettle();

      for (final template in kBuiltInProviders) {
        await tester.tap(
          find.byKey(ValueKey('provider-tile-${template.provider.routeId}')),
        );
        await tester.pumpAndSettle();
      }

      expect(
        selected.map((t) => t.provider).toList(),
        kBuiltInProviders.map((t) => t.provider).toList(),
      );
    });

    testWidgets('renders the three labelled sections with the free BYO-key '
        'group first (T-F2)', (tester) async {
      tester.view.physicalSize = const Size(400, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        const MaterialApp(home: ProviderPickerScreen()),
      );
      await tester.pumpAndSettle();

      // All three section headers present.
      for (final group in LlmProviderGroup.values) {
        expect(
          find.byKey(ValueKey('provider-section-${group.name}')),
          findsOneWidget,
          reason: 'missing section header for $group',
        );
        expect(find.text(group.title), findsOneWidget);
      }

      // The free BYO-key section header renders ABOVE the premium one.
      final freeY = tester
          .getTopLeft(find.byKey(const ValueKey(
              'provider-section-byoKeyFree')))
          .dy;
      final premiumY = tester
          .getTopLeft(find.byKey(const ValueKey(
              'provider-section-premiumFrontier')))
          .dy;
      final compatY = tester
          .getTopLeft(find.byKey(const ValueKey(
              'provider-section-compatible')))
          .dy;
      expect(freeY, lessThan(premiumY));
      expect(premiumY, lessThan(compatY));
    });

    testWidgets('free providers show a "Free" badge + caveat; premium do not',
        (tester) async {
      tester.view.physicalSize = const Size(400, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        const MaterialApp(home: ProviderPickerScreen()),
      );
      await tester.pumpAndSettle();

      // One "Free" badge per free-tier provider (6: Groq, OpenRouter,
      // Gemini, Cerebras, NVIDIA NIM, OpenCode Zen).
      final freeCount = kBuiltInProviders.where((t) => t.freeTier).length;
      expect(freeCount, 6);
      expect(find.text('Free'), findsNWidgets(freeCount));

      for (final t in kBuiltInProviders.where((t) => t.freeTier)) {
        expect(
          find.byKey(
              ValueKey('provider-free-badge-${t.provider.routeId}')),
          findsOneWidget,
          reason: 'missing free badge for ${t.provider}',
        );
        expect(find.text(t.caveat), findsOneWidget,
            reason: 'missing caveat for ${t.provider}');
      }

      // Premium + catch-all carry no badge.
      for (final p in [
        LlmProvider.anthropic,
        LlmProvider.openai,
        LlmProvider.otherCompatible,
      ]) {
        expect(
          find.byKey(ValueKey('provider-free-badge-${p.routeId}')),
          findsNothing,
          reason: 'unexpected free badge for $p',
        );
      }
    });

    testWidgets('restrictToGroup=byoKeyFree shows only the free group (T-F4)',
        (tester) async {
      tester.view.physicalSize = const Size(400, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        const MaterialApp(
          home: ProviderPickerScreen(
            restrictToGroup: LlmProviderGroup.byoKeyFree,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Free group header present; the other two are not.
      expect(
        find.byKey(const ValueKey('provider-section-byoKeyFree')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('provider-section-premiumFrontier')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('provider-section-compatible')),
        findsNothing,
      );

      // Only free-tier tiles render; premium/catch-all are absent.
      final freeCount = kBuiltInProviders.where((t) => t.freeTier).length;
      expect(find.byType(ListTile), findsNWidgets(freeCount));
      expect(find.byKey(const ValueKey('provider-tile-anthropic')), findsNothing);
      expect(
          find.byKey(const ValueKey('provider-tile-other_compatible')),
          findsNothing);

      // The AppBar reflects the free intent.
      expect(find.widgetWithText(AppBar, 'Get a free model'), findsOneWidget);
    });

    testWidgets('tapping a newly-added free provider tile dispatches it',
        (tester) async {
      tester.view.physicalSize = const Size(400, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final selected = <LlmProviderTemplate>[];
      await tester.pumpWidget(
        MaterialApp(
          home: ProviderPickerScreen(onProviderSelected: selected.add),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('provider-tile-groq')));
      await tester.pumpAndSettle();

      expect(selected, hasLength(1));
      expect(selected.single.provider, LlmProvider.groq);
      expect(selected.single.freeTier, isTrue);
    });
  });
}
