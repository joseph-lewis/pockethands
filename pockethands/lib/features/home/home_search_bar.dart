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
// This iteration also ships the §3.6 scope filter chips ([_ScopeChips]):
// a "Chats" / "Projects" pair, shown below the field only while the bar has
// text, that narrows the search to one kind. State lives in
// [homeSearchScopeProvider] (in-memory, reset to "both" each time the bar
// re-opens — see [_HomeSearchBarState.build]).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The current home search query (trimmed-as-typed, raw text). Empty
/// string means "not searching" — the home body then renders its normal
/// content. Kept as a plain in-memory [StateProvider] because the query is
/// session-scoped and never persisted (it resets when the app restarts).
final homeSearchQueryProvider = StateProvider<String>((ref) => '');

/// GOCODE_HOME_UX §3.6: which result kinds the search includes. Both flags
/// default to `true` (search everything); deselecting one narrows the
/// search to chats-only or projects-only. In-memory only — never persisted
/// — and reset to "both selected" each time the search bar re-opens (i.e.
/// when the query transitions back to empty; see
/// [_HomeSearchBarState.build]).
typedef HomeSearchScope = ({bool chats, bool projects});

/// The default (and reset) scope — both kinds included.
const HomeSearchScope kHomeSearchScopeAll = (chats: true, projects: true);

final homeSearchScopeProvider =
    StateProvider<HomeSearchScope>((ref) => kHomeSearchScopeAll);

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
    // GOCODE_HOME_UX §3.6: the scope chips reset to "both selected" each
    // time the bar re-opens. The bar is always mounted, so "re-open" means
    // the query transitions back to empty (cleared) — at that point we drop
    // any prior chats-only / projects-only narrowing so the next search
    // starts fresh. Done in a listen (fires outside build) to avoid mutating
    // a provider during the build pass.
    ref.listen<String>(homeSearchQueryProvider, (prev, next) {
      final wasOpen = (prev ?? '').trim().isNotEmpty;
      if (wasOpen && next.trim().isEmpty) {
        ref.read(homeSearchScopeProvider.notifier).state = kHomeSearchScopeAll;
      }
    });

    // Reflect any external reset of the query back into the field without
    // fighting the user's in-progress typing.
    final query = ref.watch(homeSearchQueryProvider);
    if (query.isEmpty && _controller.text.isNotEmpty) {
      _controller.clear();
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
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
        ),
        // §3.6: the scope chips appear only when the bar has text.
        if (query.trim().isNotEmpty) const _ScopeChips(),
      ],
    );
  }
}

/// GOCODE_HOME_UX §3.6: the "Chats" / "Projects" filter chips shown below
/// the search field. Deselecting a chip narrows the search to the other
/// kind; the last selected chip cannot be deselected (at least one kind is
/// always searched). Backed by [homeSearchScopeProvider].
class _ScopeChips extends ConsumerWidget {
  const _ScopeChips();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scope = ref.watch(homeSearchScopeProvider);

    // Flip one flag, but never let both end up off — a search with no scope
    // would always return nothing. Tapping the only-selected chip is a no-op.
    void toggleChats() {
      final next = (chats: !scope.chats, projects: scope.projects);
      if (!next.chats && !next.projects) return;
      ref.read(homeSearchScopeProvider.notifier).state = next;
    }

    void toggleProjects() {
      final next = (chats: scope.chats, projects: !scope.projects);
      if (!next.chats && !next.projects) return;
      ref.read(homeSearchScopeProvider.notifier).state = next;
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Wrap(
          spacing: 8,
          children: [
            FilterChip(
              key: const ValueKey('home-search-chip-chats'),
              label: const Text('Chats'),
              selected: scope.chats,
              onSelected: (_) => toggleChats(),
              visualDensity: VisualDensity.compact,
            ),
            FilterChip(
              key: const ValueKey('home-search-chip-projects'),
              label: const Text('Projects'),
              selected: scope.projects,
              onSelected: (_) => toggleProjects(),
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ),
    );
  }
}
