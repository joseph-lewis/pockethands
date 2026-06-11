import hashlib
import logging
import os
import re
import shlex
import tempfile
from abc import ABC
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING, Any, AsyncGenerator
from uuid import UUID

if TYPE_CHECKING:
    import httpx

    from openhands.server.agent_config_import.core import ImportResult

import base62

from openhands.app_server.app_conversation.app_conversation_models import (
    AgentType,
    AppConversationStartTask,
    AppConversationStartTaskStatus,
)
from openhands.app_server.app_conversation.app_conversation_service import (
    AppConversationService,
)
from openhands.app_server.app_conversation.skill_loader import (
    build_org_config,
    build_sandbox_config,
    load_skills_from_agent_server,
)
from openhands.app_server.sandbox.sandbox_models import SandboxInfo
from openhands.app_server.user.user_context import UserContext
from openhands.app_server.utils.git import ensure_valid_git_branch_name
from openhands.sdk import Agent, LLMSummarizingCondenser
from openhands.sdk.context import AgentContext
from openhands.sdk.llm import LLM
from openhands.sdk.security import (
    AlwaysConfirm,
    ConfirmationPolicyBase,
    ConfirmRisky,
    LLMSecurityAnalyzer,
    NeverConfirm,
    SecurityAnalyzerBase,
)
from openhands.sdk.skills import Skill
from openhands.sdk.workspace.remote.async_remote_workspace import AsyncRemoteWorkspace

_logger = logging.getLogger(__name__)
PRE_COMMIT_HOOK = '.git/hooks/pre-commit'
PRE_COMMIT_LOCAL = '.git/hooks/pre-commit.local'

# ──────────────── PocketHands Phase E.5 — agent-config auto-import ────────────────
# Files we materialize from the sandbox-side cloned repo to a host tmpdir so the
# T-AP-E2 import core can read them. ALL paths are constants — no part of the
# sandbox path comes from user input (selected_repository influences project_dir
# upstream, but the relative segments below are hard-coded).
_AUTO_IMPORT_FIXED_FILES: tuple[str, ...] = (
    '.cursor/mcp.json',
    '.claude/CLAUDE.md',
    'AGENTS.md',
    'CLAUDE.md',
)
# Subdirectories whose *.md / *.mdc files we sweep into the staged mirror.
# Files inside are filtered through _SAFE_AGENT_CONFIG_FILENAME before we
# touch them.
_AUTO_IMPORT_SCAN_DIRS: tuple[str, ...] = (
    '.cursor/rules',
    '.openhands/microagents',
    '.claude/rules',
)
# Strict filename allow-list — must start with alphanumeric (no leading '.' so
# '..' and dotfiles can't slip through), only ASCII letters/digits/dot/dash/
# underscore, length-capped to keep pathological filenames out of the stage.
# Anchored with \Z (not $): $ would also match just before a trailing
# newline, letting 'name.md\n' slip through.
_SAFE_AGENT_CONFIG_FILENAME = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}\Z')


def _agent_config_state_base() -> Path:
    """Per-user persistent state root on the app-server host.

    Mirrors the convention used by the iter-020 router so the marker namespace
    lines up with `agent_config_sync_status.json` and `microagents/`.
    """
    return Path(os.environ.get('OPENHANDS_STATE_DIR', '/.openhands'))


def _safe_user_segment(user_id: str) -> str:
    """Sanitize a user id for use as a single filesystem path segment.

    Drops any character outside `[A-Za-z0-9._-]` to guarantee no
    path-traversal or unexpected separators, strips leading dots (so `.`,
    `..` and dotfile-style segments can never be produced), caps length, and
    rejects results made up entirely of dots/underscores (→ ``'_anon'``).

    NOTE: this is deliberately STRICTER than the router-side sanitizer in
    ``openhands/server/agent_config_import/router.py`` (``_last_sync_file`` /
    ``_user_microagents_dir`` only do ``replace('/', '_')`` +
    ``replace('..', '_')``). Exotic user ids may therefore map to different
    segments on the two paths — keep that divergence in mind if the two
    namespaces ever need to be reconciled.
    """
    cleaned = re.sub(r'[^A-Za-z0-9._-]', '_', user_id).lstrip('.')[:64]
    if not cleaned or not cleaned.strip('._'):
        return '_anon'
    return cleaned


def _agent_config_import_marker(user_id: str, selected_repository: str) -> Path:
    """Host-side `(user, repo)` marker. Present ⇒ auto-import already ran for
    this pair ⇒ skip on this conversation. Repo is hashed (not used as a path
    segment) so a malicious repo name can never escape the user's namespace.
    """
    safe_user = _safe_user_segment(user_id)
    repo_hash = hashlib.sha256(
        selected_repository.encode('utf-8', errors='replace')
    ).hexdigest()[:16]
    return (
        _agent_config_state_base()
        / 'users'
        / safe_user
        / 'agent_config_import'
        / f'{repo_hash}.marker'
    )


