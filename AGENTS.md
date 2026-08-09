# AGENTS.md

## MANDATORY: read the universal agent rules first

This project opts into shared agent guidance while keeping its own documents
authoritative for project-specific rules and design.

- Repository: `git@github.com:exodist/Agents.git`
- Expected location: `~/projects/Agents`

If `~/projects/Agents` does not exist, clone it before doing anything else:

    git clone git@github.com:exodist/Agents.git ~/projects/Agents

Then read `~/projects/Agents/AGENTS.md` and follow the shared guidance this
project has adopted. It points at task-specific guides and procedures.

All documents in THIS repository take priority over the shared repository.
Read the project documents named below; `AGENTS_OVERRIDE.md` records
declarations and explicit shared-rule overrides when present.

---

## What this project is

`DBIx::QuickORM` is a ground-up rewrite of an ORM where the live database is
canonical. Earlier attempts were experimental; this implementation has no
backward-compatibility contract with them. Everything ships in one
distribution under the `DBIx::QuickORM` namespace.

One `DBIx::QuickORM` object maintains a primary reconnectable database
connection. Schema metadata comes from live introspection, with explicit user
overrides filling gaps and winning on conflict. Rows maintain stored, pending,
and inflated views through transaction/savepoint state. Optional deduplication
and cache layers manage row identity and query reuse, while type classes
inflate and deflate values such as JSON, UUIDs, and datetimes.

CPAN distribution name: `DBIx-QuickORM`

---

## Canonical sources of truth

1. **`ARCHITECTURE.md`** — authoritative implementation and design contract.
2. **`AGENTS_OVERRIDE.md`** — project declarations, explicit overrides, and
   prior owner rulings.
3. **`TESTING.md`** — project-specific additions to the shared test policy.
4. **This file** — project context and conventions.

If another document or the implementation appears to conflict with
`ARCHITECTURE.md`, stop and flag the inconsistency. Do not silently choose the
other source.

---

## Reference trees

Earlier experimental implementations live in `old*/` directories at the
repository root (`old/`, `old1/`, `old2/`, and later numbered variants). Read
them for prior art and components worth adapting. The current implementation
owns its decisions and is not bound by their behavior.

The shared reference-tree restrictions apply to every `old*/` directory.

---

## Testing

Read `TESTING.md` for this project's command, namespace/layout details,
database setup, timing diagnostics, and strict layout gate.

This database project opts into `~/projects/Agents/DATABASES.md`. The shared
operational guidance there is subordinate to this project's architecture and
test instructions.

---

## Dependency rules

- `DBD::SQLite` is the required default backend.
- Non-default database drivers are loaded only for matching DSNs and belong in
  Suggests or Recommends rather than hard prerequisites.
- Flavor-specific helpers, including `DateTime::Format::*`, are optional when
  only one database flavor needs them.

---

## Architecture quick-reference

- Use `Object::HashBase` for objects and `Role::Tiny` for roles; they compose.
- Use `parent` for inheritance, not `base`.
- The row layer uses hand-written SQL on `DBI`, optionally aided by
  `SQL::Abstract`; never use `DBIx::Class`.
- The default SQLite path uses `DBD::SQLite` directly. `DBIx::QuickDB` is for
  ephemeral test setup and non-default database flavors.
- The live database is canonical. Introspection supplies schema metadata;
  explicit user overrides fill gaps and win on conflict.
- This distribution ships no schema. Tests create the schema they need.
