import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/providers/url_launcher_provider.dart';
import 'package:pockethands/widgets/success_dialog.dart';

class _StubOpener implements WebSiteOpener {
  final List<String> openedUrls = [];

  @override
  Future<void> open(String url) async => openedUrls.add(url);

  @override
  Future<void> openWithHint(String url, String hint) async => open(url);
}

void main() {
  group('SuccessDialog — opener routing (D2)', () {
    testWidgets('Open button calls opener.open with openUrl', (tester) async {
      final stub = _StubOpener();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SuccessDialog(
            title: 'Deploy succeeded',
            openUrl: 'https://example.com/app',
            opener: stub,
          ),
        ),
      ));

      await tester.tap(find.text('Open'));
      await tester.pump();

      expect(stub.openedUrls, contains('https://example.com/app'));
    });

    testWidgets('View live button calls opener.open with viewLiveUrl',
        (tester) async {
      final stub = _StubOpener();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SuccessDialog(
            title: 'Deploy succeeded',
            viewLiveUrl: 'https://live.example.com',
            opener: stub,
          ),
        ),
      ));

      await tester.tap(find.text('View live'));
      await tester.pump();

      expect(stub.openedUrls, contains('https://live.example.com'));
    });

    testWidgets('Both Open and View live route through opener', (tester) async {
      final stub = _StubOpener();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SuccessDialog(
            title: 'Deploy succeeded',
            openUrl: 'https://example.com/app',
            viewLiveUrl: 'https://live.example.com',
            opener: stub,
          ),
        ),
      ));

      await tester.tap(find.text('Open'));
      await tester.pump();
      await tester.tap(find.text('View live'));
      await tester.pump();

      expect(stub.openedUrls, containsAll([
        'https://example.com/app',
        'https://live.example.com',
      ]));
    });

    testWidgets('ApkSuccessDialog Download APK routes through opener',
        (tester) async {
      final stub = _StubOpener();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ApkSuccessDialog(
            title: 'Build succeeded',
            apkDownloadUrl: 'https://cdn.example.com/app.apk',
            opener: stub,
          ),
        ),
      ));

      await tester.tap(find.text('Download APK'));
      await tester.pump();

      expect(stub.openedUrls, contains('https://cdn.example.com/app.apk'));
    });
  });
}
