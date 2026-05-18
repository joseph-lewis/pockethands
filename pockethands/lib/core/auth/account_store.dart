// Multi-account persistence backed by `flutter_secure_storage`.
//
// Storage layout (PRD §3.6 + §7.8):
//   - `account.<userId>`        → JSON blob of [Account] (jwt + login)
//   - `active_account`          → userId string (or absent ⇒ no active)
//   - `account_index`           → JSON list of known userIds
//     (mirrors what `account.*` keys exist; needed because some
//     `flutter_secure_storage` backends — notably iOS Keychain access
//     groups — make `readAll` partial. The index is the source of truth
//     for "which accounts has the user signed into on this device?".)
//
// All writes go through the [AccountStore] interface so tests can
// override with [InMemoryAccountStore] without touching platform
// channels. The Riverpod provider returns the secure-storage-backed
// implementation in production.

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'account.dart';

/// Secure-storage key prefixes / pointers. Exposed at library level so
/// tests can pin the schema and so future iterations (auth interceptor,
/// Settings → Accounts list) can read the same keys without going
/// through this class if they really need to.
const String kAccountKeyPrefix = 'account.';
const String kActiveAccountKey = 'active_account';
const String kAccountIndexKey = 'account_index';

/// Aggregate view returned by [AccountStore.snapshot] — handy for the
/// onboarding wizard and the (future) Settings → Server accounts list,
/// so a single round-trip to secure storage produces everything needed
/// to render the UI.
@immutable
class AccountsSnapshot {
  const AccountsSnapshot({required this.accounts, required this.activeUserId});

  /// All accounts the user has ever signed into on this device, oldest
  /// first. Order is the insertion order maintained by [account_index].
  final List<Account> accounts;

  /// Pointer into [accounts]. `null` ⇒ nobody is signed in yet.
  final String? activeUserId;

  Account? get activeAccount {
    final id = activeUserId;
    if (id == null) return null;
    for (final a in accounts) {
      if (a.userId == id) return a;
    }
    return null;
  }

  bool get isEmpty => accounts.isEmpty;
  bool get isNotEmpty => accounts.isNotEmpty;
}

abstract class AccountStore {
  /// Persist [account]. If an account with the same [Account.userId]
  /// already exists, the stored JWT/login are overwritten (e.g. on a
  /// re-auth after the 30-day JWT expired — PRD §9 edge case). The
  /// active-account pointer is updated to [account.userId] iff
  /// [setActive] is true.
  Future<void> upsert(Account account, {bool setActive = true});

  /// Remove the account at [userId] from storage. If it was the active
  /// account, clears the active pointer. Idempotent.
  Future<void> remove(String userId);

  /// Set the active-account pointer. Throws [StateError] if [userId]
  /// is not present in storage (callers should [upsert] first).
  Future<void> setActive(String userId);

  /// Drop only the active pointer; account rows themselves are kept
  /// (so signing back in re-uses the same row). This is the
  /// "Sign out of active account" semantic from PRD §7.8.
  Future<void> clearActive();

  /// Convenience accessor for a single account.
  Future<Account?> read(String userId);

  /// Full read used by the wizard / Settings page.
  Future<AccountsSnapshot> snapshot();
}

/// Production implementation — backed by `flutter_secure_storage`.
class SecureAccountStore implements AccountStore {
  SecureAccountStore({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true),
            );

  final FlutterSecureStorage _storage;

  @override
  Future<void> upsert(Account account, {bool setActive = true}) async {
    await _storage.write(
      key: '$kAccountKeyPrefix${account.userId}',
      value: account.encode(),
    );
    final index = await _readIndex();
    if (!index.contains(account.userId)) {
      index.add(account.userId);
      await _writeIndex(index);
    }
    if (setActive) {
      await _storage.write(key: kActiveAccountKey, value: account.userId);
    }
  }

