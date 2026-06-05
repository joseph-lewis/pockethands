// Offline-Ask PRD §T-L5 (sub-step c2) — the UNIFIED model picker + lane badges.
//
// PRD T-L5 requires downloaded local models to appear in the SAME selector as
// cloud models, each carrying an explicit lane badge — 🟢 "Local" (on-device,
// read-only) vs ☁️ "Cloud" — and the per-chat model badge to reflect the chat's
// lane. This file owns the PURE, presentation-only widgets for that:
//
//   - [LaneBadge]      — the 🟢 Local / ☁️ Cloud chip (reused by the picker rows
//                        AND the per-chat model badge).
//   - [ModelPickerEntry] — one selectable row (cloud profile OR local model).
//   - [UnifiedModelPicker] — the grouped list (Cloud + On-device sections).
//   - [localProfileFromEntry] — binds a selected local entry to a `local`
//                        [LlmProfile] (kind=local, localModelId set).
//
// Deliberately pure: no Riverpod / drift / network / native-engine dependency,
// so it is fully widget-testable now (mirrors how `offline_toggle_tile.dart`
// keeps drift out of the widget). The actual `chat_screen` wiring — making a
// local selection ROUTE on-device via `applyProfileSelection` — stays in T-L5c
// because it needs the native engine (T-L5b). This slice only builds the
// SELECTION surface + badges and binds the profile object.
import 'package:flutter/material.dart';

import '../conversations/profiles_service.dart';
import 'model_catalog.dart';

/// Which lane an entry / chat dispatches through — the discriminator the badge
/// renders. Mirrors [ProfileKind] (server ⇒ Cloud, local ⇒ on-device read-only).
extension LaneLabel on ProfileKind {
  /// Short badge label: "Local" for on-device, "Cloud" for server.
  String get laneLabel => this == ProfileKind.local ? 'Local' : 'Cloud';

  /// Leading glyph per PRD T-L5: 🟢 on-device, ☁️ cloud.
  String get laneGlyph => this == ProfileKind.local ? '🟢' : '☁️';
}

/// The 🟢 Local / ☁️ Cloud chip. Used both on each picker row and on the
/// per-chat model badge so a chat always shows which lane it uses.
class LaneBadge extends StatelessWidget {
  const LaneBadge({super.key, required this.kind});

  final ProfileKind kind;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isLocal = kind == ProfileKind.local;
    // On-device gets the success-ish tertiary tone; cloud gets the neutral
    // secondary tone, so the lanes read distinctly at a glance.
    final bg =
        isLocal ? scheme.tertiaryContainer : scheme.secondaryContainer;
    final fg = isLocal
        ? scheme.onTertiaryContainer
        : scheme.onSecondaryContainer;
    return Container(
      key: ValueKey('lane-badge-${kind.name}'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        '${kind.laneGlyph} ${kind.laneLabel}',
        style: Theme.of(context)
            .textTheme
            .labelSmall
            ?.copyWith(color: fg, fontWeight: FontWeight.w600),
      ),
    );
  }
}

/// One selectable row in the unified picker — either a cloud profile or a
/// downloaded local model. Value-equal so widget tests can match instances.
@immutable
class ModelPickerEntry {
  const ModelPickerEntry({
    required this.id,
    required this.label,
    required this.kind,
    this.sublabel,
  });

  /// For cloud entries this is the profile `name` (the `switch_profile` key);
  /// for local entries it is the downloaded model id (`local_models.id`).
  final String id;

  /// Human-readable primary label shown on the row.
  final String label;

  /// Optional secondary line (model id for cloud, company for local).
  final String? sublabel;

  /// The lane this entry binds to.
  final ProfileKind kind;

  bool get isLocal => kind == ProfileKind.local;

  /// Build a Cloud entry from an existing server [LlmProfile]. Server profiles
  /// from the API are always [ProfileKind.server] — never reclassified here.
  factory ModelPickerEntry.cloud(LlmProfile p) => ModelPickerEntry(
        id: p.name,
        label: p.name,
        sublabel: p.model,
        kind: ProfileKind.server,
      );

  /// Build a Local entry from a downloaded catalog model.
  factory ModelPickerEntry.local(LocalModelInfo m) => ModelPickerEntry(
        id: m.id,
        label: m.displayName,
        sublabel: m.company,
        kind: ProfileKind.local,
      );

  @override
  bool operator ==(Object other) =>
      other is ModelPickerEntry &&
      other.id == id &&
      other.label == label &&
      other.sublabel == sublabel &&
      other.kind == kind;

  @override
  int get hashCode => Object.hash(id, label, sublabel, kind);
}

/// Bind a selected LOCAL [ModelPickerEntry] to a `local` [LlmProfile]
/// (PRD T-L5: "selecting the local one binds a `local` profile"). The model id
/// is stored both as the LiteLLM-style `model` (for display) and as
/// [LlmProfile.localModelId] (the routing key consumed by `resolveChatLane`).
LlmProfile localProfileFromEntry(ModelPickerEntry entry) {
  assert(entry.isLocal, 'localProfileFromEntry called on a cloud entry');
  return LlmProfile(
    name: entry.label,
    model: entry.id,
    kind: ProfileKind.local,
    localModelId: entry.id,
  );
}

/// The unified model picker: cloud profiles AND downloaded local models in one
/// list, grouped by lane, each row badged 🟢 Local / ☁️ Cloud. Switching
/// between a cloud and a local model is one tap. Pure presentation — the caller
/// supplies the entries and handles selection (`onSelected`).
class UnifiedModelPicker extends StatelessWidget {
  const UnifiedModelPicker({
    super.key,
    required this.entries,
    required this.onSelected,
    this.selectedId,
  });

  /// All selectable entries (any mix of cloud + local, any order).
  final List<ModelPickerEntry> entries;

  /// Currently-selected entry id (check-marked). Null ⇒ nothing selected.
  final String? selectedId;

  /// Called with the tapped entry. The caller decides routing (the on-device
  /// wiring lands in T-L5c once the native engine exists).
  final ValueChanged<ModelPickerEntry> onSelected;

  @override
  Widget build(BuildContext context) {
    final cloud = entries.where((e) => !e.isLocal).toList(growable: false);
    final local = entries.where((e) => e.isLocal).toList(growable: false);

    return ListView(
      key: const ValueKey('unified-model-picker'),
      shrinkWrap: true,
      children: [
        if (cloud.isNotEmpty) ...[
          const _SectionHeader('Cloud'),
          for (final e in cloud) _row(context, e),
        ],
        if (local.isNotEmpty) ...[
          const _SectionHeader('On-device (read-only)'),
          for (final e in local) _row(context, e),
        ],
      ],
    );
  }

  Widget _row(BuildContext context, ModelPickerEntry e) {
    final selected = e.id == selectedId && (selectedId != null);
    return ListTile(
      key: ValueKey('model-entry-${e.kind.name}-${e.id}'),
      title: Text(e.label),
      subtitle: e.sublabel == null ? null : Text(e.sublabel!),
      leading: selected
          ? const Icon(Icons.check, key: ValueKey('model-entry-selected'))
          : const SizedBox(width: 24),
      trailing: LaneBadge(kind: e.kind),
      selected: selected,
      onTap: () => onSelected(e),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: Theme.of(context).colorScheme.primary,
              fontWeight: FontWeight.w700,
            ),
      ),
    );
  }
}
