// User-facing copy for the Knowledge Store Health screen — split out of
// the widget so localisation can pick these up later (PRD §5.B.3). Pure
// string constants; no widgets, no imports, no logic.
//
// Added by the Knowledge Store Health Fix PRD (T-KH-F2, 2026-05-27).

/// Static copy referenced by `knowledge_health_screen.dart`. A bare
/// holder class (private const ctor) keeps the names grouped + greppable
/// and gives a single seam for a future `AppLocalizations` migration.
class KnowledgeHealthStrings {
  const KnowledgeHealthStrings._();

  // ── Chip labels (PRD §1.5, §5.B) ────────────────────────────────────
  /// Obsidian `local_only` chip text — the by-design, non-alarming state.
  static const String obsidianLocalOnlyChip = 'local-only';

  /// Shared chip text for an unknown Obsidian mode OR an undetected
  /// MemPalace schema — yellow, "the data may exist; look closer".
  static const String needsAttentionChip = 'needs attention';

  // ── Obsidian local-only body copy (PRD §1.5) ────────────────────────
  /// Secondary line under the server-provided `summary` in local-only mode.
  static const String obsidianLocalOnlySecondary =
      'This is intentional — your vault never leaves your Mac.';

  /// Fallback primary line when the server omitted `summary` (defensive;
  /// a real v2 `local_only` response always sends one).
  static const String obsidianLocalOnlyFallback =
      'Obsidian vault lives on your Mac (not on the OpenHands server).';

  // ── MemPalace "how to fix" tooltip (PRD §1.5 — verbatim) ─────────────
  /// Shown as a tooltip when the server could not detect a MemPalace
  /// schema. Copy is verbatim per PRD §1.5.
  static const String mempalaceHowToFix =
      'On the Mac, run: mempalace mine <project> --wing '
      '<project-name-lowercased>. The server will pick up the new DB on '
      'its next health-check.';

  /// The visible affordance the [mempalaceHowToFix] tooltip hangs off.
  static const String howToFixLabel = 'How to fix';

  // ── Info-icon dialogs (2 paragraphs each, PRD §5.B.3) ────────────────
  static const String infoIconTooltip = 'About this check';

  static const String obsidianInfoTitle = 'About the Obsidian check';
  static const String obsidianInfoParagraph1 =
      'Your Obsidian vault lives on your Mac, not on the OpenHands server. '
      'In "local-only" mode the server never reads or copies your notes, so '
      'this card is informational — not a health alarm.';
  static const String obsidianInfoParagraph2 =
      'This is by design: it keeps personal notes private and leaves nothing '
      'for an attacker to exfiltrate if the server is ever compromised. Keep '
      'your local copy fresh with the Mac sync job; the server intentionally '
      'does not mirror it.';

  static const String mempalaceInfoTitle = 'About the MemPalace check';
  static const String mempalaceInfoParagraph1 =
      'MemPalace is the shared semantic memory mined from your projects. The '
      'server opens its SQLite database read-only and reports how many '
      'drawers it holds and how recently it was updated.';
  static const String mempalaceInfoParagraph2 =
      'Green means it was refreshed within the last 36 hours. Yellow means it '
      'is getting stale, or the server could not identify the database. Red '
      'means it has not been mined in over a week — run a mining pass on the '
      'Mac to refresh it.';

  /// Button that dismisses an info dialog.
  static const String infoDialogDismiss = 'Got it';
}
