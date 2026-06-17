import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

String branchDefaultRepoKey({required String provider, required String repoFullName}) {
  return '${provider.trim()}/${repoFullName.trim()}'.toLowerCase();
}

String _prefsKey(String repoKey) => 'branch_default_${repoKey.toLowerCase()}';

class BranchDefaultNotifier extends StateNotifier<String?> {
  BranchDefaultNotifier(this.repoKey) : super(null) {
    _load();
  }

  final String repoKey;

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    state = prefs.getString(_prefsKey(repoKey));
  }

  Future<void> set(String? branch) async {
    final trimmed = branch?.trim();
    final prefs = await SharedPreferences.getInstance();
    if (trimmed == null || trimmed.isEmpty) {
      await prefs.remove(_prefsKey(repoKey));
      state = null;
      return;
    }
    await prefs.setString(_prefsKey(repoKey), trimmed);
    state = trimmed;
  }
}

final perProjectDefaultBranchProvider =
    StateNotifierProvider.family<BranchDefaultNotifier, String?, String>(
  (ref, repoKey) => BranchDefaultNotifier(repoKey),
);
