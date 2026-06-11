#!/usr/bin/env python3
"""Build-time smoke check for PocketHands patches v72 (agent-config sync fix).

Run INSIDE the pockethands-openhands image during the build, e.g.:

    RUN python3 /tmp/smoke_check_v72.py

Pure stdlib + the openhands modules under test. Verifies the v72 contract:

  1. core's import entry points are async (the v71 journal bug —
     "'coroutine' object has no attribute 'load'" — came from sync call
     sites around the async FileSettingsStore API).
  2. SyncRequest carries the new optional `conversation_id` field.
  3. auto_import_router still exposes POST /sync and GET+DELETE
     /last-sync-status.
  4. The auto-import constants gained 'CLAUDE.md' and '.claude/rules'.
  5. import_agent_config_for_conversation exists on the base service (stub)
     and is overridden on LiveStatusAppConversationService (real transport).
  6. core's microagent loader picks up `.mdc` files (Cursor rule format),
     proven against a tmpdir mini-fixture. The loader returns
     ``(rules, dup_count)`` since the in-batch-dedup change; the unpack
     below tolerates both the tuple and the legacy bare-list shape.
  7. REAL-model end-to-end persistence: an MCP-bearing import through
     `import_into_user_namespace` + the REAL FileSettingsStore (LocalFileStore
     in a tmpdir, OPENHANDS_STATE_DIR overridden) keeps the imported server
     in `mcpServers`, keeps the PocketHands catalog `servers` map intact,
     keeps agent-level extra keys (e.g. `memory_enabled`) in the raw
     settings.json, and leaves llm secret fields unchanged. This is written
     against the patches-v72 CONTRACT (extras survive the store round-trip),
     not against core.py's store-then-restore implementation details.
  8. Upstream seam: `get_app_conversation_service` is importable from
     `openhands.app_server.config` and its signature still has the
     `(state, request)` params the router's conversation branch relies on.

Prints `SMOKE OK` and exits 0 on success; prints every failure and exits 1
otherwise.
"""

import inspect
import sys
import tempfile
from pathlib import Path

FAILURES: list = []


def check(label: str, cond: bool) -> None:
    if cond:
        print(f"ok:   {label}")
    else:
        FAILURES.append(label)
        print(f"FAIL: {label}")


_CATALOG_SERVERS = {
    "catalog-server": {"url": "https://catalog.example.com/mcp", "headers": {}}
}