def _user_microagents_dir(user_id: str) -> Path:
    """Persistent microagents dir for this user — matches the iter-020 router."""
    return (
        _agent_config_state_base()
        / 'users'
        / _safe_user_segment(user_id)
        / 'microagents'
    )


def get_project_dir(
    working_dir: str,
    selected_repository: str | None = None,
) -> str:
    """Get the project root directory for a conversation.

    When a repository is selected, the project root is the cloned repo directory
    at {working_dir}/{repo_name}.  This is the directory that contains the
    `.openhands/` configuration (setup.sh, pre-commit.sh, skills/, etc.).

    Without a repository, the project root is the working_dir itself.

    This must be used consistently for ALL features that depend on the project root:
    - workspace.working_dir (terminal CWD, file editor root, etc.)
    - .openhands/setup.sh execution
    - .openhands/pre-commit.sh (git hooks setup)
    - .openhands/skills/ (project skills)
    - PLAN.md path

    Args:
        working_dir: Base working directory path in the sandbox
            (e.g., '/workspace/project' from sandbox_spec)
        selected_repository: Repository name (e.g., 'OpenHands/software-agent-sdk')
            If provided, the repo name is appended to working_dir.

    Returns:
        The project root directory path.
    """
    if selected_repository:
        repo_name = selected_repository.split('/')[-1]
        return f'{working_dir}/{repo_name}'
    return working_dir


