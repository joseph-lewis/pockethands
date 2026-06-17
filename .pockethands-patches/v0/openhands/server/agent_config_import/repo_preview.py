"""Read a repo's portable agent-config LIVE from git — without a clone.

PocketHands "Project Configs" view (GoCode app, Settings → Project Configs).

WHY THIS EXISTS
---------------
The existing `/sync` flow can only import config from a repo that has ALREADY
been cloned into a chat sandbox (it reads a `repo_path` on disk, or stages
files out of a live conversation's sandbox). The phone app's new per-project
view wants to show, for EACH of the user's connected repos, what portable
rules / skills / MCP servers that repo declares in git — with NO chat open and
NO clone on the app-server filesystem.

This module fetches a shallow snapshot of the repo's default branch as a
tarball via the user's own git-provider token (the SAME token the repo-search
endpoint already uses), extracts it to a short-lived temp dir, and runs the
EXACT SAME loaders + portability classifier the importer uses
(`core._load_repo_*`, `core.classify_mcp_entry`). That guarantees the preview
counts/labels match what a subsequent `/sync` would actually import — there is
no second, drifting implementation of "what's portable".

SECURITY / ISOLATION
--------------------
- Read-only: nothing is written to the user's namespace; this only READS git.
- Per-user scoped: the provider token comes from the authenticated user's
  `UserAuth.get_provider_tokens()`, so a user can only preview repos their own
  token can read (AGENTS.md rule #3 — per-user isolation).
- No secrets echoed: MCP `env` values are never returned; only server NAMES +
  a human portability reason are surfaced (mirrors the importer's
  `portability_warnings`, which already strip values).
- Bounded: the tarball download is size- and time-capped so a hostile/huge
  repo can't exhaust the app-server (see `_MAX_ARCHIVE_BYTES` / timeouts), and
  extraction is path-traversal hardened (`_safe_extract`).
"""
from __future__ import annotations

import io
import logging
import tarfile
import tempfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import httpx

from openhands.server.agent_config_import import core

logger = logging.getLogger(__name__)

# Hard caps so a hostile/huge repo archive can never exhaust the app-server.
# 40 MB compressed is generous for a config snapshot (we only need the small
# .cursor/.claude/.openhands dirs + a couple of markdown files, but the archive
# is the whole default branch — most config repos are well under this).
_MAX_ARCHIVE_BYTES = 40 * 1024 * 1024
# Per-file extraction cap — a single decompressed member over this is dropped
# (defends against a zip-bomb-style single huge file).
_MAX_MEMBER_BYTES = 8 * 1024 * 1024
_CONNECT_TIMEOUT_S = 10.0
_READ_TIMEOUT_S = 25.0


@dataclass
class RepoConfigPreview:
    """What ONE repo declares in git, classified the same way `/sync` would.

    ``rules`` / ``mcp_servers`` are the names that WOULD import (portable);
    ``skills`` are detected-only names (never imported server-side, but they
    auto-load inside chats started from the repo). ``notes`` mirrors the
    importer's ``portability_warnings`` (e.g. a non-portable MCP + why, or the
    "skills detected" explainer) so the UI can show the same context.
    ``system_prompt_fragments`` are the AGENTS.md / CLAUDE.md sources seen.
    """

    repo: str
    provider: str
    rules: list[str] = field(default_factory=list)
    skills: list[str] = field(default_factory=list)
    mcp_servers: list[str] = field(default_factory=list)
    non_portable_mcp: list[str] = field(default_factory=list)
    system_prompt_fragments: list[str] = field(default_factory=list)
    notes: list[str] = field(default_factory=list)
    error: str | None = None

    def to_dict(self) -> dict[str, Any]:
        return {
            "repo": self.repo,
            "provider": self.provider,
            "rules": self.rules,
            "skills": self.skills,
            "mcp_servers": self.mcp_servers,
            "non_portable_mcp": self.non_portable_mcp,
            "system_prompt_fragments": self.system_prompt_fragments,
            "notes": self.notes,
            "error": self.error,
        }

    @property
    def is_empty(self) -> bool:
        """True when the repo declares nothing portable AND nothing detected.

        Lets the UI render an honest "no agent config in this repo" state
        instead of an all-zero card that looks broken.
        """
        return not (
            self.rules
            or self.skills
            or self.mcp_servers
            or self.non_portable_mcp
            or self.system_prompt_fragments
        )


