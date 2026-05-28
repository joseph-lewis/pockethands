// Unit tests for `LinkedProvider` (PRD §1.2 wire shape). Pure
// dataclass — no Flutter binding needed.

import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/features/settings/linked_providers/linked_provider.dart';

void main() {
  group('LinkedProvider.fromJson', () {
    test('parses a complete github entry', () {
      final p = LinkedProvider.fromJson(<String, dynamic>{
        'kind': 'github',
        'username': 'joseph-lewis',
        'linked_at': '2026-05-20T12:34:56Z',
      });
      expect(p.kind, 'github');
      expect(p.username, 'joseph-lewis');
      expect(p.linkedAt, isNotNull);
      expect(p.linkedAt!.toUtc().toIso8601String(), '2026-05-20T12:34:56.000Z');
    });

    test('parses a complete gitlab entry', () {
      final p = LinkedProvider.fromJson(<String, dynamic>{
        'kind': 'gitlab',
        'username': 'jlewis-gl',
        'linked_at': '2026-05-25T22:00:00Z',
      });
      expect(p.kind, 'gitlab');
      expect(p.username, 'jlewis-gl');
      expect(p.linkedAt!.year, 2026);
      expect(p.linkedAt!.month, 5);
      expect(p.linkedAt!.day, 25);
    });

    test('tolerates a missing linked_at (null)', () {
      final p = LinkedProvider.fromJson(<String, dynamic>{
        'kind': 'github',
        'username': 'somebody',
      });
      expect(p.kind, 'github');
      expect(p.username, 'somebody');
      expect(p.linkedAt, isNull);
    });

    test('tolerates an empty-string linked_at', () {
      final p = LinkedProvider.fromJson(<String, dynamic>{
        'kind': 'gitlab',
        'username': 'someone',
        'linked_at': '',
      });
      expect(p.linkedAt, isNull);
    });

    test('tolerates a malformed linked_at without throwing', () {
      final p = LinkedProvider.fromJson(<String, dynamic>{
        'kind': 'gitlab',
        'username': 'someone',
        'linked_at': 'not-a-date',
      });
      expect(p.linkedAt, isNull);
    });

    test('falls back to empty strings when required fields are missing', () {
      final p = LinkedProvider.fromJson(const <String, dynamic>{});
      expect(p.kind, '');
      expect(p.username, '');
      expect(p.linkedAt, isNull);
    });
  });

  group('LinkedProvider.toJson', () {
    test('round-trips through fromJson without loss when linked_at set', () {
      final original = LinkedProvider(
        kind: 'gitlab',
        username: 'jlewis-gl',
        linkedAt: DateTime.utc(2026, 5, 25, 22, 0, 0),
      );
      final json = original.toJson();
      final copy = LinkedProvider.fromJson(json);
      expect(copy, equals(original));
      expect(copy.hashCode, equals(original.hashCode));
    });

    test('round-trips through fromJson when linked_at is null', () {
      const original = LinkedProvider(
        kind: 'github',
        username: 'joseph-lewis',
      );
      final json = original.toJson();
      expect(json.containsKey('linked_at'), isFalse);
      final copy = LinkedProvider.fromJson(json);
      expect(copy, equals(original));
    });

    test('omits linked_at from the JSON map when null', () {
      const p = LinkedProvider(kind: 'github', username: 'u');
      final json = p.toJson();
      expect(json.containsKey('linked_at'), isFalse);
      expect(json['kind'], 'github');
      expect(json['username'], 'u');
    });

    test('serialises linked_at as an ISO-8601 UTC string', () {
      final p = LinkedProvider(
        kind: 'gitlab',
        username: 'u',
        linkedAt: DateTime.utc(2026, 1, 2, 3, 4, 5),
      );
      final json = p.toJson();
      expect(json['linked_at'], '2026-01-02T03:04:05.000Z');
    });
  });

  group('LinkedProvider equality', () {
    test('two instances with the same fields compare equal', () {
      final a = LinkedProvider(
        kind: 'gitlab',
        username: 'u',
        linkedAt: DateTime.utc(2026, 5, 25),
      );
      final b = LinkedProvider(
        kind: 'gitlab',
        username: 'u',
        linkedAt: DateTime.utc(2026, 5, 25),
      );
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
    });

    test('differing kind breaks equality', () {
      const a = LinkedProvider(kind: 'github', username: 'u');
      const b = LinkedProvider(kind: 'gitlab', username: 'u');
      expect(a, isNot(equals(b)));
    });

    test('differing linkedAt breaks equality', () {
      final a = LinkedProvider(
        kind: 'gitlab',
        username: 'u',
        linkedAt: DateTime.utc(2026, 5, 25),
      );
      final b = LinkedProvider(
        kind: 'gitlab',
        username: 'u',
        linkedAt: DateTime.utc(2026, 5, 26),
      );
      expect(a, isNot(equals(b)));
    });
  });
}
