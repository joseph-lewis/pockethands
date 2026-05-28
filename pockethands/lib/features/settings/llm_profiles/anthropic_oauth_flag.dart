// Feature flag gating the "Sign in with Anthropic Console" OAuth button
// (PRD POCKETHANDS LLM Profiles overhaul, T-LP-9 / AC-9 / §3.2).
//
// Default `false`: until the human owner registers a real Anthropic
// Console OAuth client (runbook in `anthropic_oauth_service.dart` §3.5) and
// pastes the issued `client_id` over the `TODO_REGISTER_WITH_ANTHROPIC`
// placeholder, the Anthropic provider tile shows ONLY the "Paste API key"
// sub-option (T-LP-10 wires the tile). This mirrors the
// `kRecommendedMcpsEnabled` pattern from the previous PRD.
//
// The flag doubles as a kill-switch: if Anthropic restricts Console OAuth
// the way it restricted subscription OAuth (PRD §0.1), flip this back to
// `false` and the feature disappears next release without ripping out code.
const bool kAnthropicConsoleOauthEnabled = false;
