// Tests for the phone-side "Paste a rule" import (T8 / PRD §7.2).
//
// Headline acceptance criterion (tracker T8): "paste creates a microagent,
// duplicate is skipped" — the dedup-by-filename / never-overwrite guarantee
// (§7.1/§7.3). The service-level tests pin that logic directly; the widget
// tests confirm the screen wires the name + pasted markdown into the service
// and surfaces the outcome.

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/rules/rules_paste_import_screen.dart';
import 'package:pockethands/features/settings/rules/rules_paste_import_service.dart';
import 'package:pockethands/features/settings/rules/user_skills_service.dart';

/// A fake [UserSkillsService] with scripted `list`/`save` results that records
/// every `save` call, so the dedup logic is exercised with no live server.
class _FakeUserSkillsService extends UserSkillsService {
  _FakeUserSkillsService({
    required this.listResult,
    this.saveResult = const SaveUserSkillOk(),
  }) : super(dio: Dio());

  final ListUserSkillsResult listResult;

  /// Scripted result for every `save` (defaults to success). The
  /// unauthorized-on-save / error-on-save paths read this; the dedup tests
  /// rely on the default.
  final SaveUserSkillResult saveResult;

  int listCalls = 0;
  final List<({String name, String content})> saves =
      <({String name, String content})>[];

