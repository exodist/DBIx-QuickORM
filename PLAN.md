# PLAN.md

Working plan for `DBIx::QuickORM`. The design is in `ARCHITECTURE.md`.
Agent-facing. Update it as decisions are made. Move a decided item into
`ARCHITECTURE.md` (and `RULINGS.md` when it meets that file's bar) and delete
it here.

---

## Build history

Milestones 1-12 were built in this order on `mvp2`, which merged to master.

Each milestone ran on every backend before the next started (`RULINGS.md`,
"Every backend from the first cut"). The complexity auditor ran throughout
(`AGENTS.md`). Code ported from the first MVP or old3 (both in the archive, `AGENTS.md`) was
adapted to this design, not copied wholesale.

1. **Scaffold.** `lib/DBIx/QuickORM.pm` with POD, `dist.ini` prerequisites,
   the `DBIx::QuickORM::Role` namespace package, and the test helper
   `t/lib/DBIx/QuickORM/Test.pm` with the database matrix and `~/dbs`
   discovery (`ARCHITECTURE.md` section 14). Measure the suite's memory peak
   once it runs and record the cap in `AGENTS.md`.
2. **Connect.** Arguments, the one connector, handle checks, driver table,
   dialect choice, session UTF-8 and time zone, namespace check, Connection
   object, pid check and automatic reconnect (section 4).
3. **Map.** Per-dialect scans: tables, columns (with `db_type`, `type`,
   `size`, affinity), primary keys, unique keys, foreign keys. Map setup:
   autotype resolution (types are stubs until milestone 6), `types`, virtual
   `fks`, `omit` / `default_fields`, `row_classes`, deep clone of a passed map
   (section 5). Tests compare scanned maps for the same portable DDL across
   backends.
4. **Lookup table.** Levels, weak and strong holding, ingest rules, canon
   checks, `clear_cache` (section 6). Unit-testable without a database.
5. **Primitives.** `insert`, `update_row` (CAS, `auto_cas`), `delete_row`,
   `refresh_row`, the query primitive, the shared `WHERE` helper, RETURNING
   handling and primary key discovery, deflation with `raw`, classified errors
   (sections 8, 9).
6. **Types and rows.** Type role, autotype checks, JSON and UUID. The row role
   and `DBIx::QuickORM::Row` with inflation cache and not-fetched auto-fetch,
   and row class resolution (sections 7, 11). Then DateTime and its Lazy
   wrapper, ported from the first MVP using `DateTime::Format::*` where they
   fit, and reviewed by a Fable complexity auditor for anything it can drop.
7. **Transactions.** Txn object and coderef forms, savepoints, the lookup
   level transitions, retry of root blocks (section 10.1).
8. **Handles.** Sources, the SQL builder role and SQL::Abstract builder,
   handle modifiers, iterators, table-handle delegation, bulk update and
   delete, value markers, `follow_fk` (sections 8.5, 10).
9. **Bulk insert.** `insert_many` (section 8.4).
10. **Class-based definition.** `DBIx::QuickORM::DSL` and
    `DBIx::QuickORM::ORM` (section 13).
11. **Joins and aggregation.** `Source::Join`, `DBIx::QuickORM::JoinRow`,
    `join`/`inner_join`/`left_join`, `group_by`, `having`, and computed
    `fields` (sections 10.7, 10.8). Sources take over turning fetched rows
    into results. A table source ingests and wraps, and a query source
    passes through. A computed source gives aggregate rows, or hashrefs when
    the row class is undef. A join source splits, ingests each component,
    and builds join rows.
12. **Async, aside, forked.** Ported from the first MVP, then reviewed by a
    Fable complexity auditor for code the lookup table and simpler
    transactions make unnecessary (section 12).
13. **Review gates** from `AGENTS.md`, then the owner's review of the MVP.

---

## Open decisions

None open.

Walk new ones one at a time with
`~/projects/Agents/skills/decision-discussion/SKILL.md`, after checking
`RULINGS.md` and precedent for an obvious answer.

---

## Upstream fixes to adopt

- **DBD::MariaDB > 1.24 with PR #247 ("Fix Inactive Destroy", merged
  2026-11-18) and #250 (double free).** Once released, raise the minimum
  version and drop `release_inherited` and the END block in
  `Dialect/MySQL.pm`: the release honors `InactiveDestroy` at exit, so a
  forked child no longer kills the parent's session.
