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
  /// Obsidian private-vault chip text — the by-design, non-alarming state.
  static const String obsidianLocalOnlyChip = 'private';

  /// Shared chip text for an unknown Obsidian mode OR an undetected
  /// MemPalace schema — yellow, "the data may exist; look closer".
  static const String needsAttentionChip = 'needs attention';

  // ── Obsidian private-vault body copy (PRD §1.5, T-7) ─────────────────
  /// Secondary line under the server-provided `summary`.
  static const String obsidianLocalOnlySecondary =
      'This is intentional - your private vault stays isolated to your '
      'account.';

  /// Fallback primary line when the server omitted `summary` (defensive).
  static const String obsidianLocalOnlyFallback =
      'Your private knowledge vault. The GoCode agent can search it '
      'and add notes any time.';

  // ── MemPalace "how to fix" tooltip (PRD §1.5, T-7) ───────────────────
  /// Shown as a tooltip when the server could not detect a MemPalace
  /// schema. Mining is automatic (T-9), so the fix needs no user action.
  static const String mempalaceHowToFix =
      'It refreshes automatically after your next session - no action '
      'needed.';

  /// The visible affordance the [mempalaceHowToFix] tooltip hangs off.
  static const String howToFixLabel = 'How to fix';

  // ── Info-icon dialogs (2 paragraphs each, PRD §5.B.3) ────────────────
  static const String infoIconTooltip = 'About this check';

  static const String obsidianInfoTitle = 'About the Obsidian check';
  static const String obsidianInfoParagraph1 =
      'Your private knowledge vault is isolated to your account - only you '
      'and the GoCode agent can read or add to it. This card is '
      'informational, not a health alarm.';
  static const String obsidianInfoParagraph2 =
      'It stays private to you, so there is nothing shared for anyone else '
      'to see. It refreshes automatically in the background - you do not '
      'need to do anything to keep it fresh.';

  static const String mempalaceInfoTitle = 'About the MemPalace check';
  static const String mempalaceInfoParagraph1 =
      'MemPalace is the semantic memory of your past sessions and code, '
      'private to your account. The GoCode agent recalls it '
      'automatically and reports how many drawers it holds and how recently '
      'it was updated.';
  static const String mempalaceInfoParagraph2 =
      'Green means it was refreshed within the last 36 hours. Yellow means '
      'it is getting stale, or the database could not be identified. Red '
      'means it has not refreshed in over a week - it catches up '
      'automatically after your next session.';

  /// Button that dismisses an info dialog.
  static const String infoDialogDismiss = 'Got it';

  // ── Opt-out / manage affordance (T21) ────────────────────────────────
  /// Label on the per-card "Manage" link that deep-links to the MCP
  /// opt-in/opt-out screen ([GlobalMcpsScreen]).
  static const String manageIntegrationLabel = 'Manage';

  /// Tooltip for the per-card Manage link.
  static const String manageIntegrationTooltip =
      'Turn this integration on or off for your account';

  /// One-line clarification (T21c) distinguishing what this screen reports
  /// (server reachability + freshness) from a per-user opt-in state. Prevents
  /// users reading a red/yellow store as "I turned it off".
  static const String reachabilityVsOptInNote =
      'This shows each store\'s server reachability and freshness - not '
      'whether you\'ve turned it on for your account. Tap "Manage" on a card '
      'to opt in or out of any integration.';

  // ── Mine now button (D2.4) ─────────────────────────────────────────
  /// Button label on the MemPalace card when stale/very-stale.
  static const String mineNowButton = 'Mine now';

  /// Tooltip for the Mine now button.
  static const String mineNowTooltip = 'Refresh MemPalace immediately';

  /// Message shown while a mine is in progress.
  static const String miningInProgress = 'Mining…';

  /// Success message shown after a mine completes.
  static const String miningSuccess = 'MemPalace refreshed';

  /// Generic error prefix for mining failures.
  static const String miningFailed = 'Mining failed:';

  /// Error message when MemPalace is not installed.
  static const String miningNotInstalled =
      'MemPalace is not installed. Tap "Manage" to install it.';
}