# ─── Provider archive URLs ────────────────────────────────────────────────────
#
# Both GitHub and GitLab expose a "download the default branch as a tarball"
# endpoint that needs only the user's existing token — no clone, no git binary.
# We deliberately do NOT pin a branch: each provider's archive endpoint defaults
# to the repo's default branch (HEAD), which is exactly "what's in git right
# now" that the UI asks for.


def _github_tarball_url(host: str, repo: str) -> str:
    # host is e.g. "github.com" (cloud) or an enterprise host. The REST API
    # host for cloud is api.github.com; enterprise is <host>/api/v3.
    api = (
        "https://api.github.com"
        if host in ("github.com", "", None)
        else f"https://{host}/api/v3"
    )
    return f"{api}/repos/{repo}/tarball"


def _gitlab_archive_url(host: str, repo: str) -> str:
    base = f"https://{host or 'gitlab.com'}"
    # GitLab wants the project path URL-encoded as a single :id segment.
    from urllib.parse import quote

    pid = quote(repo, safe="")
    return f"{base}/api/v4/projects/{pid}/repository/archive.tar.gz"


def _auth_headers(provider: str, token: str) -> dict[str, str]:
    if provider == "gitlab":
        # GitLab accepts the OAuth/PAT either header; Bearer works for both.
        return {"Authorization": f"Bearer {token}"}
    # GitHub: Bearer is accepted for both PATs and OAuth/app tokens.
    return {
        "Authorization": f"Bearer {token}",
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
    }


def _archive_url(provider: str, host: str, repo: str) -> str | None:
    if provider == "github":
        return _github_tarball_url(host, repo)
    if provider == "gitlab":
        return _gitlab_archive_url(host, repo)
    # Other providers (bitbucket, azure_devops, …) aren't wired yet — the
    # caller surfaces a friendly "preview not supported for <provider>" note.
    return None


# ─── Tarball download + hardened extraction ───────────────────────────────────


def _safe_extract(tar: tarfile.TarFile, dest: Path) -> None:
    """Extract ``tar`` into ``dest``, dropping anything unsafe.

    Path-traversal hardened: members whose resolved path escapes ``dest`` (via
    ``..`` or an absolute path) are skipped, as are symlinks/hardlinks and any
    single member larger than ``_MAX_MEMBER_BYTES``. We only need regular files
    and dirs for the config loaders, so dropping links is both safe and
    sufficient.
    """
    dest_resolved = dest.resolve()
    for member in tar.getmembers():
        if member.issym() or member.islnk():
            continue
        if member.isfile() and member.size > _MAX_MEMBER_BYTES:
            logger.warning(
                "repo_preview: dropping oversized member %s (%d bytes)",
                member.name,
                member.size,
            )
            continue
        target = (dest / member.name).resolve()
        try:
            target.relative_to(dest_resolved)
        except ValueError:
            logger.warning(
                "repo_preview: dropping path-traversal member %s", member.name
            )
            continue
        # Safe member — extract just this one.
        tar.extract(member, path=dest)


async def _download_archive(url: str, headers: dict[str, str]) -> bytes:
    """Download an archive, capped at ``_MAX_ARCHIVE_BYTES``.

    Streams the body so we can abort the moment the cap is exceeded rather than
    buffering an unbounded response. ``follow_redirects`` is on because
    GitHub's /tarball 302-redirects to a codeload URL.
    """
    timeout = httpx.Timeout(_READ_TIMEOUT_S, connect=_CONNECT_TIMEOUT_S)
    async with httpx.AsyncClient(
        follow_redirects=True, timeout=timeout
    ) as client:
        async with client.stream("GET", url, headers=headers) as resp:
            resp.raise_for_status()
            buf = io.BytesIO()
            total = 0
            async for chunk in resp.aiter_bytes():
                total += len(chunk)
                if total > _MAX_ARCHIVE_BYTES:
                    raise ValueError(
                        f"repo archive exceeds {_MAX_ARCHIVE_BYTES} byte cap"
                    )
                buf.write(chunk)
            return buf.getvalue()


def _archive_root(extract_dir: Path) -> Path:
    """Both GitHub & GitLab tarballs wrap everything in ONE top-level dir
    (``<owner>-<repo>-<sha>/`` or ``<repo>-<branch>-<sha>/``). Return that dir
    so the loaders see the repo root; fall back to ``extract_dir`` if the
    archive was flat (defensive)."""
    try:
        children = [c for c in extract_dir.iterdir() if c.is_dir()]
    except OSError:
        return extract_dir
    # A well-formed archive has exactly one top-level dir.
    if len(children) == 1:
        return children[0]
    return extract_dir