  @override
  Future<ListUserSkillsResult> list({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    listCalls++;
    return listResult;
  }

  @override
  Future<SaveUserSkillResult> save({
    required String baseUrl,
    required String name,
    required String content,
    CancelToken? cancelToken,
  }) async {
    saves.add((name: name, content: content));
    return saveResult;
  }
}

UserSkill _skill(String name) => UserSkill(name: name, content: 'x');

void main() {
  group('RulesPasteImportService — dedup by filename, never overwrite', () {
    test('paste creates a NEW microagent (PUT once)', () async {
      final fake = _FakeUserSkillsService(
        listResult: ListUserSkillsOk([_skill('existing-rule')]),
      );
      final svc = RulesPasteImportService(skills: fake);

      final r = await svc.importRules(
        baseUrl: 'https://example.test',
        rules: const [(name: 'brand-new', content: '# hello')],
      );

      expect(r, isA<ImportRulesOk>());
      final ok = r as ImportRulesOk;
      expect(ok.created, 1);
      expect(ok.skippedDuplicate, 0);
      expect(ok.failed, 0);
      // The new rule was PUT exactly once with its pasted content.
      expect(fake.saves, hasLength(1));
      expect(fake.saves.single.name, 'brand-new');
      expect(fake.saves.single.content, '# hello');
    });

    test('duplicate name is skipped — existing rule is NEVER overwritten',
        () async {
      final fake = _FakeUserSkillsService(
        listResult: ListUserSkillsOk([_skill('sentinel'), _skill('other')]),
      );
      final svc = RulesPasteImportService(skills: fake);

      final r = await svc.importRules(
        baseUrl: 'https://example.test',
        rules: const [(name: 'sentinel', content: 'CLOBBER')],
      );

      final ok = r as ImportRulesOk;
      expect(ok.created, 0);
      expect(ok.skippedDuplicate, 1);
      // The critical assertion: no PUT was ever issued for the duplicate, so
      // the user's hand-written rule survives untouched.
      expect(fake.saves, isEmpty);
    });

    test('dedup is case-insensitive (filename-style)', () async {
      final fake = _FakeUserSkillsService(
        listResult: ListUserSkillsOk([_skill('Sentinel')]),
      );
      final svc = RulesPasteImportService(skills: fake);

      final r = await svc.importRules(
        baseUrl: 'https://example.test',
        rules: const [(name: 'sentinel', content: 'x')],
      );

      expect((r as ImportRulesOk).skippedDuplicate, 1);
      expect(fake.saves, isEmpty);
    });

    test('mixed batch: one created, one duplicate skipped', () async {
      final fake = _FakeUserSkillsService(
        listResult: ListUserSkillsOk([_skill('dup')]),
      );
      final svc = RulesPasteImportService(skills: fake);

      final r = await svc.importRules(
        baseUrl: 'https://example.test',
        rules: const [
          (name: 'dup', content: 'a'),
          (name: 'fresh', content: 'b'),
        ],
      );

      final ok = r as ImportRulesOk;
      expect(ok.created, 1);
      expect(ok.skippedDuplicate, 1);
      expect(fake.saves.map((s) => s.name), ['fresh']);
    });

    test('two identical names in ONE batch: first creates, second deduped',
        () async {
      final fake = _FakeUserSkillsService(
        listResult: const ListUserSkillsOk([]),
      );
      final svc = RulesPasteImportService(skills: fake);

      final r = await svc.importRules(
        baseUrl: 'https://example.test',
        rules: const [
          (name: 'twin', content: 'first'),
          (name: 'twin', content: 'second'),
        ],
      );

      final ok = r as ImportRulesOk;
      expect(ok.created, 1);
      expect(ok.skippedDuplicate, 1);
      // Only the first PUT lands; the second is treated as a duplicate.
      expect(fake.saves, hasLength(1));
      expect(fake.saves.single.content, 'first');
    });

    test('invalid name counts as a failure, no PUT', () async {
      final fake = _FakeUserSkillsService(
        listResult: const ListUserSkillsOk([]),
      );
      final svc = RulesPasteImportService(skills: fake);

      final r = await svc.importRules(
        baseUrl: 'https://example.test',
        rules: const [(name: 'bad name!', content: 'x')],
      );

      final ok = r as ImportRulesOk;
      expect(ok.created, 0);
      expect(ok.failed, 1);
      expect(fake.saves, isEmpty);
    });

    test('aborts (does NOT blind-PUT) if the dedup baseline list fails',
        () async {
      final fake = _FakeUserSkillsService(
        listResult: const ListUserSkillsError('boom'),
      );
      final svc = RulesPasteImportService(skills: fake);

      final r = await svc.importRules(
        baseUrl: 'https://example.test',
        rules: const [(name: 'whatever', content: 'x')],
      );

      expect(r, isA<ImportRulesError>());
      // Never wrote anything when we couldn't verify what already exists.
      expect(fake.saves, isEmpty);
    });

    test('a server error on an individual PUT counts as a failure', () async {
      final fake = _FakeUserSkillsService(
        listResult: const ListUserSkillsOk([]),
        saveResult: const SaveUserSkillError('disk full'),
      );
      final svc = RulesPasteImportService(skills: fake);

      final r = await svc.importRules(
        baseUrl: 'https://example.test',
        rules: const [(name: 'new-rule', content: 'x')],
      );

      final ok = r as ImportRulesOk;
      expect(ok.created, 0);
      expect(ok.failed, 1);
      expect(ok.failures.single, contains('disk full'));
      // A PUT was attempted (it's a genuinely new name), it just failed.
      expect(fake.saves, hasLength(1));
    });

    test('unauthorized on save surfaces as ImportRulesUnauthorized', () async {
      final fake = _FakeUserSkillsService(
        listResult: const ListUserSkillsOk([]),
        saveResult: const SaveUserSkillUnauthorized(),
      );
      final svc = RulesPasteImportService(skills: fake);

      final r = await svc.importRules(
        baseUrl: 'https://example.test',
        rules: const [(name: 'x', content: 'y')],
      );

      expect(r, isA<ImportRulesUnauthorized>());
    });

    test('unauthorized on list surfaces as ImportRulesUnauthorized', () async {
      final fake = _FakeUserSkillsService(
        listResult: const ListUserSkillsUnauthorized(),
      );
      final svc = RulesPasteImportService(skills: fake);

      final r = await svc.importRules(
        baseUrl: 'https://example.test',
        rules: const [(name: 'x', content: 'y')],
      );

      expect(r, isA<ImportRulesUnauthorized>());
      expect(fake.saves, isEmpty);
    });
  });

  group('RulesPasteImportScreen — paste wiring', () {
    Future<void> pump(
      WidgetTester tester,
      RulesPasteImportService service,
    ) async {
      tester.view.physicalSize = const Size(1200, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            rulesPasteImportServiceProvider.overrideWithValue(service),
          ],
          child: const MaterialApp(home: RulesPasteImportScreen()),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('typing name + markdown and tapping Import PUTs a new rule',
        (tester) async {
      final fake = _FakeUserSkillsService(
        listResult: const ListUserSkillsOk([]),
      );
      await pump(tester, RulesPasteImportService(skills: fake));

      await tester.enterText(
        find.byKey(const ValueKey('rules-paste-import-name')),
        'my-rule',
      );
      await tester.enterText(
        find.byKey(const ValueKey('rules-paste-import-content')),
        '# body',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('rules-paste-import-commit')));
      await tester.pumpAndSettle();

      expect(fake.saves, hasLength(1));
      expect(fake.saves.single.name, 'my-rule');
      expect(find.text('Imported the rule.'), findsOneWidget);
    });

    testWidgets('Import button is disabled until name + content are present',
        (tester) async {
      final fake = _FakeUserSkillsService(
        listResult: const ListUserSkillsOk([]),
      );
      await pump(tester, RulesPasteImportService(skills: fake));

      final button = tester.widget<FilledButton>(
        find.byKey(const ValueKey('rules-paste-import-commit')),
      );
      expect(button.onPressed, isNull);
    });

    testWidgets('duplicate name surfaces the never-overwrite message',
        (tester) async {
      final fake = _FakeUserSkillsService(
        listResult: ListUserSkillsOk([_skill('dup')]),
      );
      await pump(tester, RulesPasteImportService(skills: fake));

      await tester.enterText(
        find.byKey(const ValueKey('rules-paste-import-name')),
        'dup',
      );
      await tester.enterText(
        find.byKey(const ValueKey('rules-paste-import-content')),
        'x',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('rules-paste-import-commit')));
      await tester.pumpAndSettle();

      expect(fake.saves, isEmpty);
      expect(
        find.text('A rule named "dup" already exists — left it untouched.'),
        findsOneWidget,
      );
    });
  });
}
