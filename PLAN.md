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

## Upsert

Spec: ARCHITECTURE.md section 8.6, RULINGS.md "2026-12-16 — Upsert". The work
is on branch `upsert`, cut from master. Each step below is one commit with
its own tests, its POD and example mirrors (so `t/acceptance/Examples.t`
passes at every commit), and its Changes bullet:

1. **Single-row upsert on the Connection, the ORM, and table handles.**
   - `Connection::upsert()`: option checks, the `by` check against the map,
     and the checks on `update`.
   - The native path: `supports_upsert()`, `upsert_sql()`, and
     `upsert_value_sql()` on the dialects, with the version gates, the
     MySQL and MariaDB value forms, and the DuckDB foreign key rule.
   - The MySQL any-key check.
   - The composed path.
   - The `upsert` kind in `_read_back()` and the read-back rules of section
     8.6.
   - ORM `upsert()` through `_primitive()` and the return rule.
   - The table handle method through `_row_table()`.
2. **Row methods.** `$row->upsert()` and `$row->find_or_insert()`. Both take
   the table from the row, croak on a stored row or rolled-back row data,
   and leave the row stored.
3. **`upsert_many()`.** The same-fields check, the duplicate-key croak,
   batches under `bind_limit()` and `byte_limit()`, one transaction for
   several statements, input-order results with the `IN` read-back,
   `count`, `void`, and `savepoint`.
4. **Manual.**
   - New page `DBIx::QuickORM::Manual::Upsert`, covering `upsert()`,
     `upsert_many()`, and `find_or_insert()`.
   - Listed in `Manual.pm` with the writing pages.
   - Mirrored in `t/acceptance/Manual/Upsert.t` and added to `@COVERED` in
     `t/acceptance/Examples.t`.
   - Short cross-references in `Manual::ReadBack`, `Manual::BulkInsert`,
     `Manual::Dialects`, and `Manual::DBIC`.

Tests, on every database set:

- The insert path and the update path for each `update` form, including
  `sql()` that reads the stored value through the table name, and `[]`.
- `by` on the primary key, on a unique key, and on a compound key, and
  refused for a set that is not a key, for an undef value, and for `sql()`.
- The default update set leaves the primary key and ORM-generated keys alone
  (a UUID-keyed table upserted by a unique email), and an empty default set changes nothing on conflict.
- The MySQL any-key case: a table with two unique keys, where the native
  statement would update the wrong row, takes the composed path and croaks
  with a unique-key error, the result PostgreSQL gives.
- DuckDB: an upsert that updates a row another table references succeeds
  through the composed path.
- PostgreSQL 9.3 and 9.4 run the composed path, and a forced composed path
  (by mocking `supports_upsert()`) runs on every set, on a keyed table and on
  a keyless table with a unique key.
- The race: two connections upsert the same new key at once. Both calls
  succeed, and one row results. The test skips where
  `supports_second_connection()` is false (DuckDB) and sets a busy timeout on
  SQLite.
- Read-back for each entry, including a read under `FOR UPDATE` of a row
  that `DO NOTHING` skipped, an unchanged row on the MySQL family (row count
  0), and `as_given` and `key_only` refused.
- Canon: an upsert that updates a cached row replaces its canon hash, a
  rollback leaves `refresh()` working, and an update of a primary key field
  forgets the old cached entry.
- Row methods on a vivified row and on a deleted row, croaks on a stored row
  and on rolled-back data, a hashref `update` deflated on a row, and
  `find_or_insert()` replacing the row's values.
- `upsert_many()`: rows with different fields croak, a duplicate key croaks,
  batches past `bind_limit()` (mocked low), input order with `RETURNING` and
  without, `DO NOTHING` rows read back through `IN`, `count`, `void` (which
  forgets the table's cached rows), and an empty list.

Follow-up, not fixed:

- **Composed `upsert_many()` generates keys twice.** `upsert_many()` plans
  every row with `_upsert_plan()`, which calls `_generate_keys()`, to check
  for duplicate `by` values and pick the path. The composed path then passes
  the original rows to `upsert()`, which plans them again and generates new
  keys. The first keys are thrown away, so the only cost is the extra work
  (one UUID per row on a table with an ORM-generated key). It is not a
  one-line fix: passing the planned values to `upsert()` needs `raw => 1`,
  which would also skip deflating a hashref `update`. A fix would let
  `_upsert_many_composed()` reuse each plan, through a private option on
  `upsert()` or by calling `_upsert_composed()` with it directly.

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
- Dialect-owned read-back strategies (owner, 2026-12-16): a way for a
  dialect to supply a whole read-back entry through a small, stable
  Connection API, so the MySQL-family `batch` entry, and any future
  single-dialect strategy, lives in its dialect. Motivating cases: the
  MySQL batch, SQL Server's `OUTPUT` placement and its `SCOPE_IDENTITY()`
  key read. See RULINGS.md 2026-12-16.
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
