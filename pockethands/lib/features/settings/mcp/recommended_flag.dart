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
//
// FLIPPED 2026-06-01 (Ralph iter-008, GLOBAL_MCP_OPTIN PRD §4 / AC-6): the §2
// isolation acceptance gate (AC-GATE) is GREEN — AC-4 confirmed the prod
// reconciler tick sees users_scanned=2 and catalog_entries=6 with zero skips,
// and AC-5 confirmed two users opting into the same MCP get TWO distinct
// per-user containers (opt-out removes both, no shared container). With the
// per-user reconciler functionally live, exposing "Browse recommended" no
// longer risks the cross-user container leak AGENTS.md rule #3 forbids.
// PRD: .ralph/prd.md ("Enable the Global 'Recommended MCPs' Opt-in/Opt-out Screen").
const bool kRecommendedMcpsEnabled = true; // was false — flipped per §2 AC-GATE green
