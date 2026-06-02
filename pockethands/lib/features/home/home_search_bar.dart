// Home search bar (GOCODE_HOME_UX §3.1).
//
// Tracker line:
//   "Typing in the search bar filters chats AND projects locally (fuzzy)."
//
// This iteration ships the LOCAL search surface: a single text field at
// the top of the home body whose query is published through
// [homeSearchQueryProvider]. The body (see `home_body.dart`) watches that
// provider and, while the query is non-empty, swaps the normal "recent
// chats + projects" content for the locally fuzzy-filtered results
// (`HomeSearchService` in `lib/services/home_search_service.dart`).
//
// Deliberately NOT in this iteration (later tracker tasks):
//   - the 600ms debounced AI fallback (§3.3),
//   - auto-navigate-on-confident-match (§3.3) + no-results snackbar (§3.5),
//   - the chats-only / projects-only filter chips (§3.6).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The current home search query (trimmed-as-typed, raw text). Empty
/// string means "not searching" — the home body then renders its normal
/// content. Kept as a plain in-memory [StateProvider] because the query is
/// session-scoped and never persisted (it resets when the app restarts).
final homeSearchQueryProvider = StateProvider<String>((ref) => '');

/// The text field that drives [homeSearchQueryProvider]. A trailing clear
/// button resets the query (and so restores the normal home content). The
/// field self-syncs from the provider on build so a programmatic clear
/// elsewhere keeps the visible text in step.
class HomeSearchBar extends ConsumerStatefulWidget {
  const HomeSearchBar({super.key});

  /// Stable key for widget tests / golden lookups.
  static const fieldKey = ValueKey('home-search-field');

  @override
  ConsumerState<HomeSearchBar> createState() => _HomeSearchBarState();
}

class _HomeSearchBarState extends ConsumerState<HomeSearchBar> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller =
        TextEditingController(text: ref.read(homeSearchQueryProvider));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    ref.read(homeSearchQueryProvider.notifier).state = value;
  }

  void _clear() {
    _controller.clear();
    ref.read(homeSearchQueryProvider.notifier).state = '';
  }

  @override
  Widget build(BuildContext context) {
    // Reflect any external reset of the query back into the field without
    // fighting the user's in-progress typing.
    final query = ref.watch(homeSearchQueryProvider);
    if (query.isEmpty && _controller.text.isNotEmpty) {
      _controller.clear();
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: TextField(
        key: HomeSearchBar.fieldKey,
        controller: _controller,
        onChanged: _onChanged,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: 'Search chats and projects',
          prefixIcon: const Icon(Icons.search),
          suffixIcon: query.isEmpty
              ? null
              : IconButton(
                  key: const ValueKey('home-search-clear'),
                  icon: const Icon(Icons.close),
                  tooltip: 'Clear search',
                  onPressed: _clear,
                ),
          isDense: true,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(28),
          ),
        ),
      ),
    );
  }
}
