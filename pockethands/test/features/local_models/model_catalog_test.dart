// Offline-Ask T-L2 — catalog parsing + capability-filter policy tests.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pockethands/features/local_models/device_capability.dart';
import 'package:pockethands/features/local_models/model_catalog.dart';

void main() {
  group('ModelCatalog.parse', () {
    test('parses a valid catalog and surfaces the recommended model first', () {
      const jsonStr = '''
      {
        "models": [
          {"id":"a","displayName":"A","company":"X","url":"http://x/a.gguf",
           "sizeBytes":100,"minRamMb":4096,"tools":"basic","tier":"t","sha256":"","recommended":false},
          {"id":"b","displayName":"B","company":"Y","url":"http://y/b.gguf",
           "sizeBytes":200,"minRamMb":6144,"tools":"full","tier":"t","sha256":"abc","recommended":true}
        ]
      }''';
      final cat = ModelCatalog.parse(jsonStr);
      expect(cat.models, hasLength(2));
      expect(cat.models.first.id, 'b', reason: 'recommended is surfaced first');
      expect(cat.models.first.tools, ModelToolSupport.full);
      expect(cat.models.first.hasChecksum, isTrue);
      expect(cat.byId('a')!.hasChecksum, isFalse);
    });

    test('throws FormatException on a non-object root', () {
      expect(() => ModelCatalog.parse('[]'), throwsFormatException);
    });

    test('throws when a model entry is missing required fields', () {
      const bad = '{"models":[{"id":"a"}]}';
      expect(() => ModelCatalog.parse(bad), throwsFormatException);
    });

    test('throws on duplicate ids', () {
      const dup = '''
      {"models":[
        {"id":"a","url":"http://x/a","sizeBytes":1,"minRamMb":1},
        {"id":"a","url":"http://x/a2","sizeBytes":1,"minRamMb":1}
      ]}''';
      expect(() => ModelCatalog.parse(dup), throwsFormatException);
    });

    test('throws on non-positive size/ram', () {
      const bad =
          '{"models":[{"id":"a","url":"http://x/a","sizeBytes":0,"minRamMb":1}]}';
      expect(() => ModelCatalog.parse(bad), throwsFormatException);
    });
  });

  group('shipped catalog asset', () {
    test('assets/local_models/catalog.json parses and has variety', () {
      final raw = File('assets/local_models/catalog.json').readAsStringSync();
      final cat = ModelCatalog.parse(raw);
      expect(cat.models.length, greaterThanOrEqualTo(5));
      // PRD §4.2 "variety on purpose": multiple companies.
      final companies = cat.models.map((m) => m.company).toSet();
      expect(companies.length, greaterThanOrEqualTo(4));
      // Exactly one default ★ recommended.
      expect(cat.models.where((m) => m.recommended), hasLength(1));
      expect(cat.models.first.recommended, isTrue);
    });
  });

  group('DeviceCapability policy', () {
    LocalModelInfo model({required int minRamMb}) => LocalModelInfo(
          id: 'm$minRamMb',
          displayName: 'm',
          company: 'c',
          url: 'http://x/m.gguf',
          sizeBytes: 1000,
          minRamMb: minRamMb,
          tools: ModelToolSupport.full,
          tier: 't',
          sha256: '',
          recommended: false,
        );

    test('canRun requires arm64 AND enough RAM', () {
      const cap = DeviceCapability(totalRamMb: 6144, isArm64: true);
      expect(cap.canRun(model(minRamMb: 4096)), isTrue);
      expect(cap.canRun(model(minRamMb: 8192)), isFalse);
      const notArm = DeviceCapability(totalRamMb: 16384, isArm64: false);
      expect(notArm.canRun(model(minRamMb: 4096)), isFalse);
    });

    test('isNearLimit flags runnable models with < 1GB headroom', () {
      const cap = DeviceCapability(totalRamMb: 6144, isArm64: true);
      // minRam 5500: runnable, headroom 644MB < 1024 ⇒ near limit.
      expect(cap.isNearLimit(model(minRamMb: 5500)), isTrue);
      // minRam 4096: runnable, headroom 2048 ⇒ not near.
      expect(cap.isNearLimit(model(minRamMb: 4096)), isFalse);
      // incompatible ⇒ never "near limit".
      expect(cap.isNearLimit(model(minRamMb: 8192)), isFalse);
    });

    test('filter hides incompatible models', () {
      const cap = DeviceCapability(totalRamMb: 6144, isArm64: true);
      final filtered = cap.filter([
        model(minRamMb: 4096),
        model(minRamMb: 8192),
        model(minRamMb: 6144),
      ]);
      expect(filtered.map((m) => m.minRamMb), [4096, 6144]);
    });
  });
}