def _check_real_settings_roundtrip(core) -> None:
    """Section 7 body — runs only inside the image where the REAL models are.

    End-to-end against the genuine persistence path:
    LocalFileStore(tmpdir) → FileSettingsStore → import_into_user_namespace.

    Scenario construction: we first try to inject the PocketHands extras
    (catalog `mcp_config.servers` map + agent-level `memory_enabled`) via raw
    dict → model_validate. If the real model forbids or strips them at
    validate/store time — exactly the failure mode core's
    store-then-restore-extras pattern exists for — we fall back to writing
    them straight into the raw settings.json, which is precisely the state a
    PocketHands client leaves on disk and what core's path must preserve.
    """
    import asyncio
    import json
    import os

    from openhands.app_server.file_store.local import LocalFileStore
    from openhands.app_server.settings.file_settings_store import (
        FileSettingsStore,
    )
    from openhands.app_server.settings.settings_models import Settings

    secret = "sk-smoke-v72-secret"
    with tempfile.TemporaryDirectory(prefix="smoke_v72_s7_") as tmp:
        old_state_dir = os.environ.get("OPENHANDS_STATE_DIR")
        os.environ["OPENHANDS_STATE_DIR"] = tmp
        try:
            store = FileSettingsStore(file_store=LocalFileStore(root=tmp))

            # --- Build a REAL Settings via its model. ---
            settings = Settings()
            agent_dump = settings.agent_settings.model_dump(
                mode="json", context={"expose_secrets": True}
            )
            agent_dump["llm"]["api_key"] = secret
            mcp_dump = agent_dump.get("mcp_config")
            if not isinstance(mcp_dump, dict):
                mcp_dump = {}
            mcp_servers = mcp_dump.get("mcpServers")
            if not isinstance(mcp_servers, dict):
                mcp_servers = {}
            mcp_servers["pre-existing"] = {"url": "https://pre.example.com/mcp"}
            mcp_dump["mcpServers"] = mcp_servers
            agent_dump["mcp_config"] = mcp_dump

            # Attempt 1: extras through the model itself.
            agent_cls = type(settings.agent_settings)
            with_extras = json.loads(json.dumps(agent_dump))
            with_extras["mcp_config"]["servers"] = _CATALOG_SERVERS
            with_extras["memory_enabled"] = False
            try:
                new_agent = agent_cls.model_validate(with_extras)
            except Exception:
                # Model forbids the extras — validate without them; the raw
                # file gets them injected below instead.
                new_agent = agent_cls.model_validate(agent_dump)
            object.__setattr__(settings, "agent_settings", new_agent)
            asyncio.run(store.store(settings))

            settings_path = Path(tmp) / "settings.json"
            check(
                "section 7: settings.json written by the real store",
                settings_path.is_file(),
            )

            # Attempt 2 (fallback): if validate/store stripped the extras,
            # write them into the raw settings.json the way a PocketHands
            # client does — the exact on-disk state core must preserve.
            raw = json.loads(settings_path.read_text(encoding="utf-8"))
            agent_raw = raw.get("agent_settings")
            if not isinstance(agent_raw, dict):
                agent_raw = {}
                raw["agent_settings"] = agent_raw
            mcp_raw = agent_raw.get("mcp_config")
            if not isinstance(mcp_raw, dict):
                mcp_raw = {}
                agent_raw["mcp_config"] = mcp_raw
            mutated = False
            if "servers" not in mcp_raw:
                mcp_raw["servers"] = _CATALOG_SERVERS
                mutated = True
            if "memory_enabled" not in agent_raw:
                agent_raw["memory_enabled"] = False
                mutated = True
            if mutated:
                settings_path.write_text(
                    json.dumps(raw, indent=2), encoding="utf-8"
                )

            # --- The MCP-bearing import through the REAL store. ---
            micro_dir = Path(tmp) / "users" / "smoke-user" / "microagents"
            result = asyncio.run(
                core.import_into_user_namespace(
                    user_id="smoke-user",
                    entries=[
                        {
                            "name": "smoke-import",
                            "url": "https://imported.example.com/mcp",
                        }
                    ],
                    microagents=[("smoke_rule", "# smoke rule\n")],
                    prompts=[],
                    settings_store=store,
                    user_microagents_dir=micro_dir,
                    dry_run=False,
                )
            )
            check("section 7: import returned no errors", not result.errors)
            for err in result.errors:
                print(f"      section 7 import error: {err}")
            check(
                "section 7: import counted 1 synced MCP server",
                result.synced_mcp_servers == 1,
            )

            # --- Assert the CONTRACT on the raw persisted settings.json. ---
            after = json.loads(settings_path.read_text(encoding="utf-8"))
            agent_after = after.get("agent_settings") or {}
            mcp_after = agent_after.get("mcp_config") or {}
            servers_after = mcp_after.get("mcpServers") or {}
            check(
                "section 7: imported server present in raw mcpServers",
                "smoke-import" in servers_after,
            )
            check(
                "section 7: pre-existing server still in raw mcpServers",
                "pre-existing" in servers_after,
            )
            catalog_after = mcp_after.get("servers")
            check(
                "section 7: catalog `servers` map intact in raw settings.json",
                isinstance(catalog_after, dict)
                and "catalog-server" in catalog_after,
            )
            check(
                "section 7: agent-level extra `memory_enabled` survives in "
                "raw settings.json",
                agent_after.get("memory_enabled") is False,
            )
            llm_after = agent_after.get("llm") or {}
            check(
                "section 7: llm secret field unchanged after import",
                llm_after.get("api_key") == secret,
            )
        finally:
            if old_state_dir is None:
                os.environ.pop("OPENHANDS_STATE_DIR", None)
            else:
                os.environ["OPENHANDS_STATE_DIR"] = old_state_dir