- **DBD::Pg #218** (use-after-free / shared-socket read after an async
  statement under InactiveDestroy): once fixed, drop the `%PENDING` registry,
  the END block, and the statement-attribute reset in
  `Connection::release_inherited` (the child's PostgreSQL socket is pointed at
  `/dev/null` so it cannot read the parent's pending result).
  Known flake until then: lab run 7 saw the child in Background.t's
  child_exit test segfault in DBD::Pg's exit cleanup on 32-bit Debian
  with perl 5.34 (1 run in 21, and a rerun passes). Not skipped: the owner
  chose to record it rather than widen the skip list.
- **DBD::DuckDB PR #56** (temporal rendering) fixes the microsecond
  leading-zero bug. Once it is released, raise the minimum version and drop
  the known limitation. **#51** (UTF-8): once a string mode exists, drop
  `text_from_db` / `text_to_db`.
- **DBD::DuckDB #54** (`rollback` leaves a transaction open, so the next
  `begin_work` dies): once fixed, drop the workaround comment in
  `t/acceptance/Manual/Dialects.t`. QuickORM itself is unaffected, it sends
  `BEGIN` as SQL.

---

## TODO

Not scheduled. Each needs the owner's ruling before work starts.

- Third-party dialects (wanted: the owner needs an Exasol dialect on a
  proprietary driver that cannot ship on CPAN). A way to name a dialect class
  for an ORM or Connection in place of the fixed driver map in
  `Dialect::for_dbh`, and the dialect keys hardcoded across the code
  (`postgresql`, `mysql`, `mariadb`, `any_mysql`, `any`, ...) coming from
  the dialects instead, so a new dialect needs no change elsewhere. The
  dialect method set then becomes a documented contract.
- Collapsing join results into nested parent/children structures.
- Right, full, and cross joins, and joins starting from query sources.
- Handle `distinct`.
- Empty inserts (`DEFAULT VALUES` / `() VALUES ()`) on tables with a primary
  key, for rows created only to allocate a key.
- Carrying a primary key over to query-source rows where the original source
  makes it easy and sane.
- Row setters and `save` (row classes in that style are possible already).
- `is_deflated` on types, for scalars `is_inflated` cannot classify.
- An array type for PostgreSQL array columns.
- zstd compression for forked results.
- `connection_lost` retry with in-doubt detection, and retry outside
  transaction blocks.
- Precise invalidation after bulk update and delete (RETURNING the keys),
  keeping the table's other held rows instead of clearing the table.
  `delete(mark_deleted => 1)` already learns the deleted keys to mark rows,
  but still clears the table.
- Per-row fallback for MySQL `insert_many` with `returning` and
  auto-increment keys. Forked staging for bulk insert.
- A fieldhash guard for dead weak lookup slots.
- Streaming iterators without `reset` or `last`.
- Dumping the map to a module and loading it back. Field records may hold
  code references (`format` hints), which cannot be dumped. They are left
  out and reattached from the ORM's arguments at load.
- Lookup by unique key, upsert.
- Several schemas or attached databases in one map.
- A translator between DBIx::Class and QuickORM rows and simple queries, for
  codebases that use both during a migration. See
  `AI_DOCS/2026-12-17-dbic-translator.md`.
- A section in DBIx::QuickORM::Manual::Transactions on choosing an isolation
  level: why the default is read committed, the read-modify-write race it
  allows, a `FOR UPDATE` read and an `sql()` increment as fixes, and when
  `txn(isolation => 'repeatable read')` is worth it, such as a report that
  needs one consistent view.
- Temporary views on MySQL and MariaDB, for example an ORM-side named view
  used as `FROM (<sql>) AS name`.
- `ON COMMIT DROP` / `DELETE ROWS` style options for temporary tables, if
  requested.
- Opt-in drop of a temporary table in `DESTROY` (`drop_on_destroy => 1`), and
  `$orm->drop_temps`, if requested.
- Real SQL foreign keys from temporary tables where a backend allows them
  (temp to temp on PostgreSQL and SQLite, temp to ordinary on SQLite).
- `drop(cascade => 1)` for a temporary table that temporary views read.
- A refresh helper for PostgreSQL materialized views.
- Declared base tables for views, so writes to a base table clear the
  views' cached rows.
- Hooks: on connect, on query, transaction callbacks.
- Field and table name aliases, and row identity.
- Migrations as a separate module.
- `DBD::mysql` support, only if a need appears.