@dataclass
class AppConversationServiceBase(AppConversationService, ABC):
    """App Conversation service which adds git specific functionality.

    Sets up repositories and installs hooks
    """

    init_git_in_empty_workspace: bool
    user_context: UserContext

    async def load_and_merge_all_skills(
        self,
        sandbox: SandboxInfo,
        selected_repository: str | None,
        project_dir: str,
        agent_server_url: str,
    ) -> list[Skill]:
        """Load skills from all sources via the agent-server.

        This method calls the agent-server's /api/skills endpoint to load and
        merge skills from all sources. The agent-server handles:
        - Public skills (from OpenHands/skills GitHub repo)
        - User skills (from ~/.openhands/skills/)
        - Organization skills (from {org}/.openhands repo)
        - Project/repo skills (from repo .agents/skills/, .openhands/microagents/, and legacy .openhands/skills/)
        - Sandbox skills (from exposed URLs)

        Args:
            sandbox: SandboxInfo containing exposed URLs and agent-server URL
            selected_repository: Repository name or None
            project_dir: Project root directory (resolved via get_project_dir).
            agent_server_url: Agent-server URL (required)

        Returns:
            List of merged Skill objects from all sources, or empty list on failure
        """
        try:
            _logger.debug('Loading skills for V1 conversation via agent-server')

            if not agent_server_url:
                _logger.warning('No agent-server URL available, cannot load skills')
                return []

            # Build org config (authentication handled by app-server)
            org_config = await build_org_config(selected_repository, self.user_context)

            # Build sandbox config (exposed URLs)
            sandbox_config = build_sandbox_config(sandbox)

            # Single API call to agent-server for ALL skills
            all_skills = await load_skills_from_agent_server(
                agent_server_url=agent_server_url,
                session_api_key=sandbox.session_api_key,
                project_dir=project_dir,
                org_config=org_config,
                sandbox_config=sandbox_config,
                load_public=True,
                load_user=True,
                load_project=True,
                load_org=True,
            )

            _logger.info(
                f'Loaded {len(all_skills)} total skills from agent-server: '
                f'{[s.name for s in all_skills]}'
            )

            return all_skills

        except Exception as e:
            _logger.warning(f'Failed to load skills: {e}', exc_info=True)
            # Return empty list on failure - skills will be loaded again later if needed
            return []

    def _create_agent_with_skills(self, agent, skills: list[Skill]):
        """Create or update agent with skills in its context.

        Args:
            agent: The agent to update
            skills: List of Skill objects to add to agent context

        Returns:
            Updated agent with skills in context
        """
        if agent.agent_context:
            # Merge with existing context (new skills override existing ones)
            existing_skills = agent.agent_context.skills
            all_skills = self._merge_skills([existing_skills, skills])
            agent = agent.model_copy(
                update={
                    'agent_context': agent.agent_context.model_copy(
                        update={'skills': all_skills}
                    )
                }
            )
        else:
            # Create new context
            agent_context = AgentContext(skills=skills)
            agent = agent.model_copy(update={'agent_context': agent_context})

        return agent

    def _merge_skills(self, skill_lists: list[list[Skill]]) -> list[Skill]:
        """Merge multiple skill lists, avoiding duplicates by name.

        Later lists take precedence over earlier lists for duplicate names.

        Args:
            skill_lists: List of skill lists to merge

        Returns:
            Deduplicated list of skills with later lists overriding earlier ones
        """
        skills_by_name: dict[str, Skill] = {}

        for skill_list in skill_lists:
            for skill in skill_list:
                skills_by_name[skill.name] = skill

        return list(skills_by_name.values())

    async def _load_skills_and_update_agent(
        self,
        sandbox: SandboxInfo,
        agent: Agent,
        remote_workspace: AsyncRemoteWorkspace,
        selected_repository: str | None,
        project_dir: str,
        disabled_skills: list[str] | None = None,
    ):
        """Load all skills and update agent with them.

        Args:
            agent: The agent to update
            remote_workspace: AsyncRemoteWorkspace for loading repo skills
            selected_repository: Repository name or None (used for org config)
            project_dir: Project root directory (already resolved via get_project_dir).
            disabled_skills: Optional list of skill names to exclude

        Returns:
            Updated agent with skills loaded into context
        """
        agent_server_url = remote_workspace.host
        all_skills = await self.load_and_merge_all_skills(
            sandbox,
            selected_repository,
            project_dir,
            agent_server_url,
        )

        # Filter out disabled skills
        if disabled_skills:
            disabled_set = set(disabled_skills)
            all_skills = [s for s in all_skills if s.name not in disabled_set]

        # Update agent with skills
        agent = self._create_agent_with_skills(agent, all_skills)

        return agent

    async def run_setup_scripts(
        self,
        task: AppConversationStartTask,
        sandbox: SandboxInfo,
        workspace: AsyncRemoteWorkspace,
        agent_server_url: str,
    ) -> AsyncGenerator[AppConversationStartTask, None]:
        # PocketHands P0 (PRD §5 / T3) — log start+end of each major setup
        # step so the server logs show which phase was in progress if the
        # stream dies mid-setup (the silent-close failure mode).
        _logger.info(
            f'run_setup_scripts_begin sandbox_id={sandbox.id} '
            f'repo={task.request.selected_repository or "none"}'
        )

        task.status = AppConversationStartTaskStatus.PREPARING_REPOSITORY
        yield task
        _logger.info(f'clone_or_init_git_repo step begin sandbox_id={sandbox.id}')
        await self.clone_or_init_git_repo(task, workspace)
        _logger.info(f'clone_or_init_git_repo step end sandbox_id={sandbox.id}')

        # Compute the project root — the cloned repo directory when a repo is
        # selected, or the sandbox working_dir otherwise.  This must be used
        # for all .openhands/ features (setup.sh, pre-commit.sh, skills).
        project_dir = get_project_dir(
            workspace.working_dir, task.request.selected_repository
        )

        task.status = AppConversationStartTaskStatus.RUNNING_SETUP_SCRIPT
        yield task
        _logger.info(f'maybe_run_setup_script step begin project_dir={project_dir}')
        await self.maybe_run_setup_script(workspace, project_dir)
        _logger.info(f'maybe_run_setup_script step end project_dir={project_dir}')

        task.status = AppConversationStartTaskStatus.SETTING_UP_GIT_HOOKS
        yield task
        _logger.info(f'maybe_setup_git_hooks step begin project_dir={project_dir}')
        await self.maybe_setup_git_hooks(workspace, project_dir)
        _logger.info(f'maybe_setup_git_hooks step end project_dir={project_dir}')

        # PocketHands Phase E.5 — auto-import agent config from the cloned repo
        # into the user's persistent settings/microagents. Hard-guaranteed to be
        # non-fatal: every code path inside _maybe_import_agent_config swallows
        # its own exceptions, and the outer try/except here is a final backstop.
        task.status = AppConversationStartTaskStatus.IMPORTING_AGENT_CONFIG
        yield task
        try:
            await self._maybe_import_agent_config(workspace, project_dir, task)
        except Exception:
            _logger.exception(
                'agent_config_import: unhandled exception; conversation continues'
            )

        task.status = AppConversationStartTaskStatus.SETTING_UP_SKILLS
        yield task
        _logger.info(f'load_and_merge_all_skills step begin project_dir={project_dir}')
        await self.load_and_merge_all_skills(
            sandbox,
            task.request.selected_repository,
            project_dir,
            agent_server_url,
        )
        _logger.info(f'load_and_merge_all_skills step end project_dir={project_dir}')
        _logger.info(f'run_setup_scripts_end sandbox_id={sandbox.id}')

    async def _maybe_import_agent_config(
        self,
        workspace: AsyncRemoteWorkspace,
        project_dir: str,
        task: AppConversationStartTask,
    ) -> bool:
        """Auto-import agent config from the freshly cloned repo (one-shot per
        ``(user_id, repo)`` pair).

        Materializes a fixed set of config files from the sandbox into a host
        tmpdir using ``workspace.file_download`` (the same SDK transport
        ``maybe_setup_git_hooks`` uses), then calls
        ``import_agent_config_from_repo`` from T-AP-E2.

        Returns ``True`` *only* when:

        - We had a real ``user_id`` and a ``selected_repository``;
        - The marker for this pair did not already exist;
        - The import completed with **no errors**;
        - The marker was successfully written on disk.

        Returns ``False`` in every other case (no user, no repo, marker present,
        any error, marker write failed). The marker MUST NOT be written unless
        the function is about to return ``True`` — this is what keeps a silently
        failed import from permanently suppressing future retries (see the
        2026-05-19 22:05 guardrails entry).
        """
        # --- 1. Identify user + repo. Either missing ⇒ silently skip. ---
        selected_repository = task.request.selected_repository
        if not selected_repository:
            return False

        try:
            user_id = await self.user_context.get_user_id()
        except Exception:
            _logger.warning(
                'agent_config_import: get_user_id() failed; skipping',
                exc_info=True,
            )
            return False
        if not user_id:
            return False

        # --- 2. Check the host-side (user, repo) marker. Present ⇒ skip. ---
        marker = _agent_config_import_marker(user_id, selected_repository)
        if marker.exists():
            _logger.info(
                'agent_config_import: marker present for user=%s repo=%s; skipping',
                user_id,
                selected_repository,
            )
            return False

        # --- 3. Stage the relevant files in a host tmpdir. ---
        with tempfile.TemporaryDirectory(prefix='oh_agent_cfg_') as tmp:
            tmp_root = Path(tmp).resolve()

            await self._stage_fixed_files(workspace, project_dir, tmp_root)
            await self._stage_scanned_md_files(workspace, project_dir, tmp_root)
            await self._stage_skill_manifests(workspace, project_dir, tmp_root)

            # --- 4. Run the T-AP-E2 import core against the staged tree. ---
            try:
                from openhands.server.agent_config_import.core import (
                    import_agent_config_from_repo,
                )
            except Exception:
                _logger.warning(
                    'agent_config_import: core module not importable; skipping',
                    exc_info=True,
                )
                return False

            try:
                from openhands.app_server.settings.file_settings_store import (
                    FileSettingsStore,
                )
                # get_instance is an async classmethod — calling it without
                # await was the patches-v71 bug ("'coroutine' object has no
                # attribute 'load'").
                settings_store = await FileSettingsStore.get_instance(user_id=user_id)
            except Exception:
                _logger.warning(
                    'agent_config_import: FileSettingsStore unavailable; skipping',
                    exc_info=True,
                )
                return False

            microagents_dir = _user_microagents_dir(user_id)
            try:
                result = await import_agent_config_from_repo(
                    repo_path=tmp_root,
                    user_id=user_id,
                    settings_store=settings_store,
                    user_microagents_dir=microagents_dir,
                    dry_run=False,
                )
            except Exception:
                _logger.warning(
                    'agent_config_import: import core raised; skipping',
                    exc_info=True,
                )
                return False

        # --- 5. Only treat as success if the import returned no errors. ---
        if result.errors:
            _logger.warning(
                'agent_config_import: import returned errors; marker NOT written: %s',
                result.errors,
            )
            return False

        # --- 6. Write the per-(user, repo) marker on the host. ---
        try:
            marker.parent.mkdir(parents=True, exist_ok=True)
            marker.write_text(result.timestamp_iso or '')
        except Exception:
            _logger.warning(
                'agent_config_import: failed to write marker; will retry next conversation',
                exc_info=True,
            )
            return False

        _logger.info(
            'agent_config_import: user=%s repo=%s synced_rules=%d synced_mcp=%d '
            'skipped_dup=%d',
            user_id,
            selected_repository,
            result.synced_rules,
            result.synced_mcp_servers,
            result.skipped_duplicate,
        )
        return True

    async def _stage_fixed_files(
        self,
        workspace: AsyncRemoteWorkspace,
        project_dir: str,
        tmp_root: Path,
    ) -> None:
        """Download each fixed-path config file from the sandbox to ``tmp_root``.

        Source paths are ``{project_dir}/<constant>`` — neither component is
        attacker-controlled at the segment level (project_dir derives from
        ``selected_repository`` upstream which is already sanitized for git
        clone, and the relative segments are module constants). Missing files
        are normal — most repos won't have all of them.
        """
        for rel in _AUTO_IMPORT_FIXED_FILES:
            dst = (tmp_root / rel).resolve()
            # Belt-and-suspenders: refuse if the computed destination would
            # escape tmp_root (cannot happen with the constants above, but
            # cheap defense if the tuple is ever edited).
            if not _is_within(dst, tmp_root):
                _logger.error(
                    'agent_config_import: BUG: fixed rel=%s escapes tmp_root', rel
                )
                continue
            dst.parent.mkdir(parents=True, exist_ok=True)
            src = f'{project_dir}/{rel}'
            try:
                download_result = await workspace.file_download(src, str(dst))
            except Exception:
                _logger.debug(
                    'agent_config_import: file_download(%s) raised; skipping',
                    src,
                    exc_info=True,
                )
                if dst.exists():
                    try:
                        dst.unlink()
                    except OSError:
                        pass
                continue
            if not getattr(download_result, 'success', False):
                # File simply isn't there in the cloned repo — expected.
                if dst.exists():
                    try:
                        dst.unlink()
                    except OSError:
                        pass

    async def _stage_scanned_md_files(
        self,
        workspace: AsyncRemoteWorkspace,
        project_dir: str,
        tmp_root: Path,
    ) -> None:
        """Stage ``*.md`` / ``*.mdc`` files from a small set of sandbox subdirs.

        For each subdir, run ``ls -1`` over a ``shlex.quote``'d path, parse the
        names line-by-line, and only download names matching
        ``_SAFE_AGENT_CONFIG_FILENAME`` AND ending in ``.md`` or ``.mdc``
        (Cursor's rule extension). Belt-and-suspenders ``_is_within`` check on
        the resolved destination path.
        """
        for sub in _AUTO_IMPORT_SCAN_DIRS:
            sub_abs = f'{project_dir}/{sub}'
            ls_cmd = (
                f'ls -1 {shlex.quote(sub_abs)} 2>/dev/null'
            )
            try:
                result = await workspace.execute_command(
                    ls_cmd, workspace.working_dir
                )
            except Exception:
                _logger.debug(
                    'agent_config_import: ls(%s) raised; skipping subdir',
                    sub_abs,
                    exc_info=True,
                )
                continue
            if result is None or getattr(result, 'exit_code', 1) != 0:
                continue

            local_subdir = (tmp_root / sub).resolve()
            if not _is_within(local_subdir, tmp_root):
                _logger.error(
                    'agent_config_import: BUG: sub=%s escapes tmp_root', sub
                )
                continue
            local_subdir.mkdir(parents=True, exist_ok=True)

            for raw_name in (result.stdout or '').splitlines():
                name = raw_name.strip()
                if not name or not (name.endswith('.md') or name.endswith('.mdc')):
                    continue
                if not _SAFE_AGENT_CONFIG_FILENAME.match(name):
                    _logger.warning(
                        'agent_config_import: rejected unsafe filename %r in %s',
                        name,
                        sub,
                    )
                    continue
                dst = (local_subdir / name).resolve()
                if not _is_within(dst, tmp_root):
                    _logger.error(
                        'agent_config_import: BUG: dst=%s escapes tmp_root', dst
                    )
                    continue
                src = f'{sub_abs}/{name}'
                try:
                    download_result = await workspace.file_download(
                        src, str(dst)
                    )
                except Exception:
                    _logger.debug(
                        'agent_config_import: file_download(%s) raised',
                        src,
                        exc_info=True,
                    )
                    if dst.exists():
                        try:
                            dst.unlink()
                        except OSError:
                            pass
                    continue
                if not getattr(download_result, 'success', False) and dst.exists():
                    try:
                        dst.unlink()
                    except OSError:
                        pass

    async def _stage_skill_manifests(
        self,
        workspace: AsyncRemoteWorkspace,
        project_dir: str,
        tmp_root: Path,
    ) -> None:
        """Stage ``.claude/skills/<name>/SKILL.md`` manifests from the sandbox.

        Lists ``{project_dir}/.claude/skills`` via ``ls -1`` over a
        ``shlex.quote``'d path; each line matching
        ``_SAFE_AGENT_CONFIG_FILENAME`` is treated as a skill DIRECTORY name and
        its ``SKILL.md`` is downloaded to
        ``tmp_root/.claude/skills/<name>/SKILL.md`` — mirroring the repo layout
        so the import core can detect skills from the staged tree. Same
        ``_is_within`` + cleanup-on-failure discipline as the other stage
        helpers; everything here is best-effort and non-fatal.
        """
        skills_dir = f'{project_dir}/.claude/skills'
        ls_cmd = f'ls -1 {shlex.quote(skills_dir)} 2>/dev/null'
        try:
            result = await workspace.execute_command(ls_cmd, workspace.working_dir)
        except Exception:
            _logger.debug(
                'agent_config_import: ls(%s) raised; skipping skills',
                skills_dir,
                exc_info=True,
            )
            return
        if result is None or getattr(result, 'exit_code', 1) != 0:
            # No .claude/skills directory in the repo — expected for most.
            return

        for raw_name in (result.stdout or '').splitlines():
            name = raw_name.strip()
            if not name:
                continue
            if not _SAFE_AGENT_CONFIG_FILENAME.match(name):
                _logger.warning(
                    'agent_config_import: rejected unsafe skill dir name %r',
                    name,
                )
                continue
            dst = (tmp_root / '.claude' / 'skills' / name / 'SKILL.md').resolve()
            if not _is_within(dst, tmp_root):
                _logger.error(
                    'agent_config_import: BUG: skill dst=%s escapes tmp_root', dst
                )
                continue
            dst.parent.mkdir(parents=True, exist_ok=True)
            src = f'{skills_dir}/{name}/SKILL.md'
            try:
                download_result = await workspace.file_download(src, str(dst))
            except Exception:
                _logger.debug(
                    'agent_config_import: file_download(%s) raised',
                    src,
                    exc_info=True,
                )
                if dst.exists():
                    try:
                        dst.unlink()
                    except OSError:
                        pass
                continue
            if not getattr(download_result, 'success', False) and dst.exists():
                # Entry was a stray file (or SKILL.md missing) — expected.
                try:
                    dst.unlink()
                except OSError:
                    pass

    async def import_agent_config_for_conversation(
        self,
        *,
        conversation_id: UUID,
        user_id: str,
        dry_run: bool = False,
    ) -> 'ImportResult':
        """Manual "Sync now" entry point (patches-v72 contract).

        Stages agent-config files OUT of the conversation's sandbox and imports
        them into the user's namespace. The real orchestration needs the
        sandbox/spec/info services, which live on
        ``LiveStatusAppConversationService`` — that subclass overrides this.
        This base stub exists so the router can ``getattr`` the method on ANY
        ``AppConversationService`` and always get an ``ImportResult`` back
        instead of an ``AttributeError``/``NotImplementedError`` leaking out as
        an opaque HTTP 500.
        """
        from datetime import datetime, timezone

        from openhands.server.agent_config_import.core import ImportResult

        result = ImportResult(
            timestamp_iso=datetime.now(timezone.utc).isoformat()
        )
        result.errors.append(
            'Conversation-scoped sync is not supported by this server '
            f'configuration ({type(self).__name__} does not implement it) — '
            'report this; the server build is missing the live-status service.'
        )
        return result

    async def _configure_git_user_settings(
        self,
        workspace: AsyncRemoteWorkspace,
    ) -> None:
        """Configure git global user settings from user preferences.

        Reads git_user_name and git_user_email from user settings and
        configures them as git global settings in the workspace.

        Args:
            workspace: The remote workspace to configure git settings in.
        """
        try:
            user_info = await self.user_context.get_user_info()

            if user_info.git_user_name:
                cmd = f'git config --global user.name "{user_info.git_user_name}"'
                result = await workspace.execute_command(cmd, workspace.working_dir)
                if result.exit_code:
                    _logger.warning(f'Git config user.name failed: {result.stderr}')
                else:
                    _logger.info(
                        f'Git configured with user.name={user_info.git_user_name}'
                    )

            if user_info.git_user_email:
                cmd = f'git config --global user.email "{user_info.git_user_email}"'
                result = await workspace.execute_command(cmd, workspace.working_dir)
                if result.exit_code:
                    _logger.warning(f'Git config user.email failed: {result.stderr}')
                else:
                    _logger.info(
                        f'Git configured with user.email={user_info.git_user_email}'
                    )
        except Exception as e:
            _logger.warning(f'Failed to configure git user settings: {e}')

    async def clone_or_init_git_repo(
        self,
        task: AppConversationStartTask,
        workspace: AsyncRemoteWorkspace,
    ):
        request = task.request

        # PocketHands P0 (PRD §5 / T3) — log entry so the logs show the clone
        # phase started (and, paired with the end log, whether it completed).
        _logger.info(
            f'clone_or_init_git_repo_begin '
            f'repo={request.selected_repository or "none"} '
            f'working_dir={workspace.working_dir}'
        )

        # Create the projects directory if it does not exist yet
        parent = Path(workspace.working_dir).parent
        result = await workspace.execute_command(
            f'mkdir -p {workspace.working_dir}', parent
        )
        if result.exit_code:
            _logger.warning(f'mkdir failed: {result.stderr}')

        # Configure git user settings from user preferences
        await self._configure_git_user_settings(workspace)

        if not request.selected_repository:
            if self.init_git_in_empty_workspace:
                _logger.debug('Initializing a new git repository in the workspace.')
                cmd = (
                    'git init && git config --global '
                    f'--add safe.directory {workspace.working_dir}'
                )
                result = await workspace.execute_command(cmd, workspace.working_dir)
                if result.exit_code:
                    _logger.warning(f'Git init failed: {result.stderr}')
            else:
                _logger.info('Not initializing a new git repository.')
            _logger.info('clone_or_init_git_repo_end mode=empty_workspace')
            return

        remote_repo_url: str = await self.user_context.get_authenticated_git_url(
            request.selected_repository
        )
        if not remote_repo_url:
            raise ValueError('Missing either Git token or valid repository')

        dir_name = request.selected_repository.split('/')[-1]
        quoted_remote_repo_url = shlex.quote(remote_repo_url)
        quoted_dir_name = shlex.quote(dir_name)

        # Clone the repo - this is the slow part!
        clone_command = f'git clone {quoted_remote_repo_url} {quoted_dir_name}'
        _logger.info(f'git_clone_begin repo={request.selected_repository}')
        result = await workspace.execute_command(
            clone_command, workspace.working_dir, 120
        )
        if result.exit_code:
            _logger.warning(f'Git clone failed: {result.stderr}')
        _logger.info(
            f'git_clone_end repo={request.selected_repository} '
            f'exit_code={result.exit_code}'
        )

        # Checkout the appropriate branch
        if request.selected_branch:
            ensure_valid_git_branch_name(request.selected_branch)
            checkout_command = f'git checkout {shlex.quote(request.selected_branch)}'
        else:
            # Generate a random branch name to avoid conflicts
            random_str = base62.encodebytes(os.urandom(16))
            openhands_workspace_branch = f'openhands-workspace-{random_str}'
            checkout_command = (
                f'git checkout -b {shlex.quote(openhands_workspace_branch)}'
            )
        git_dir = Path(workspace.working_dir) / dir_name
        result = await workspace.execute_command(checkout_command, git_dir)
        if result.exit_code:
            _logger.warning(f'Git checkout failed: {result.stderr}')
        _logger.info(
            f'clone_or_init_git_repo_end mode=cloned '
            f'repo={request.selected_repository}'
        )

    async def maybe_run_setup_script(
        self,
        workspace: AsyncRemoteWorkspace,
        project_dir: str,
    ):
        """Run .openhands/setup.sh if it exists in the project root.

        Args:
            workspace: Remote workspace for command execution.
            project_dir: Project root directory (repo root when a repo is selected).
        """
        setup_script = project_dir + '/.openhands/setup.sh'

        await workspace.execute_command(
            f'chmod +x {setup_script} && source {setup_script}',
            cwd=project_dir,
            timeout=600,
        )

    async def maybe_setup_git_hooks(
        self,
        workspace: AsyncRemoteWorkspace,
        project_dir: str,
    ):
        """Set up git hooks if .openhands/pre-commit.sh exists in the project root.

        Args:
            workspace: Remote workspace for command execution.
            project_dir: Project root directory (repo root when a repo is selected).
        """
        command = 'mkdir -p .git/hooks && chmod +x .openhands/pre-commit.sh'
        pre_commit_command_result = await workspace.execute_command(
            command, project_dir
        )
        if pre_commit_command_result.exit_code:
            return

        # Check if there's an existing pre-commit hook
        with tempfile.TemporaryFile(mode='w+t') as temp_file:
            download_result = await workspace.file_download(
                PRE_COMMIT_HOOK, str(temp_file)
            )
            if download_result.success:
                _logger.info('Preserving existing pre-commit hook')
                # an existing pre-commit hook exists
                if 'This hook was installed by OpenHands' not in temp_file.read():
                    # Move the existing hook to pre-commit.local
                    command = (
                        f'mv {PRE_COMMIT_HOOK} {PRE_COMMIT_LOCAL} &&'
                        f'chmod +x {PRE_COMMIT_LOCAL}'
                    )
                    mv_chmod_result = await workspace.execute_command(
                        command, project_dir
                    )
                    if mv_chmod_result.exit_code != 0:
                        _logger.error(
                            f'Failed to preserve existing pre-commit hook: {mv_chmod_result.stderr}',
                        )
                        return

        # write the pre-commit hook
        await workspace.file_upload(
            source_path=Path(__file__).parent / 'git' / 'pre-commit.sh',
            destination_path=PRE_COMMIT_HOOK,
        )

        # Make the pre-commit hook executable
        chmod_result = await workspace.execute_command(f'chmod +x {PRE_COMMIT_HOOK}')
        if chmod_result.exit_code:
            _logger.error(
                f'Failed to make pre-commit hook executable: {chmod_result.stderr}'
            )
            return

        _logger.info('Git pre-commit hook installed successfully')

    def _create_condenser(
        self,
        llm: LLM,
        agent_type: AgentType,
        condenser_max_size: int | None,
    ) -> LLMSummarizingCondenser:
        """Create a condenser based on user settings and agent type.

        Args:
            llm: The LLM instance to use for condensation
            agent_type: Type of agent (PLAN or DEFAULT)
            condenser_max_size: condenser_max_size setting

        Returns:
            Configured LLMSummarizingCondenser instance
        """
        # LLMSummarizingCondenser SDK defaults: max_size=240, keep_first=2
        condenser_kwargs: dict[str, Any] = {
            'llm': llm.model_copy(
                update={
                    'usage_id': (
                        'condenser'
                        if agent_type == AgentType.DEFAULT
                        else 'planning_condenser'
                    )
                }
            ),
        }
        # Only override max_size if user has a custom value
        if condenser_max_size is not None:
            condenser_kwargs['max_size'] = condenser_max_size

        condenser = LLMSummarizingCondenser(**condenser_kwargs)

        return condenser

    def _create_security_analyzer_from_string(
        self, security_analyzer_str: str | None
    ) -> SecurityAnalyzerBase | None:
        """Convert security analyzer string from settings to SecurityAnalyzerBase instance.

        Args:
            security_analyzer_str: String value from settings. Valid values:
                - "llm" -> LLMSecurityAnalyzer
                - "none" or None -> None
                - Other values -> None (unsupported analyzers are ignored)

        Returns:
            SecurityAnalyzerBase instance or None
        """
        if not security_analyzer_str or security_analyzer_str.lower() == 'none':
            return None

        if security_analyzer_str.lower() == 'llm':
            return LLMSecurityAnalyzer()

        # For unknown values, log a warning and return None
        _logger.warning(
            f'Unknown security analyzer value: {security_analyzer_str}. '
            'Supported values: "llm", "none". Defaulting to None.'
        )
        return None

    def _select_confirmation_policy(
        self, confirmation_mode: bool, security_analyzer: str | None
    ) -> ConfirmationPolicyBase:
        """Choose confirmation policy using only mode flag and analyzer string."""
        if not confirmation_mode:
            return NeverConfirm()

        analyzer_kind = (security_analyzer or '').lower()
        if analyzer_kind == 'llm':
            return ConfirmRisky()

        return AlwaysConfirm()

    async def _set_security_analyzer_from_settings(
        self,
        agent_server_url: str,
        session_api_key: str | None,
        conversation_id: UUID,
        security_analyzer_str: str | None,
        httpx_client: 'httpx.AsyncClient',
    ) -> None:
        """Set security analyzer on conversation using only the analyzer string.

        Args:
            agent_server_url: URL of the agent server
            session_api_key: Session API key for authentication
            conversation_id: ID of the conversation to update
            security_analyzer_str: String value from settings
            httpx_client: HTTP client for making API requests
        """
        if session_api_key is None:
            return

        security_analyzer = self._create_security_analyzer_from_string(
            security_analyzer_str
        )

        # Only make API call if we have a security analyzer to set
        # (None is the default, so we can skip the call if it's None)
        if security_analyzer is None:
            return

        try:
            # Prepare the request payload
            payload = {'security_analyzer': security_analyzer.model_dump()}

            # Call agent server API to set security analyzer
            response = await httpx_client.post(
                f'{agent_server_url}/api/conversations/{conversation_id}/security_analyzer',
                json=payload,
                headers={'X-Session-API-Key': session_api_key},
                timeout=30.0,
            )
            response.raise_for_status()
            _logger.info(
                f'Successfully set security analyzer for conversation {conversation_id}'
            )
        except Exception as e:
            # Log error but don't fail conversation creation
            _logger.warning(
                f'Failed to set security analyzer for conversation {conversation_id}: {e}',
                exc_info=True,
            )


def _is_within(candidate: Path, root: Path) -> bool:
    """``True`` iff ``candidate`` (already resolved) is the same as, or nested
    inside, ``root`` (already resolved). Mirrors ``Path.is_relative_to`` but
    works on Python ≤3.8 too and never raises on weird inputs.
    """
    try:
        candidate.relative_to(root)
        return True
    except ValueError:
        return False
