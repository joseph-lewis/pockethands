#!/usr/bin/env bash
# sync.sh — mirror Cursor's MCP / rule / skill config into Claude Code locations.
#
# Per-project mirrors:
#   <repo>/.cursor/mcp.json mcpServers → <repo>/.mcp.json (project-scope Claude MCPs)
#   <repo>/.cursor/rules/*.{md,mdc}    → <repo>/CLAUDE.md (aggregated)
#   <repo>/.cursor/skills/<name>/      → <repo>/.claude/skills/<name>/
#
# Global mirrors (--global-only or implied by --all):
#   ~/.cursor/mcp.json mcpServers      → claude mcp add-json --scope user (already done; this verifies + adds missing)
#   ~/.cursor/skills/<name>/           → ~/.claude/skills/<name>/   (whitelist only — see SKIP_GLOBAL_SKILLS)
#   ~/.cursor/rules/*.md               → already lives in ~/.claude/CLAUDE.md (we don't auto-overwrite)
#
# Safety:
#   - Backs up any file we modify to <file>.bak-YYYYMMDDHHMMSS the first time.
#   - Idempotent: re-running is safe and produces no diff if nothing changed.
#   - --dry-run shows the plan without writing anything.

set -uo pipefail

PROJECTS_ROOT_DEFAULT="/Users/bigsms/src/Projects"

DRY_RUN=0
SCOPE="auto"   # auto | global-only | project-only
SINGLE_PROJECT=""
PROJECTS_ROOT="$PROJECTS_ROOT_DEFAULT"

# Skills that are Cursor-only by design — never copied to ~/.claude/skills/
SKIP_GLOBAL_SKILLS=("ralph" "sync-cursor-to-claude")

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=1; shift ;;
    --all) SCOPE="auto"; shift ;;
    --global-only) SCOPE="global-only"; shift ;;
    --project) SINGLE_PROJECT="$2"; SCOPE="project-only"; shift 2 ;;
    --projects-root) PROJECTS_ROOT="$2"; shift 2 ;;
    -h|--help)
      sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) echo "Unknown flag: $1" >&2; exit 2 ;;
  esac
done

C_GREEN='\033[0;32m'; C_YELLOW='\033[0;33m'; C_BLUE='\033[0;34m'; C_RED='\033[0;31m'; C_RESET='\033[0m'
say()  { printf "${C_BLUE}[sync]${C_RESET} %s\n" "$*"; }
ok()   { printf "${C_GREEN}  ✓${C_RESET} %s\n" "$*"; }
warn() { printf "${C_YELLOW}  ⚠${C_RESET} %s\n" "$*"; }
err()  { printf "${C_RED}  ✗${C_RESET} %s\n" "$*" >&2; }
dry()  { printf "${C_YELLOW}  [dry-run]${C_RESET} would: %s\n" "$*"; }

do_or_dry() {
  # Args: human-readable description, then the command
  local desc="$1"; shift
  if [[ "$DRY_RUN" -eq 1 ]]; then
    dry "$desc"
  else
    "$@"
    if [[ $? -eq 0 ]]; then
      ok "$desc"
    else
      err "$desc — command failed: $*"
    fi
  fi
}

backup_if_exists() {
  local f="$1"
  [[ -f "$f" ]] || return 0
  # Already backed up before? skip
  ls "${f}".bak-* >/dev/null 2>&1 && return 0
  local bak="${f}.bak-$(date -u +%Y%m%d%H%M%S)"
  if [[ "$DRY_RUN" -eq 1 ]]; then
    dry "backup $f → $bak"
  else
    cp "$f" "$bak"
    ok "backed up $f"
  fi
}

# -------- Global MCP sync --------
sync_global_mcps() {
  say "Global MCP sync (Cursor → Claude user scope)"
  local cursor_global="$HOME/.cursor/mcp.json"
  if [[ ! -f "$cursor_global" ]]; then
    warn "no ~/.cursor/mcp.json — skipping"
    return
  fi

  # Build the list of Cursor global MCPs
  local cursor_names
  cursor_names="$(python3 -c "
import json
c = json.load(open('$cursor_global'))
for name in sorted(c.get('mcpServers', {}).keys()):
    print(name)
")"
  # And what Claude already has
  local claude_names
  claude_names="$(claude mcp list 2>/dev/null | awk -F: '/^[a-zA-Z0-9_-]+:/ {print $1}' | sort -u || true)"

  local added=0 skipped=0
  while IFS= read -r name; do
    [[ -z "$name" ]] && continue
    if echo "$claude_names" | grep -qx "$name"; then
      ok "$name (already in Claude)"
      skipped=$((skipped+1))
    else
      local entry
      entry="$(python3 -c "
import json
c = json.load(open('$cursor_global'))
print(json.dumps(c['mcpServers']['$name']))
")"
      if [[ "$DRY_RUN" -eq 1 ]]; then
        dry "claude mcp add-json --scope user $name '<entry>'"
      else
        if claude mcp add-json --scope user "$name" "$entry" 2>&1 | grep -q "Added"; then
          ok "added $name to Claude"
          added=$((added+1))
        else
          err "failed to add $name"
        fi
      fi
    fi
  done <<<"$cursor_names"

  say "Global MCP sync: $added added, $skipped already present"
}

