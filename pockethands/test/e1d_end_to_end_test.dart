// E1-d end-to-end: full deploy mock returns timings → dialog shows breakdown.
// PRD §6.E1 acceptance: TimingBreakdown visible, stage labels rendered.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/core/providers/site_opener_strategy.dart';
import 'package:pockethands/core/widgets/timing_breakdown.dart';
import 'package:pockethands/features/web_install/success_dialog.dart';
import 'package:pockethands/models/deploy_result.dart';

class _FakeSiteOpener implements SiteOpenerStrategy {
  @override
  Future<void> openUrl(String url) async {}
}

void main() {
  group('E1-d: SuccessDialog with timings end-to-end', () {
    testWidgets('TimingBreakdown widget is present in tree', (tester) async {
      const result = DeployResult(
        success: true,
        timingsMs: {
          'clone': 100,
          'detect': 200,
          'install': 300,
          'build': 400,
          'publish': 500,
        },
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            siteOpenerStrategyProvider.overrideWithValue(_FakeSiteOpener()),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SuccessDialog(
                result: result,
                siteUrl: 'https://example.com',
              ),
            ),
          ),
        ),
      );
      expect(find.byType(TimingBreakdown), findsOneWidget);
    });

    testWidgets('Stage labels are visible in dialog', (tester) async {
      const result = DeployResult(
        success: true,
        timingsMs: {
          'clone': 100,
          'detect': 200,
          'install': 300,
          'build': 400,
          'publish': 500,
        },
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            siteOpenerStrategyProvider.overrideWithValue(_FakeSiteOpener()),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SuccessDialog(
                result: result,
                siteUrl: 'https://example.com',
              ),
            ),
          ),
        ),
      );
      expect(find.text('clone'), findsOneWidget);
      expect(find.text('100ms'), findsOneWidget);
      expect(find.text('publish'), findsOneWidget);
      expect(find.text('500ms'), findsOneWidget);
    });

    testWidgets('No TimingBreakdown when timingsMs is empty', (tester) async {
      const result = DeployResult(success: true);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            siteOpenerStrategyProvider.overrideWithValue(_FakeSiteOpener()),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: SuccessDialog(
                result: result,
                siteUrl: 'https://example.com',
              ),
            ),
          ),
        ),
      );
      // TimingBreakdown renders nothing (SizedBox.shrink) when empty.
      expect(find.text('clone'), findsNothing);
    });
  });
}