def main() -> int:
    # ── 0. Imports — any failure here is fatal on its own. ──
    try:
        from openhands.server.agent_config_import import core
    except Exception as exc:
        print(f"FAIL: cannot import openhands.server.agent_config_import.core: {exc!r}")
        return 1
    try:
        from openhands.server.agent_config_import import router as router_mod
    except Exception as exc:
        print(f"FAIL: cannot import openhands.server.agent_config_import.router: {exc!r}")
        return 1
    try:
        from openhands.app_server.app_conversation import (
            app_conversation_service_base as service_base,
        )
    except Exception as exc:
        print(
            "FAIL: cannot import openhands.app_server.app_conversation."
            f"app_conversation_service_base: {exc!r}"
        )
        return 1
    try:
        from openhands.app_server.app_conversation.live_status_app_conversation_service import (  # noqa: E501
            LiveStatusAppConversationService,
        )
    except Exception as exc:
        print(f"FAIL: cannot import LiveStatusAppConversationService: {exc!r}")
        return 1

    # ── 1. core entry points are coroutine functions. ──
    check(
        "core.import_agent_config_from_repo is async",
        inspect.iscoroutinefunction(
            getattr(core, "import_agent_config_from_repo", None)
        ),
    )
    check(
        "core.import_into_user_namespace is async",
        inspect.iscoroutinefunction(
            getattr(core, "import_into_user_namespace", None)
        ),
    )

    # ── 2. SyncRequest has conversation_id. ──
    sync_request = getattr(router_mod, "SyncRequest", None)
    model_fields = getattr(sync_request, "model_fields", None) or {}
    check(
        "'conversation_id' in SyncRequest.model_fields",
        "conversation_id" in model_fields,
    )

    # ── 3. Router still exposes the three routes. ──
    route_methods: dict = {}
    for route in getattr(router_mod.auto_import_router, "routes", []):
        path = getattr(route, "path", "")
        for method in getattr(route, "methods", None) or ():
            route_methods.setdefault(path, set()).add(method)

    def has_route(suffix: str, method: str) -> bool:
        return any(
            path.endswith(suffix) and method in methods
            for path, methods in route_methods.items()
        )

    check("POST .../sync route present", has_route("/sync", "POST"))
    check(
        "GET .../last-sync-status route present",
        has_route("/last-sync-status", "GET"),
    )
    check(
        "DELETE .../last-sync-status route present",
        has_route("/last-sync-status", "DELETE"),
    )

    # ── 4. Auto-import constants gained the Claude paths. ──
    scan_dirs = getattr(service_base, "_AUTO_IMPORT_SCAN_DIRS", ())
    fixed_files = getattr(service_base, "_AUTO_IMPORT_FIXED_FILES", ())
    check("'.claude/rules' in _AUTO_IMPORT_SCAN_DIRS", ".claude/rules" in scan_dirs)
    check("'CLAUDE.md' in _AUTO_IMPORT_FIXED_FILES", "CLAUDE.md" in fixed_files)

    # ── 5. Conversation-scoped transport method exists. ──
    base_cls = service_base.AppConversationServiceBase
    base_method = getattr(base_cls, "import_agent_config_for_conversation", None)
    live_method = getattr(
        LiveStatusAppConversationService,
        "import_agent_config_for_conversation",
        None,
    )
    check(
        "base AppConversationServiceBase has import_agent_config_for_conversation",
        callable(base_method),
    )
    check(
        "LiveStatusAppConversationService has import_agent_config_for_conversation",
        callable(live_method),
    )
    check(
        "LiveStatusAppConversationService OVERRIDES the base stub",
        callable(base_method)
        and callable(live_method)
        and live_method is not base_method,
    )
    check(
        "import_agent_config_for_conversation is async",
        inspect.iscoroutinefunction(live_method)
        if live_method is not None
        else False,
    )
    check(
        "_stage_skill_manifests staging helper present on base",
        callable(getattr(base_cls, "_stage_skill_manifests", None)),
    )

    # ── 6. tmpdir mini-fixture: core's loader picks up .mdc files. ──
    loader = getattr(core, "_load_repo_microagents", None)
    if loader is None:
        check("core._load_repo_microagents exists", False)
    else:
        with tempfile.TemporaryDirectory(prefix="smoke_v72_") as tmp:
            repo = Path(tmp)
            rules = repo / ".cursor" / "rules"
            rules.mkdir(parents=True)
            (rules / "md_rule.md").write_text("# md rule body\n", encoding="utf-8")
            (rules / "mdc_rule.mdc").write_text("# mdc rule body\n", encoding="utf-8")
            stems: set = set()
            try:
                if inspect.iscoroutinefunction(loader):
                    import asyncio

                    result = asyncio.run(loader(repo))
                else:
                    result = loader(repo)
                # The loader returns (rules, in_batch_dup_count) since the
                # in-batch-dedup change; tolerate the legacy bare-list shape
                # too. The comprehension lives INSIDE this try so any future
                # return-shape drift prints FAIL instead of a traceback.
                loaded = result[0] if isinstance(result, tuple) else result
                stems = {stem for stem, _content in loaded}
            except Exception as exc:
                print(f"FAIL: _load_repo_microagents raised: {exc!r}")
                FAILURES.append("_load_repo_microagents raised")
            check("loader picks up .md fixture", "md_rule" in stems)
            check("loader picks up .mdc fixture (Cursor rules)", "mdc_rule" in stems)

    # ── 7. REAL models: extras survive the settings persistence round-trip. ──
    # Verifies the patches-v72 CONTRACT for the store-then-restore-extras
    # path in core (NOT its implementation): after an MCP-bearing import via
    # the REAL FileSettingsStore, the imported server is in mcpServers, the
    # PocketHands catalog `servers` map is intact, agent-level extra keys are
    # still in the raw settings.json, and llm secrets are unchanged.
    try:
        _check_real_settings_roundtrip(core)
    except Exception as exc:
        print(f"FAIL: section 7 (real settings round-trip) raised: {exc!r}")
        FAILURES.append("section 7 (real settings round-trip) raised")

    # ── 8. Upstream seam used by the router's conversation branch. ──
    try:
        from openhands.app_server.config import get_app_conversation_service

        sig_params = list(
            inspect.signature(get_app_conversation_service).parameters
        )
        check(
            "get_app_conversation_service importable from "
            "openhands.app_server.config",
            callable(get_app_conversation_service),
        )
        check(
            "get_app_conversation_service signature has (state, request) "
            f"params (got {sig_params})",
            sig_params[:2] == ["state", "request"],
        )
    except Exception as exc:
        print(f"FAIL: section 8 (get_app_conversation_service seam) raised: {exc!r}")
        FAILURES.append("section 8 (get_app_conversation_service seam) raised")

    if FAILURES:
        print(f"SMOKE FAILED: {len(FAILURES)} check(s) failed:")
        for failure in FAILURES:
            print(f"  - {failure}")
        return 1

    print("SMOKE OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
