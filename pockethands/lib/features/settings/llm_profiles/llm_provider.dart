// Provider type model for the "Add LLM provider" flow (PRD POCKETHANDS
// LLM Profiles overhaul, T-LP-2 / AC-1 / AC-2; extended by the Free Cloud
// Models BYO-key PRD T-F1 / T-F2).
//
// This is a Flutter-only enum + static template list. NOTHING here is
// plumbed into the server: the server still receives the same
// `{model, base_url, api_key}` triple it always has (PRD §3.1 / §2). The
// templates only decide (a) the canonical base URL we pre-fill, (b)
// which discovery adapter the picker uses, (c) where to send the user to
// find their key, and (d) free-tier framing (badge + honest caveat copy).
// Base URLs verified 2026-06-06 against each vendor's OpenAI-compatible
// endpoint (PRD §4). NO operator key is ever bundled — BYO-key only.

import 'package:flutter/material.dart';

/// First-class providers surfaced on the provider-picker screen.
///
/// [otherCompatible] is the catch-all for any OpenAI-compatible
/// endpoint (LiteLLM proxies, vLLM, LM Studio, Ollama, …).
///
/// The free BYO-key providers (Groq, Cerebras, NVIDIA NIM, OpenCode Zen)
/// were added in the Free Cloud Models PRD (T-F1); Google + OpenRouter
/// already existed and are also free-tier.
enum LlmProvider {
  anthropic,
  openai,
  google,
  openrouter,
  groq,
  cerebras,
  nvidiaNim,
  opencodeZen,
  otherCompatible;

  /// Snake-case identifier used as the `{providerId}` route path
  /// segment (e.g. `/settings/profiles/new/byok/other_compatible`).
  String get routeId => switch (this) {
        LlmProvider.otherCompatible => 'other_compatible',
        LlmProvider.nvidiaNim => 'nvidia_nim',
        LlmProvider.opencodeZen => 'opencode_zen',
        _ => name,
      };

  /// Inverse of [routeId]; throws [ArgumentError] on an unknown id.
  static LlmProvider fromRouteId(String id) => switch (id) {
        'anthropic' => LlmProvider.anthropic,
        'openai' => LlmProvider.openai,
        'google' => LlmProvider.google,
        'openrouter' => LlmProvider.openrouter,
        'groq' => LlmProvider.groq,
        'cerebras' => LlmProvider.cerebras,
        'nvidia_nim' => LlmProvider.nvidiaNim,
        'opencode_zen' => LlmProvider.opencodeZen,
        'other_compatible' => LlmProvider.otherCompatible,
        _ =>
          throw ArgumentError.value(id, 'id', 'Unknown LlmProvider routeId'),
      };

  /// Visual grouping on the provider picker (PRD §4 / T-F2). Determines
  /// which labelled section the tile renders under.
  LlmProviderGroup get group => switch (this) {
        LlmProvider.groq ||
        LlmProvider.openrouter ||
        LlmProvider.google ||
        LlmProvider.cerebras ||
        LlmProvider.nvidiaNim ||
        LlmProvider.opencodeZen =>
          LlmProviderGroup.byoKeyFree,
        LlmProvider.anthropic ||
        LlmProvider.openai =>
          LlmProviderGroup.premiumFrontier,
        LlmProvider.otherCompatible => LlmProviderGroup.compatible,
      };
}

/// The three labelled sections of the provider picker, in display order
/// (PRD §4 / T-F2): free BYO-key options first, then premium frontier,
/// then the OpenAI-compatible / local-network catch-all.
enum LlmProviderGroup {
  byoKeyFree,
  premiumFrontier,
  compatible;

  /// Section header text shown above the group's tiles.
  String get title => switch (this) {
        LlmProviderGroup.byoKeyFree =>
          'Bring your own key — free options available',
        LlmProviderGroup.premiumFrontier => 'Premium frontier (your key)',
        LlmProviderGroup.compatible =>
          'Any OpenAI-compatible / local endpoint',
      };
}

/// Static metadata for one provider tile on the picker + its BYOK form.
@immutable
class LlmProviderTemplate {
  const LlmProviderTemplate({
    required this.provider,
    required this.displayName,
    required this.defaultBaseUrl,
    required this.keyHelpUrl,
    required this.icon,
    required this.description,
    this.freeTier = false,
    this.caveat = '',
    this.defaultModelId = '',
  });

  final LlmProvider provider;

  /// Tile + AppBar title text (e.g. "Anthropic").
  final String displayName;

  /// Canonical base URL pre-filled in the form. Empty for
  /// [LlmProvider.otherCompatible] (the user must supply their own).
  final String defaultBaseUrl;

  /// Provider's key-management page, linked from the API-key field's
  /// helper text. Empty when the provider has no canonical page.
  final String keyHelpUrl;

  /// Material icon shown as the tile leading widget.
  final IconData icon;

  /// One-line subtitle on the picker tile.
  final String description;

  /// True when the provider offers a usable free tier (BYO-key). Free
  /// providers get a "Free" badge + the "get a key in ~60s" wizard (T-F3).
  final bool freeTier;

  /// Short, honest one-liner about the free tier's limits — rotation,
  /// rate-limits, or (Gemini) prompt-training (PRD §4 / G6). Required for
  /// every [freeTier] provider: this is both UX and legal cover. Empty for
  /// non-free providers.
  final String caveat;

  /// A sensible, tool-capable default model id pre-selected by the key
  /// wizard (T-F3). The user can still pick any discovered model. Kept in
  /// data because vendor rosters drift (PRD §4). Empty where there is no
  /// curated default (the user must discover/type one).
  final String defaultModelId;
}