# -------- Global skills sync --------
sync_global_skills() {
  say "Global skills sync (Cursor → ~/.claude/skills/)"
  local cursor_skills_dir="$HOME/.cursor/skills"
  local claude_skills_dir="$HOME/.claude/skills"

  [[ -d "$cursor_skills_dir" ]] || { warn "no ~/.cursor/skills/ — skipping"; return; }

  if [[ "$DRY_RUN" -eq 0 ]]; then
    mkdir -p "$claude_skills_dir"
  fi

  for skill_dir in "$cursor_skills_dir"/*/; do
    [[ -d "$skill_dir" ]] || continue
    local skill_name
    skill_name="$(basename "$skill_dir")"

    # Skip-listed?
    local skip=0
    for s in "${SKIP_GLOBAL_SKILLS[@]}"; do
      [[ "$s" == "$skill_name" ]] && skip=1 && break
    done
    if [[ "$skip" -eq 1 ]]; then
      ok "$skill_name (skipped — Cursor-only by design)"
      continue
    fi

    local target="$claude_skills_dir/$skill_name"
    if [[ -d "$target" ]]; then
      # Compare timestamps — only copy if source is newer
      local src_ts dst_ts
      src_ts="$(stat -f %m "$skill_dir/SKILL.md" 2>/dev/null || echo 0)"
      dst_ts="$(stat -f %m "$target/SKILL.md" 2>/dev/null || echo 0)"
      if [[ "$src_ts" -le "$dst_ts" ]]; then
        ok "$skill_name (up to date)"
        continue
      fi
    fi

    do_or_dry "mirror skill $skill_name → $target" \
      bash -c "rm -rf '$target' && cp -R '$skill_dir' '$target'"
  done
}

# -------- Per-project MCP sync --------
sync_project_mcps() {
  local proj="$1"
  local cursor_mcp="$proj/.cursor/mcp.json"
  local claude_mcp="$proj/.mcp.json"

  [[ -f "$cursor_mcp" ]] || return 0

  say "$(basename "$proj")/.cursor/mcp.json → .mcp.json"

  # Read Cursor's mcpServers block
  local servers_json
  servers_json="$(python3 -c "
import json, sys
c = json.load(open('$cursor_mcp'))
print(json.dumps(c.get('mcpServers', {}), indent=2))
")"

  if [[ "$servers_json" == "{}" ]]; then
    warn "no mcpServers in $cursor_mcp; nothing to do"
    return
  fi

  if [[ ! -f "$claude_mcp" ]]; then
    # Easy path: create fresh
    do_or_dry "create $claude_mcp" \
      bash -c "echo '{\"mcpServers\": $servers_json}' | python3 -m json.tool > '$claude_mcp'"
  else
    # Merge: keep existing Claude entries, add missing Cursor ones
    backup_if_exists "$claude_mcp"
    local before after added
    before="$(python3 -c "import json; print(len(json.load(open('$claude_mcp')).get('mcpServers', {})))")"

    if [[ "$DRY_RUN" -eq 1 ]]; then
      added="$(python3 -c "
import json
existing = json.load(open('$claude_mcp')).get('mcpServers', {})
cursor = json.load(open('$cursor_mcp')).get('mcpServers', {})
missing = [k for k in cursor if k not in existing]
print(','.join(missing) or '(none)')
")"
      dry "merge $claude_mcp (would add: $added)"
    else
      python3 -c "
import json
m_claude = json.load(open('$claude_mcp'))
m_claude.setdefault('mcpServers', {})
m_cursor = json.load(open('$cursor_mcp')).get('mcpServers', {})
for k, v in m_cursor.items():
    if k not in m_claude['mcpServers']:
        m_claude['mcpServers'][k] = v
json.dump(m_claude, open('$claude_mcp', 'w'), indent=2)
"
      after="$(python3 -c "import json; print(len(json.load(open('$claude_mcp')).get('mcpServers', {})))")"
      local added_n=$((after - before))
      ok "merged $claude_mcp (+$added_n new MCP entries)"
    fi
  fi
}

# -------- Per-project rule aggregation → CLAUDE.md --------
sync_project_rules() {
  local proj="$1"
  local rules_dir="$proj/.cursor/rules"
  local claude_md="$proj/CLAUDE.md"

  [[ -d "$rules_dir" ]] || return 0
  # Are there any rules at all?
  local rule_files
  rule_files=$(find "$rules_dir" -maxdepth 1 -type f \( -name "*.md" -o -name "*.mdc" \) | sort)
  [[ -z "$rule_files" ]] && return 0

  say "$(basename "$proj")/.cursor/rules/*.{md,mdc} → CLAUDE.md"

  # If a CLAUDE.md already exists and DOESN'T have our sync marker, back it up and prepend.
  local generated_block
  generated_block="$(python3 -c "
import os, re, glob
rule_files = sorted(glob.glob('$rules_dir/*.md') + glob.glob('$rules_dir/*.mdc'))
out = []
out.append('<!-- BEGIN: synced-from-cursor-rules (managed by ~/.cursor/skills/sync-cursor-to-claude) -->')
out.append('')
out.append('# Project Rules (synced from Cursor)')
out.append('')
out.append('These rules are auto-synced from \`.cursor/rules/\`. Edits should go in the .mdc files, then re-run \`sync-cursor-to-claude\`.')
out.append('')
for f in rule_files:
    name = os.path.basename(f)
    content = open(f).read()
    # Strip frontmatter if present
    body = re.sub(r'^---\n.*?\n---\n', '', content, count=1, flags=re.S)
    out.append(f'## From: {name}')
    out.append('')
    out.append(body.rstrip())
    out.append('')
out.append('<!-- END: synced-from-cursor-rules -->')
print('\n'.join(out))
")"

  if [[ -f "$claude_md" ]]; then
    # CLAUDE.md exists. If it has our markers, replace the block in place. Otherwise prepend.
    if grep -q '<!-- BEGIN: synced-from-cursor-rules' "$claude_md"; then
      if [[ "$DRY_RUN" -eq 1 ]]; then
        dry "rewrite synced block in $claude_md"
      else
        backup_if_exists "$claude_md"
        python3 -c "
import re, sys
p = '$claude_md'
content = open(p).read()
new_block = '''$generated_block'''
pattern = r'<!-- BEGIN: synced-from-cursor-rules.*?<!-- END: synced-from-cursor-rules -->'
content = re.sub(pattern, new_block, content, flags=re.S)
open(p, 'w').write(content)
"
        ok "rewrote synced block in $claude_md"
      fi
    else
      if [[ "$DRY_RUN" -eq 1 ]]; then
        dry "prepend synced block to existing $claude_md (manual content preserved)"
      else
        backup_if_exists "$claude_md"
        python3 -c "
p = '$claude_md'
existing = open(p).read()
new = '''$generated_block''' + '\n\n---\n\n# (Existing CLAUDE.md content below)\n\n' + existing
open(p, 'w').write(new)
"
        ok "prepended synced block to $claude_md"
      fi
    fi
  else
    if [[ "$DRY_RUN" -eq 1 ]]; then
      dry "create $claude_md"
    else
      echo "$generated_block" > "$claude_md"
      ok "created $claude_md"
    fi
  fi
}

# -------- Per-project skills sync --------
sync_project_skills() {
  local proj="$1"
  local cursor_skills="$proj/.cursor/skills"
  local claude_skills="$proj/.claude/skills"

  [[ -d "$cursor_skills" ]] || return 0
  local skills
  skills=$(ls -d "$cursor_skills"/*/ 2>/dev/null)
  [[ -z "$skills" ]] && return 0

  say "$(basename "$proj")/.cursor/skills/* → .claude/skills/"

  if [[ "$DRY_RUN" -eq 0 ]]; then
    mkdir -p "$claude_skills"
  fi

  for skill_dir in $skills; do
    local skill_name
    skill_name="$(basename "$skill_dir")"
    local target="$claude_skills/$skill_name"

    if [[ -d "$target" ]]; then
      local src_ts dst_ts
      src_ts="$(stat -f %m "$skill_dir/SKILL.md" 2>/dev/null || echo 0)"
      dst_ts="$(stat -f %m "$target/SKILL.md" 2>/dev/null || echo 0)"
      if [[ "$src_ts" -le "$dst_ts" ]]; then
        ok "$skill_name (up to date)"
        continue
      fi
    fi

    do_or_dry "mirror skill $skill_name → $target" \
      bash -c "rm -rf '$target' && cp -R '$skill_dir' '$target'"
  done
}

