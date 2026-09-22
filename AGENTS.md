# AGENTS.md

## MANDATORY: read the universal agent rules first

This project opts into shared agent guidance while keeping its own documents
authoritative for project-specific rules and design.

- Repository: `git@github.com:exodist/Agents.git`
- Default location: `~/projects/Agents`
- This project's location: as declared in `AGENTS_OVERRIDE.md` under "Agents
  repository location", when that section is present.
- Last synced: 7b453ab47791b86613d34e7bdcd3f0e861159bc2 (2026-09-22)

Use the declared location when there is one, otherwise the default. If no
checkout is there, **stop and ask the user** whether to clone it and where.
Never clone it for them, and never guess a location.

Shared documents spell their paths against the default location. When this
project declares another, read every such path against the declared one.

Check for pending syncs once, at the start of the session:

    git -C <location> log --oneline <last-synced-sha>..HEAD -- \
        AI_AND_LLM_POLICY.md templates/ agent_scripts/ SYNC.md

No output means nothing to apply. Otherwise follow "Staying in sync" in the
shared `AGENTS.md`: show the user what is pending and let them sync now or
skip it and carry on with what they came here to do. Never sync unasked.

Then read `AGENTS.md` in that checkout and follow the shared guidance this
project has adopted. It points at task-specific guides and procedures.

All documents in THIS repository take priority over the shared repository.
Read the project documents named below; `AGENTS_OVERRIDE.md` records
declarations and explicit shared-rule overrides when present.

<!--
  Everything above is verbatim boilerplate -- do not edit it.
  Everything below is this project's own content.

  Follow ~/projects/Agents/DOCUMENTATION.md. Keep only project-specific
  context here; record deliberate shared-rule differences in
  AGENTS_OVERRIDE.md.
-->

---

## What this project is

`DBIx::QuickORM` is a ground-up ORM rewrite. Its implementation architecture,
public API, and dependency policy have not been defined yet; the owner will
add the rewrite design separately. Do not infer a contract from an earlier
implementation or begin implementation without that design.

CPAN distribution name: `DBIx-QuickORM`

---

## Canonical sources of truth

1. **`AGENTS_OVERRIDE.md`** — this project's declarations and overrides.
2. **This file** — project context and conventions.

There is no implementation contract yet. When the owner commits the rewrite
design, add it here as the highest project-specific source of truth. Then stop
and flag any apparent conflict instead of silently following older material.

---

## Reference trees

Earlier experimental implementations live in the repository-root `old*/`
directories. They are prior art only; none defines the rewrite's behavior or
compatibility contract.

---

## Testing

```
~/projects/Agents/bin/agent-test-lock -- prove --timer -Ilib -j16 -r t/
```

The source and test trees do not exist yet. Use the shared testing policy when
the rewrite adds them. This database project also opts into
`~/projects/Agents/DATABASES.md`; project architecture will decide supported
backends and dependency classification.

---

## Project-specific pre-review gates

Beyond the three universal passes in `~/projects/Agents/AGENTS.md`, this
project also requires:

- Once `lib/` and `t/` exist, run the strict test-layout command recorded in
  `AGENTS_OVERRIDE.md`.

---

## Architecture status

No project-specific implementation architecture has been adopted for the
rewrite. The shared Perl conventions apply, but they do not answer design,
API, storage, backend, or dependency questions for this project.

---

## Complexity auditor

The rewrite is a from-scratch foundations effort. Treat all rewrite
implementation work as work the worktree rule covers for
`~/projects/Agents/skills/complexity-audit/SKILL.md`, and run the auditor for
it, whether or not that work uses a worktree.