/// The built-in provider templates (PRD §0.2 / AC-2; extended T-F1), one
/// per [LlmProvider] value and in enum declaration order. Picker ordering
/// + grouping is a separate display concern — see [kProviderPickerOrder].
const List<LlmProviderTemplate> kBuiltInProviders = <LlmProviderTemplate>[
  LlmProviderTemplate(
    provider: LlmProvider.anthropic,
    displayName: 'Anthropic',
    defaultBaseUrl: 'https://api.anthropic.com',
    keyHelpUrl: 'https://console.anthropic.com/settings/keys',
    icon: Icons.auto_awesome,
    description: 'Claude models — Console API key',
  ),
  LlmProviderTemplate(
    provider: LlmProvider.openai,
    displayName: 'OpenAI',
    defaultBaseUrl: 'https://api.openai.com/v1',
    keyHelpUrl: 'https://platform.openai.com/api-keys',
    icon: Icons.hub,
    description: 'GPT models — OpenAI API key',
  ),
  LlmProviderTemplate(
    provider: LlmProvider.google,
    displayName: 'Google Gemini',
    defaultBaseUrl: 'https://generativelanguage.googleapis.com',
    keyHelpUrl: 'https://aistudio.google.com/apikey',
    icon: Icons.diamond_outlined,
    description: 'Gemini models — Google AI Studio key',
    freeTier: true,
    caveat: 'Free tier — Google may use your prompts to improve their models.',
    defaultModelId: 'gemini-2.0-flash',
  ),
  LlmProviderTemplate(
    provider: LlmProvider.openrouter,
    displayName: 'OpenRouter',
    defaultBaseUrl: 'https://openrouter.ai/api/v1',
    keyHelpUrl: 'https://openrouter.ai/keys',
    icon: Icons.router_outlined,
    description: 'Hundreds of models via one key',
    freeTier: true,
    caveat: 'Free `:free` models rotate and are rate-limited '
        '(~200 requests/day unfunded).',
    defaultModelId: 'meta-llama/llama-3.3-70b-instruct:free',
  ),
  LlmProviderTemplate(
    provider: LlmProvider.groq,
    displayName: 'Groq',
    defaultBaseUrl: 'https://api.groq.com/openai/v1',
    keyHelpUrl: 'https://console.groq.com/keys',
    icon: Icons.bolt,
    description: 'Fast Llama/Qwen/gpt-oss — free Groq key',
    freeTier: true,
    caveat: 'Free, no card — but rate limits are shared across your key\'s '
        'org and may 429 under load.',
    defaultModelId: 'llama-3.3-70b-versatile',
  ),
  LlmProviderTemplate(
    provider: LlmProvider.cerebras,
    displayName: 'Cerebras',
    defaultBaseUrl: 'https://api.cerebras.ai/v1',
    keyHelpUrl: 'https://cloud.cerebras.ai/',
    icon: Icons.speed,
    description: 'Very fast Llama/Qwen — free dev key',
    freeTier: true,
    caveat: 'Free developer tier — fast, with per-account rate limits.',
    defaultModelId: 'llama-3.3-70b',
  ),
  LlmProviderTemplate(
    provider: LlmProvider.nvidiaNim,
    displayName: 'NVIDIA NIM',
    defaultBaseUrl: 'https://integrate.api.nvidia.com/v1',
    keyHelpUrl: 'https://build.nvidia.com/',
    icon: Icons.memory,
    description: 'Kimi/DeepSeek/Qwen — free NVIDIA key',
    freeTier: true,
    caveat: 'Free trial credits — limited; hosts Kimi/DeepSeek/Qwen.',
    defaultModelId: 'meta/llama-3.3-70b-instruct',
  ),
  LlmProviderTemplate(
    provider: LlmProvider.opencodeZen,
    displayName: 'OpenCode Zen',
    defaultBaseUrl: 'https://opencode.ai/zen/v1',
    keyHelpUrl: 'https://opencode.ai/',
    icon: Icons.spa_outlined,
    description: 'Rotating free models — OpenCode Zen key',
    freeTier: true,
    caveat: 'Free models rotate and may disappear without notice.',
    defaultModelId: 'deepseek-v4-flash-free',
  ),
  LlmProviderTemplate(
    provider: LlmProvider.otherCompatible,
    displayName: 'Other (OpenAI-compatible)',
    defaultBaseUrl: '',
    keyHelpUrl: '',
    icon: Icons.dns_outlined,
    description: 'Any OpenAI-compatible endpoint',
  ),
];

/// Provider order for the picker (PRD §4 / T-F2): free BYO-key group first
/// (Groq, OpenRouter, Gemini, Cerebras, NVIDIA NIM, OpenCode Zen), then the
/// premium frontier (Anthropic, OpenAI), then the OpenAI-compatible / local
/// catch-all. The picker walks [LlmProviderGroup.values] in order and, within
/// each group, renders providers in the order they appear here.
const List<LlmProvider> kProviderPickerOrder = <LlmProvider>[
  LlmProvider.groq,
  LlmProvider.openrouter,
  LlmProvider.google,
  LlmProvider.cerebras,
  LlmProvider.nvidiaNim,
  LlmProvider.opencodeZen,
  LlmProvider.anthropic,
  LlmProvider.openai,
  LlmProvider.otherCompatible,
];

/// The template for [provider] from [kBuiltInProviders].
LlmProviderTemplate templateFor(LlmProvider provider) =>
    kBuiltInProviders.firstWhere((t) => t.provider == provider);