# -------- Main --------
echo ""
say "Cursor → Claude sync"
say "Mode: $([[ $DRY_RUN -eq 1 ]] && echo 'DRY-RUN' || echo 'apply')"
echo ""

if [[ "$SCOPE" == "global-only" || "$SCOPE" == "auto" ]]; then
  sync_global_mcps
  echo ""
  sync_global_skills
  echo ""
fi

if [[ "$SCOPE" == "project-only" || "$SCOPE" == "auto" ]]; then
  projects=()
  if [[ -n "$SINGLE_PROJECT" ]]; then
    projects=("$SINGLE_PROJECT")
  else
    # Find all repos with .cursor/ under PROJECTS_ROOT (bash 3.2 compatible — no mapfile)
    while IFS= read -r line; do
      [[ -n "$line" ]] && projects+=("$line")
    done < <(find "$PROJECTS_ROOT" -maxdepth 4 -type d -name ".cursor" -not -path '*/node_modules/*' 2>/dev/null | sed 's|/.cursor$||' | sort -u)
  fi

  for proj in "${projects[@]:-}"; do
    [[ -z "$proj" ]] && continue
    [[ -d "$proj" ]] || continue
    echo ""
    say "--- $proj ---"
    sync_project_mcps "$proj"
    sync_project_rules "$proj"
    sync_project_skills "$proj"
  done
fi

echo ""
say "Sync complete."
