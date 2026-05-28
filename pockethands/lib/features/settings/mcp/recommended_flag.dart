// Client-side feature flag gating the "Browse recommended" affordance on the
// "My MCP servers" screen (McpGlobalScreen) and, transitively, the Recommended
// MCPs screen entry point — POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED §AC-7.
//
// WHY this exists: tapping a Recommended preset's "Install" calls
// `POST /api/users/me/mcp_opt_ins/{name}`. Until the isolation PRD's Phase 4
// (per-user reconciler, behind `OH_PER_USER_RECONCILER_ENABLED`) is LIVE on the
// production WSL host, that opt-in still creates a SHARED container — the exact
// multi-tenant leak this PRD is removing. So we keep the Recommended screen in
// code (admins can deep-link `/settings/mcp/recommended`) but hide the UI entry
// point from ordinary users until the reconciler is verified.
//
// FLIP TO `true` ONLY AFTER:
//   1. POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md Phase 4 has landed, AND
//   2. `OH_PER_USER_RECONCILER_ENABLED=1` is verified live on the prod WSL host.
// Joseph owns this rollout decision.
const bool kRecommendedMcpsEnabled = false;
