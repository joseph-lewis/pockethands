// Provider type model for the "Add LLM provider" flow (PRD POCKETHANDS
// LLM Profiles overhaul, T-LP-2 / AC-1 / AC-2).
//
// This is a Flutter-only enum + static template list. NOTHING here is
// plumbed into the server: the server still receives the same
// `{model, base_url, api_key}` triple it always has (PRD §3.1). The
// templates only decide (a) the canonical base URL we pre-fill, (b)
// which discovery adapter the picker uses, and (c) where to send the
// user to find their key. Base URLs verified 2026-05-27 (PRD §0.2).

import 'package:flutter/material.dart';

/// First-class providers surfaced on the provider-picker screen.
///
/// [otherCompatible] is the catch-all for any OpenAI-compatible
/// endpoint (LiteLLM proxies, vLLM, LM Studio, Ollama, …).
enum LlmProvider {
  anthropic,
  openai,
  google,
  openrouter,
  otherCompatible;

  /// Snake-case identifier used as the `{providerId}` route path
  /// segment (e.g. `/settings/profiles/new/byok/other_compatible`).
  String get routeId => switch (this) {
        LlmProvider.otherCompatible => 'other_compatible',
        _ => name,
      };

  /// Inverse of [routeId]; throws [ArgumentError] on an unknown id.
  static LlmProvider fromRouteId(String id) => switch (id) {
        'anthropic' => LlmProvider.anthropic,
        'openai' => LlmProvider.openai,
        'google' => LlmProvider.google,
        'openrouter' => LlmProvider.openrouter,
        'other_compatible' => LlmProvider.otherCompatible,
        _ =>
          throw ArgumentError.value(id, 'id', 'Unknown LlmProvider routeId'),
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
}

/// The five built-in provider templates (PRD §0.2 / AC-2), one per
/// [LlmProvider] value and in enum declaration order.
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
  ),
  LlmProviderTemplate(
    provider: LlmProvider.openrouter,
    displayName: 'OpenRouter',
    defaultBaseUrl: 'https://openrouter.ai/api/v1',
    keyHelpUrl: 'https://openrouter.ai/keys',
    icon: Icons.router_outlined,
    description: 'Hundreds of models via one key',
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
