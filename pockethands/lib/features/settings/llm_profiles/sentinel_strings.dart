// User-facing copy for the "About Sentinel" explainer — split out of the
// widget so localisation can pick these up later. Pure string constants; no
// widgets, no imports, no logic.
//
// Added by the "Explain what Sentinel is" PRD (info button + copy). Mirrors
// the `KnowledgeHealthStrings` convention (private const ctor, pure constants)
// so there is a single seam for a future `AppLocalizations` migration.

/// Static copy referenced by the Sentinel info affordance on the LLM Profiles
/// screen. A bare holder class (private const ctor) keeps the names grouped +
/// greppable and gives a single seam for a future localisation migration.
///
/// The three core ideas the copy MUST preserve (PRD §3.2): Sentinel is an
/// *independent* reviewer that uses a *separate/different model* and so can
/// *catch mistakes the agent missed*. The reviewer name "Sentinel" is kept
/// as-is — the goal is to EXPLAIN the name, not rename it.
class SentinelStrings {
  const SentinelStrings._();

  /// Tooltip on the compact info icon next to the Sentinel model tile.
  static const String infoIconTooltip = 'What is Sentinel?';

  /// Title of the explanation dialog.
  static const String infoTitle = 'About Sentinel';

  /// First paragraph — what Sentinel is and why it can catch what the agent
  /// missed (independent + separate model).
  static const String infoParagraph1 =
      'Sentinel is an independent code reviewer. After the GoCode agent makes '
      'changes, Sentinel reviews them using a separate AI model — a genuine '
      'second opinion that can catch mistakes the agent itself might miss.';

  /// Second paragraph — why the separate model picker exists; advisory; a
  /// GoCode quality feature.
  static const String infoParagraph2 =
      "That's why you can choose Sentinel's model here: a different model "
      'gives a more independent review. Sentinel is advisory — you always '
      'have the final say — and it is one of the quality features that sets '
      'GoCode apart.';

  /// Button that dismisses the info dialog.
  static const String infoDismiss = 'Got it';
}
