# T-D1a — Resolved as NO-OP (precondition not met)

> Tracker line: **T-D1a** *(only if §2 finds no repo identity on the record)* —
> additively persist `repo_full_name` (+ ref) on `WebSiteRecord` /
> `_persist_site_record`.

## Decision: NO server change required.

T-D1a is **conditional** — it only applies *"if §2 finds no repo identity on the
record."* T-D1 (see `identity.md`) already resolved §2 and found that the record
**already carries repo identity**. Re-verified from source this iteration:

`.pockethands-patches/v0/openhands/server/routes/web_registry.py:121-151`

```python
@dataclass
class WebSiteRecord:
    slug: str
    user_id: str
    repo: str                 # <-- repo identity, "owner/name"
    git_provider: str
    ref: Optional[str] = None
    ...

    def to_public(self) -> dict[str, Any]:
        return {
            'slug': self.slug,
            'repo': self.repo,            # <-- exposed publicly
            'gitProvider': self.git_provider,
            'ref': self.ref,
            ...
        }
```

The persisted record carries `repo` (normalized `owner/name`, the exact join key
the Flutter client already sends as `fullName`), plus `git_provider` and `ref`,
and all three are surfaced by `to_public()` on `GET /api/v1/web/sites`.

## Consequence

- **No additive field, no `_persist_site_record` change, no server overlay edit,
  no image rebuild, no live-verify** — none of T-D1a's deliverables are needed
  because its guarding precondition is false.
- The dedup join the client will implement in **T-D2** is simply
  `record.repo == fullName` (string equality, both normalized `owner/name`), per
  `identity.md` §3.
- No regression risk: this iteration makes **zero** code changes (doc-only).

This file exists so the no-op is auditable; the box is checked because the
conditional task is fully resolved (the condition evaluated to "do nothing").
