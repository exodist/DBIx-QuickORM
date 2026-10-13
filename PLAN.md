# PLAN.md

Working plan for the MVP described in `ARCHITECTURE.md`. Agent-facing. Update
it as milestones land and decisions are made; move a decided item into
`ARCHITECTURE.md` (and `RULINGS.md` when it meets that file's bar) and delete
it here.

---

## Build order

Each milestone runs on every backend before the next starts (`RULINGS.md`,
"Every backend from the first cut"). The complexity auditor runs throughout
(`AGENTS.md`).

1. **Scaffold.** `lib/DBIx/QuickORM.pm` with POD, `dist.ini` prerequisites,
   and the test helper `t/lib/DBIx/QuickORM/Test.pm` with the database
   matrix and `~/dbs` discovery (`ARCHITECTURE.md` section 12).
2. **Connect.** Argument checking, the one connector, handle checks, driver
   table, dialect choice, namespace check, pid check, ownership links and
   checks (section 4).
3. **Map.** Per-dialect scan into the map; tests compare scanned maps for the
   same portable DDL across backends (section 5).
4. **Read path.** Builder interface and the SQL::Abstract builder, sources,
   handles, `find`, `where`, `one`, `iter`, `data_only`, the single row-build
   point, row getters (sections 6, 7).
5. **Types.** Type role, setter inspection and `form`, inflation cache, then
   the JSON, UUID, and DateTime types (sections 7.3, 9).
6. **Transactions.** Txn object and coderef forms, savepoints, state counter,
   stamps, stale-row handling (section 8).
7. **Writes.** Setters, dirty tracking, `save`, `update`, `insert`,
   `delete` (section 7.4).
8. **Row identity.** The three modes over the row-build point (section 10).
9. **Review gates** from `AGENTS.md`, then the owner's review of the MVP.

Transactions come before writes so writes are built against the stamp rules
from the start.

---

## Open decisions

None open. Walk new ones one at a time with
`~/projects/Agents/skills/decision-discussion/SKILL.md`, after checking
`RULINGS.md` and precedent for an obvious answer.

---

## Possible post-MVP

Not scheduled. Each needs its own decision before work starts.

- Dumping the map to a module and loading it back (startup cache).
- Foreign keys and links: following, fetching related rows, inserting related
  rows.
- Unique keys, lookup by unique key, upsert, find-or-insert.
- Views as sources, including writable views.
- Joins and multi-source rows.
- Handle modifiers beyond `where`: `order_by`, `limit`, field lists, `count`,
  `all`, `first`.
- Async, aside, and forked queries (designed for, `ARCHITECTURE.md`
  section 11).
- Reconnect.
- Classified database errors and retry with replay safety.
- Hooks: on connect, on query, transaction callbacks (`after_commit` and
  similar), named user savepoints.
- Row classes per table, generated accessors, accessor name aliasing.
- Automatic type selection from `db_type`; more built-in types.
- Other SQL builder implementations; a public per-handle builder setting.
- Compare-and-set writes, conflict ("desync") tracking.
- Row identity clearing by table or by row.
- Generated-column, trigger, and write-trust metadata.
- Several schemas or attached databases in one map.
- Migrations as a separate module.
- Selecting a `database` after connecting.
- Bulk insert.
- Copying rows from one ORM to another, as an explicit method.
- `DBD::mysql` support, only if a need appears.
