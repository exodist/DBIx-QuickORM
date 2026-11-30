# Temp tables, temp views, and scanned views

Decision record for the `view_temp` branch. Agent-facing. How the feature
works now is `ARCHITECTURE.md` section 10.9 (with 4.5, 5.1 to 5.3, and 10.1).
The rulings are in `RULINGS.md` under "2026-11-29 — Temp tables and views".
The owner's original proposal is the `view_temp` file at the repository root.

## Trigger

The owner asked for temporary tables and views created through the ORM, with
generated DDL, tracking of which transaction they belong to, the same
behavior on every dialect, and a way to use views. The proposal left views
and the transaction interaction open.

## Measured backend behavior (2026-11-29)

Probed on SQLite, DuckDB, PostgreSQL, MariaDB 11.8 and 13.2, MySQL 8.0 and 8.4.

| | SQLite | DuckDB | PostgreSQL | MySQL / MariaDB |
|---|---|---|---|---|
| CREATE TEMP in a txn, ROLLBACK | gone | gone | gone | survives |
| CREATE TEMP in a savepoint, rollback to it | gone | (no savepoints) | gone | survives |
| DROP in a txn, ROLLBACK | restored | restored | restored | stays dropped |
| CREATE / DROP TEMPORARY commit the open txn | no | no | no | no |
| CREATE INDEX on a temp table commits the open txn | no | no | no | yes |
| Temp views | yes | yes | yes | none |
| Ordinary view over a temp table | | | | refused |
| FK from a temp table to an ordinary table | works | refused | refused | refused |
| Bind placeholder in CREATE VIEW | refused | refused | driver fills it in | driver fills it in |
| DROP TABLE under a dependent temp view | drops, view broken | drops, view broken | refused | (no temp views) |
| `ON COMMIT` clause | none | `PRESERVE ROWS` only | all three | none |

Without any `ON COMMIT` clause every backend keeps the table and its rows
until the session ends or an explicit DROP.

## Decisions and roads not taken

- **Temp records in a per-Connection copy of the map.** The owner first
  floated weak references to temp objects in the shared map. Rejected: the
  map is plain data, shared across reconnects, and fixed after construction.
  A separate overlay map was also considered, but it would have touched
  about 25 call sites on the optimized hot paths. A shallow copy per
  Connection keeps every `db_map->table` call unchanged.
- **Emulate transactional temp DDL on MySQL and MariaDB** rather than
  document the difference. Owner: consistency across backends.
- **Foreign keys map-only.** Real SQL keys work only in some combinations
  (temp to temp on PostgreSQL and SQLite, temp to ordinary on SQLite).
  Extendable later.
- **Column types**: a string, a dialect-keyed hash (MariaDB falls back to
  `mysql`, never the reverse), then the type class. Rejected: a portable
  type-name map maintained by the ORM. Rejected: a `default` key.
- **No `ON COMMIT` control.** Only PostgreSQL has a choice, and its default
  matches everyone else. Owner: "If someone wants different behavior later
  in postgresql they can request the feature."
- **No drop in `DESTROY`.** Global destruction, open transactions, pending
  async queries, and forked copies make it unsafe. The owner's concern was
  losing the ability to drop: answered with `temp_tables` and `temp`.
  Rejected: the Connection holding the returned objects (a reference cycle).
- **`temp_view` writes binds in as literals**, including binary ones through
  a per-dialect `quote_binary`. Rejected: handles only without binds (almost
  every `where` binds), and croaking on binary binds.
- **Materialized views are scanned as views.**
- **Dropping a table under a dependent view passes the database's behavior
  through.** Rejected: cascade (three code paths) and a portable refusal
  (needs dependency detection SQLite and DuckDB do not offer).
- **Views may declare a primary key**, against the recommendation to wait for
  a caller. The stale-cache case (a write to a base table does not clear a
  view's cached rows) is accepted and documented.
- **A name dropped in an open transaction is blocked on every backend**, not
  only MySQL as first planned. The Connection's record is keyed by name, and
  a rollback must restore the old entry, so blocking everywhere is the
  simpler rule.
- **`add_index` takes only `name` and `unique`.** The proposal mentioned
  picking an index type. Left out until asked.
- **`Temp->is_live`** is a public method the spec did not list. Added
  because a rollback can end a temp table behind the caller's back.
- **Temp tables from a query** (`CREATE TEMPORARY TABLE ... AS SELECT`) take
  real binds on every backend (measured), unlike views. The builder's
  `fill` covers declared tables. It also accepts a bound `SELECT`, slightly
  past the approved `fill($handle)`, since it shares the code path.
- **`name` became a named option.** The first cut took a leading `$name` as
  the proposal showed, which broke the 2026-11-21 ruling. Fixed with the
  owner's agreement.
- **A handle keeps what it made.** Rejected: silently rebuilding a dead kept
  table on a call without arguments (the owner: it is not the same table).
  A no-argument call returns the dead object instead, and `rebuild => 1` is
  explicit. Rejected: a separate predicate method, since the dead object's
  `is_live` answers it.

- **Names settled before release.** First cut: `DBIx::QuickORM::TempTable`
  and `DBIx::QuickORM::Temp`. The owner did not want that pair, and wanted
  names that survive schema building. The builder became
  `SchemaBuilder::Table` with `SchemaBuilder::Table::Temp`, and the returned
  object became `Source::Table::Temp`, a real table source, whose map
  record replaced a per-object serial as its identity. Rejected names:
  `Schema::Table`, `TableBuilder::Temp`, and keeping `Temp` beside a source.
  The dialect methods got general names with `temp => 1`, croaking without
  it rather than writing ordinary-table SQL nobody calls yet.

## Follow-ups

`PLAN.md` "Possible post-MVP" lists them: schema building (the next branch), temp
views on MySQL, `ON COMMIT` options, opt-in drop on `DESTROY` and
`drop_temps`, real SQL foreign keys, `drop(cascade => 1)`, a materialized
view refresh helper, base tables for views, and more index options.
