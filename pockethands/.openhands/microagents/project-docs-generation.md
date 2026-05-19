---
name: project-docs-generation
type: knowledge
triggers: []
agent: CodeActAgent
---

# Project Documentation Rule — `/docs` summaries

After completing significant work on this repo (new feature, architecture change, major bug fix, schema change, integration work, security fix, performance optimization), generate a summary markdown file at `pockethands/docs/{DESCRIPTIVE_NAME}.md`.

**DO create a `/docs` summary for:** new features or modules, architecture changes, major bug fixes that required investigation, schema changes, integration work, deployment/infrastructure changes, security fixes, performance optimizations.

**DO NOT create a `/docs` summary for:** typo fixes, comment additions, simple one-line bug fixes, routine CRUD operations on existing patterns, experimental work the user said is temporary.

Use UPPER_SNAKE_CASE filenames. Include YAML frontmatter: `tags`, `date`, `status`. Sections: Summary, What Changed, Architecture/Design Decisions, Key Files, Testing, Dependencies/Side Effects (use only the ones relevant to your change).