# ─── Public entry point ───────────────────────────────────────────────────────


def _classify_repo_tree(
    repo_root: Path, repo: str, provider: str
) -> RepoConfigPreview:
    """Run the SAME loaders + classifier the importer uses over an extracted
    repo tree, producing per-category NAMES (not just counts).

    This is the single source of truth shared with `/sync`: it calls
    ``core._load_repo_*`` and ``core.classify_mcp_entry`` directly, so a
    preview can never disagree with what an actual import would do.
    """
    preview = RepoConfigPreview(repo=repo, provider=provider)

    # Rules: (stem, content) pairs in priority order, in-batch deduped.
    rules, _dup = core._load_repo_microagents(repo_root)
    preview.rules = [stem for stem, _content in rules]

    # System-prompt fragments: (label, content). We only surface the labels.
    frags = core._load_repo_system_prompt_fragments(repo_root)
    preview.system_prompt_fragments = [label for label, _content in frags]

    # Skills: detected-only names under .claude/skills/*/SKILL.md.
    preview.skills = core._load_repo_skills(repo_root)
    if preview.skills:
        preview.notes.append(
            f"skills detected ({len(preview.skills)}): "
            f"{', '.join(preview.skills)} — skills aren't imported into your "
            "account, but they auto-load inside chats started from this repo."
        )

    # MCP servers: classify each .cursor/mcp.json entry the importer way.
    entries = core._load_repo_mcp(repo_root)
    for entry in entries:
        name = entry.get("name")
        if not isinstance(name, str) or not name.strip():
            # Fall back to a URL-host name so a nameless remote entry still
            # shows something meaningful instead of being dropped silently.
            url = entry.get("url")
            name = (core._name_from_url(url) if isinstance(url, str) else None) \
                or "(unnamed)"
        reason = core._is_non_portable_mcp(entry)
        if reason:
            preview.non_portable_mcp.append(name)
            # Mirror the importer's portability_warnings shape: "<name>: <why>".
            preview.notes.append(f"{name}: {reason}")
        else:
            preview.mcp_servers.append(name)

    if preview.system_prompt_fragments:
        preview.notes.append(
            "system-prompt fragments seen "
            f"({len(preview.system_prompt_fragments)}): "
            f"{', '.join(preview.system_prompt_fragments)} — these fold into "
            "the agent's instructions inside chats started from this repo."
        )
    return preview


async def preview_repo_config(
    *,
    repo: str,
    provider: str,
    token: str,
    host: str,
) -> RepoConfigPreview:
    """Fetch ``repo``'s default-branch config from git and classify it.

    Never raises for an expected failure (private repo the token can't read,
    unsupported provider, network blip): those land in ``preview.error`` so the
    caller returns a 200 with a per-repo error the UI can show inline, rather
    than failing the whole multi-repo list on one bad repo.
    """
    url = _archive_url(provider, host, repo)
    if url is None:
        return RepoConfigPreview(
            repo=repo,
            provider=provider,
            error=f"Live config preview isn't supported for {provider} yet.",
        )
    try:
        raw = await _download_archive(url, _auth_headers(provider, token))
    except httpx.HTTPStatusError as exc:
        code = exc.response.status_code
        if code in (401, 403):
            msg = "Your git token can't read this repo (or its access expired)."
        elif code == 404:
            msg = "Repo not found, or its default branch is empty."
        else:
            msg = f"Git provider returned HTTP {code} fetching the repo."
        return RepoConfigPreview(repo=repo, provider=provider, error=msg)
    except (httpx.HTTPError, ValueError) as exc:
        logger.warning("repo_preview: download failed for %s: %s", repo, exc)
        return RepoConfigPreview(
            repo=repo,
            provider=provider,
            error="Couldn't fetch this repo from git (network or size limit).",
        )

    try:
        with tempfile.TemporaryDirectory(prefix="oh-repo-preview-") as tmp:
            extract_dir = Path(tmp)
            with tarfile.open(fileobj=io.BytesIO(raw), mode="r:*") as tar:
                _safe_extract(tar, extract_dir)
            repo_root = _archive_root(extract_dir)
            return _classify_repo_tree(repo_root, repo, provider)
    except (tarfile.TarError, OSError) as exc:
        logger.warning("repo_preview: extract/classify failed for %s: %s", repo, exc)
        return RepoConfigPreview(
            repo=repo,
            provider=provider,
            error="Couldn't read the repo archive (it may be corrupt).",
        )