  @override
  Future<void> remove(String userId) async {
    await _storage.delete(key: '$kAccountKeyPrefix$userId');
    final index = await _readIndex();
    if (index.remove(userId)) {
      await _writeIndex(index);
    }
    final active = await _storage.read(key: kActiveAccountKey);
    if (active == userId) {
      await _storage.delete(key: kActiveAccountKey);
    }
  }

  @override
  Future<void> setActive(String userId) async {
    final existing = await _storage.read(key: '$kAccountKeyPrefix$userId');
    if (existing == null) {
      throw StateError(
        'Cannot activate unknown account "$userId" — upsert it first.',
      );
    }
    await _storage.write(key: kActiveAccountKey, value: userId);
  }

  @override
  Future<void> clearActive() => _storage.delete(key: kActiveAccountKey);

  @override
  Future<Account?> read(String userId) async {
    final raw = await _storage.read(key: '$kAccountKeyPrefix$userId');
    if (raw == null) return null;
    return Account.decode(raw);
  }

  @override
  Future<AccountsSnapshot> snapshot() async {
    final index = await _readIndex();
    final accounts = <Account>[];
    final missing = <String>[];
    for (final id in index) {
      final raw = await _storage.read(key: '$kAccountKeyPrefix$id');
      if (raw == null) {
        // Index drift — secure storage lost a row. Prune it.
        missing.add(id);
        continue;
      }
      final acc = Account.decode(raw);
      if (acc != null) {
        accounts.add(acc);
      } else {
        missing.add(id);
      }
    }
    if (missing.isNotEmpty) {
      final pruned = index.where((id) => !missing.contains(id)).toList();
      await _writeIndex(pruned);
    }
    final active = await _storage.read(key: kActiveAccountKey);
    return AccountsSnapshot(
      accounts: accounts,
      activeUserId:
          active != null && accounts.any((a) => a.userId == active) ? active : null,
    );
  }

  Future<List<String>> _readIndex() async {
    final raw = await _storage.read(key: kAccountIndexKey);
    if (raw == null || raw.isEmpty) return <String>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded.whereType<String>().toList();
      }
    } catch (_) {
      // Corrupt index — fall through to empty. Next upsert rewrites it.
    }
    return <String>[];
  }

  Future<void> _writeIndex(List<String> ids) async {
    await _storage.write(key: kAccountIndexKey, value: jsonEncode(ids));
  }
}

/// In-memory implementation for tests. NOT exported via the provider —
/// tests opt in by overriding [accountStoreProvider] with an instance.
class InMemoryAccountStore implements AccountStore {
  final Map<String, Account> _accounts = <String, Account>{};
  final List<String> _order = <String>[];
  String? _active;

  @override
  Future<void> upsert(Account account, {bool setActive = true}) async {
    if (!_accounts.containsKey(account.userId)) {
      _order.add(account.userId);
    }
    _accounts[account.userId] = account;
    if (setActive) _active = account.userId;
  }

  @override
  Future<void> remove(String userId) async {
    _accounts.remove(userId);
    _order.remove(userId);
    if (_active == userId) _active = null;
  }

  @override
  Future<void> setActive(String userId) async {
    if (!_accounts.containsKey(userId)) {
      throw StateError(
        'Cannot activate unknown account "$userId" — upsert it first.',
      );
    }
    _active = userId;
  }

  @override
  Future<void> clearActive() async {
    _active = null;
  }

  @override
  Future<Account?> read(String userId) async => _accounts[userId];

  @override
  Future<AccountsSnapshot> snapshot() async {
    final list = <Account>[
      for (final id in _order)
        if (_accounts[id] != null) _accounts[id]!,
    ];
    return AccountsSnapshot(
      accounts: list,
      activeUserId: _active != null && _accounts.containsKey(_active) ? _active : null,
    );
  }
}

/// Riverpod-injectable singleton. Tests override with
/// `accountStoreProvider.overrideWithValue(InMemoryAccountStore())`.
final accountStoreProvider =
    Provider<AccountStore>((ref) => SecureAccountStore());
