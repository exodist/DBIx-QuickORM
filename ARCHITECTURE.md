# ARCHITECTURE.md

Authoritative spec for the current `DBIx::QuickORM` implementation under
`lib/`. This describes what the code does today, not aspirations. When a
future change deviates from what is written here, update this document in
the same change (and, per `AGENTS.md`, record the deviation as an addendum
section at the end).

Code-style and language-feature rules live in `STYLE_GUIDE.md`; this file
covers structure and behavior only.

## 1. Guiding principles

- **The database is canonical.** Table/column/index/key metadata is
  introspected from the live database. User-provided declarations fill
  gaps and win on conflict, but introspection is the source of truth.
- **Stable row identities, scoped state.** With deduplication enabled, one
  connection epoch reuses an internal `RowIdentity` cell for each
  `(source, primary key)`. Any number of public Row facades may reference the
  cell. Each transaction boundary owns independent `RowState`; confirmed
  commit replaces parent state and rollback discards child state.
- **Hand-written SQL on `DBI`.** No `DBIx::Class`. SQL generation goes
  through a pluggable, language-owning producer. The default is
  `Internal`, the maintained SQL::Abstract-core-compatible engine plus stable
  QuickORM extensions.
- **Dialect-isolated DB differences.** All flavor-specific SQL and
  behavior (introspection queries, savepoints, RETURNING support, async,
  DSN construction) lives behind a `Dialect` class.
- **Builder/DSL up front, plain objects after.** A declarative DSL builds
  configuration which compiles to immutable plain objects; runtime work
  happens on those objects, not the DSL.

## 2. Layer map

```
  DSL / builder            DBIx::QuickORM (exported functions, build stack, plugins, variants)
        |  compile()
        v
  config objects           ORM ── DB ── Dialect (class)
        |  ->connection
        v
  live connection          Connection ── dbh ── Dialect (instance)
                              |       \
                              |        \__ RowScope stack (identity/state)
                              |        \__ Transaction facade stack
                              v
  schema model             Schema ── Table/View ── Column        (+ Autofill)
                              |
  sources (Role::Source)   Table | View | Join | LiteralSource | Handle (subquery)
                              |
  query layer              Handle (immutable builder) ── SQLBuilder ── STH (sync/Async/Aside/Fork)
                              |                                          |
                              v                                          v
  rows                     Row facade ── RowIdentity ── scoped RowState
                                                            (raw/pending/inflated)
                                                                         Iterator / Row::Async
                              |
  value conversion         Affinity + Role::Type (JSON, UUID, ...)
```

## 3. Builder / DSL layer — `DBIx::QuickORM`

`use DBIx::QuickORM;` imports a declarative DSL used to define ORMs,
databases, servers, schemas, tables, columns, links, plugins, and autofill
configuration. The package itself is the builder engine.

### Build stack

The DSL maintains a `STACK` of build frames, one per nesting level. Each
frame records what is being built (`building`), the target `class`, its
`meta`, active `plugins`, and any `alt` variant branches. Context-sensitive
directives (`host`, `user`, `dialect`, `column`, etc.) act on the current
frame, so the same function behaves differently by context. Most builder
functions are polymorphic on call shape — e.g. `db($name => sub {...})`
defines, `db($name)` fetches, `db('server.dbname')` references a server DB.

### Exported functions (by area)

- **ORM/DB/schema entry:** `orm`, `db`, `schema`, `server`, `table`,
  `tables`, `view`.
- **Connection config:** `driver`, `dialect`, `attributes`, `host`/
  `hostname`, `port`, `socket`, `user`/`username`, `pass`/`password`,
  `creds` (credential callback), `connect` (connection callback), `dsn`,
  `db_name`.
- **Schema/table/column:** `column`, `columns`, `omit`, `nullable`,
  `not_null`, `identity`, `affinity`, `type`, `sql`, `default`,
  `primary_key`, `unique`, `index`, `link`, `row_class`.
- **Runtime classes and Mixins:** `connection_class`, `handle_class`,
  `iterator_class`, `connection_plugins`, `handle_plugins`, `row_plugins`,
  `iterator_plugins`.
- **Autofill:** `autofill`, `autotype`, `autohook`, `autoskip`, `autorow`,
  `autoname`.
- **ORM runtime:** `handle_class`, `default_sql_builder`, `qorm_debug`.
- **Composition:** `plugin`, `plugins`, `meta`, `build_class`, `alt`.

### Compilation

The DSL builds raw frames; `compile()` turns a frame into an object only
when needed (e.g. when `orm($name)` is called to fetch). `orm($name)`
returns a compiled `DBIx::QuickORM::ORM`; `db($name)` a `DBIx::QuickORM::DB`;
`schema($name)` a `DBIx::QuickORM::Schema`. Compiled results are cached per
variant.

### Variants — `alt`

`alt($variant => sub {...})` defines coexisting variant branches (e.g. a
PostgreSQL vs MySQL build of the same ORM). A variant is fetched with a
suffixed name such as `orm('name:variant')`.

### Quick interface — `quick`

`DBIx::QuickORM->quick(%params)` is a DSL-free shortcut for "I have a
database, give me rows as objects." It builds a `DB` + an autofill `ORM`
directly (no builder frames) and returns a live, introspected
`DBIx::QuickORM::Connection`. Params: `credentials => {dsn, user, pass,
attrs, dbd}` **xor** `connect => sub {...}`, optional `auto_types => [...]`
(type-class names registered via `qorm_register_type`), and an optional
`dialect` override, `default_sql_builder`, `dedup`, `cache`, and `debug`.
The dialect is detected from the `dsn` scheme or `dbd`, or by probing a
throwaway handle from the `connect` callback; `db_name` is parsed from the
dsn/handle (falling back to a generic name). The returned connection keeps
the ORM alive and reachable via `$con->orm`.

### Plugins — `DBIx::QuickORM::Plugin`

`Plugin` is a near-empty `HashBase` base class. Plugins are registered into
frames via `plugin`/`plugins` and run after a builder sub completes but
before the frame compiles: each plugin's `munge($frame)` may mutate frame
metadata. A plugin registered at one nesting level applies to all child
builds.

## 4. Compiled configuration objects

### `DBIx::QuickORM::ORM`

The compiled, runnable ORM. Holds a `DBIx::QuickORM::DB` (`db`), a
`DBIx::QuickORM::Schema` (`schema`) **or** a `Schema::Autofill` config
(`autofill`) — `init` enforces exactly one of schema/autofill — plus
optional `default_handle_class`, `default_sql_builder`, `dedup`, `cache`, and
the resolved `debug` boolean. It lazily creates and memoizes a single
`DBIx::QuickORM::Connection` (`connection`).

Key methods: `connect` (new unmanaged connection with a fresh `dbh`, optionally
overriding `debug`), `connection` (lazy managed singleton), `reconnect`,
`disconnect`, and `handle(...)` (shortcut to
`$orm->connection->handle(...)`). When `debug` is omitted, the ORM resolves it
once as true only when `AUTHOR_TESTING` and `TEST_ACTIVE` are true and
`AUTOMATED_TESTING` is false. An explicit `0` or `1` always wins.

### `DBIx::QuickORM::DB`

Stateless connection configuration. Holds `dialect` (a Dialect *class*),
`dbi_driver`, `attributes`, and either explicit `dsn`/`connect` callback or
the pieces to build a DSN (`host`/`socket`, `port`, `user`, `pass`,
`db_name`). `init` requires a dialect and forbids both `socket` and `host`.
Default DBI attributes include `RaiseError`, `PrintError`, `AutoCommit`, and
`AutoInactiveDestroy`.

- `dsn` returns an explicit DSN or asks the dialect class to build one.
- `new_dbh` creates a fresh `DBI` handle, via the `connect` callback if
  given, otherwise `DBI->connect` with the DSN. It does **not** retain the
  handle — connection lifecycle belongs to `Connection`.

## 5. Connection lifecycle — `DBIx::QuickORM::Connection`

A `Connection` owns one live `DBI` handle and everything tied to it:

- `dbh` — the live handle, created via `$orm->db->new_dbh`.
- `dialect` — a Dialect **instance** built around the `dbh` (and reblessed
  to a vendor-specific subclass where applicable; see §8).
- `schema` — a per-connection clone of the ORM schema (autofilled from the
  live DB when the ORM uses autofill).
- `manager` — the `RowManager` (default `RowManager::Cached`).
- `transactions` — the active transaction/savepoint stack (§13).
- `pid` — the PID at creation, for fork detection.
- Async bookkeeping: `in_async`, `asides`, `forks` (weakened).
- `default_sql_builder`, `default_handle_class`, and a per-class SQL-builder
  cache bound to this connection's dialect.
- `debug` — the immutable observational-validation setting inherited from the
  ORM or explicitly supplied for a direct unmanaged connection.

### Reconnect and fork safety

`reconnect` releases the old handle and obtains a fresh one from
`$orm->db->new_dbh`, updating `pid`. When the recorded `pid` matches the
current process the old handle is disconnected cleanly. When it differs (a
fork happened) the old handle is a copy of the parent's, sharing the
parent's socket, so it is **not** disconnected: `InactiveDestroy` alone does
not suppress an *explicit* `disconnect`, only the implicit one at `DESTROY`,
and an explicit disconnect would tear down the parent's server session. The
child instead sets `InactiveDestroy` and drops the reference. `auto_retry`
reconnects when `$dbh->ping` fails and retries the operation.

The complete in-place transition is failure-atomic from the caller's
perspective. The transition guard is active before old-handle disconnect hooks
run, so callbacks use their supplied DBH and context rather than managed
database operations. Pure construction of objects such as Handles does not
access the database and is not guarded. Releasing the old handle always ends
its Row epoch, even when a disconnect hook or driver teardown fails.
Establishing the replacement, retiring session-local schema facts, and
rebinding owned SQL builders then complete in the same guarded transition.
Failure at any point removes any installed replacement handle and dialect,
preserves the primary error, and quarantines the Connection until an explicit
`reconnect` succeeds.

Connection reconnect preserves its `debug` value and propagates it when
rebinding owned SQL builders. ORM reconnect replaces the managed Connection
and therefore uses the ORM's frozen default. It does not affect independent
connections previously returned by `ORM->connect`.

### Query/mutation entry points

`Connection` exposes row-level operations that build a `Handle` and route
results through the `RowManager` state methods, including `by_id`, `all`,
`one`, `count`, `iterate`, `insert`, `update`, `delete`, and `vivify`, plus
the `state_*_row` methods the query layer calls to materialize/cache rows
(`state_select_row`, `state_insert_row`, `state_update_row`,
`state_delete_row`, `state_vivify_row`).

## 6. Schema model

### `DBIx::QuickORM::Schema`

Holds named `Table`/`View` objects (`tables`) and pending link specs
(`_links`). At `init` it resolves links and, for autofilled tables, calls
`define_autorow`. Provides `table`/`maybe_table`/`add_table`, plus `clone`
and `merge` (used to combine introspected and user-declared schemas).

Link resolution collects link specs from the schema and its tables, uses
`column_key` to match against unique constraints on both sides, and creates
bidirectional `DBIx::QuickORM::Link` objects in each table's `links`.

### `DBIx::QuickORM::Schema::Table`

Holds `columns` (keyed by name), `primary_key` (arrayref of column names),
`unique`, `indexes`, `links`, optional `row_class`/`row_class_autofill`,
`is_temp`, and both `name` and `db_name` (each falling back to the other).
`merge` combines columns, unique constraints, links, indexes, and primary
keys with another table.

`Table` consumes `Role::Source` (§9): `source_db_moniker` returns `db_name`,
`source_orm_name` returns `name`, and `field_type`/`field_affinity`/
`has_field`/`fields_to_fetch`/`fields_to_omit`/`fields_list_all` delegate to
its columns (with omitted columns excluded from the default fetch set, and
every field list ordered deterministically by each column's position — its
`order` slot — so SELECT/RETURNING column order is stable run-to-run rather
than hash order).

### `DBIx::QuickORM::Schema::Table::Column`

Holds `name`, `order`, `nullable`, `identity`, `generated`, `omit`,
`sql_default`, `perl_default`, `type`, and `affinity`. `type` is either a
`SCALAR` ref holding a raw SQL type string, or a type object consuming
`Role::Type`. `affinity($dialect)` is computed lazily and cached: from the
SQL type string via `affinity_from_type` (validated), or from the type
object via `qorm_affinity`.

`generated` is true for database-computed columns (stored or virtual
`GENERATED ALWAYS AS` columns). Generated columns participate in fetches
(they appear in `fields_to_fetch` and in RETURNING lists), but the row and
handle layers refuse to write them: the handle silently drops them from
`INSERT` / `UPDATE` data hashes, and the row's `field` setter and `update`
croak. Detection happens at autofill time in each dialect — see §8.

### `DBIx::QuickORM::Schema::View`

A subclass of `Table` that overrides `is_view` to return true; otherwise
identical.

## 7. Introspection & Autofill — `DBIx::QuickORM::Schema::Autofill`

Autofill bridges live-database introspection (performed by the dialect, §8)
with user declarations, implementing the "database is canonical" rule.

It holds: `types` (SQL-type-string → type object, indexed exact/upper/lower),
`affinities` (affinity → callbacks), `hooks` (named lifecycle callbacks),
`autorow` (generate row accessors?), and `skip` (nested skip rules).

- **Hooks.** A fixed set of valid hook names exists (`pre_table`,
  `post_table`, `table`, `pre_column`, `post_column`, `column`, `columns`,
  `index`, `indexes`, `primary_key`, `unique_keys`, `links`,
  `field_accessor`, `link_accessor`). `is_valid_hook` validates a name;
  `hook($name, $args, $seed)` threads a seed value through every registered
  callback (each called with the args plus `autofill => $self`).
- **`process_column`** maps an introspected column's SQL type to a type
  object (looking up `types` by exact/upper/lower, then falling back to
  affinity callbacks), replacing the raw type and updating affinity.
- **`skip`** lets users exclude tables/columns from autofill without writing
  full hooks.
- **`define_autorow($row_class, $table)`** generates per-column field
  accessors (each calling `$row->field($name, @_)`) and per-link accessors
  (singular for unique links, pluralized otherwise; calling `$row->obtain`
  or `$row->follow`), with accessor names customizable via the
  `field_accessor`/`link_accessor` hooks.

## 8. Dialects — `DBIx::QuickORM::Dialect`

A `Dialect` isolates all database-flavor-specific SQL and behavior. It holds
`dbh` and `db_name` (and `dbi_driver` on the MySQL branch).

Inheritance tree:

```
Dialect
├── Dialect::SQLite
├── Dialect::PostgreSQL
├── Dialect::DuckDB
└── Dialect::MySQL
    ├── Dialect::MySQL::MariaDB
    ├── Dialect::MySQL::Percona
    └── Dialect::MySQL::Community
```

### Responsibilities (overridable contract)

- **Driver/version:** `dbi_driver`, `db_version` (and MySQL-only
  `db_vendor`).
- **Introspection:** `build_schema_from_db`, `build_tables_from_db`,
  `build_columns_from_db`, `build_table_keys_from_db` (PK/unique/links),
  `build_indexes_from_db`. Each flavor uses its own catalog queries —
  SQLite `pragma_*`, PostgreSQL `information_schema`/`pg_*`, MySQL
  `information_schema`/`STATISTICS`.
- **DDL generation:** `build_table_sql_from_schema`.
- **Transactions/savepoints:** `start_txn`, `commit_txn`, `rollback_txn`,
  `create_savepoint`, `commit_savepoint`, `rollback_savepoint`, `in_txn`.
- **Feature flags:** `supports_returning_insert`/`_update`/`_delete`,
  `supports_type`, `quote_binary_data`.
- **Async:** `async_supported`, `async_cancel_supported`,
  `async_prepare_args`, `async_ready`, `async_result`, `async_cancel`.
- **Upsert/DSN:** `upsert_statement`, `dsn`, `dsn_socket_field`.

### Selection

The dialect *class* is chosen explicitly in the builder via `dialect 'Name'`
(loaded under the `DBIx::QuickORM::Dialect::` namespace) and stored on the
`DB`. When a `MySQL` dialect *instance* is constructed, its `init` calls
`db_vendor` (probing `@@version_comment`, `version()`, and `SHOW VARIABLES`)
and **reblesses** itself into the matching `MySQL::MariaDB`/`Percona`/
`Community` subclass, then re-runs `init` for validation. If the vendor
cannot be resolved it warns and runs as the base `MySQL` dialect.

### Flavor notes

- **SQLite:** full RETURNING (requires `DBD::SQLite` 1.70+, the enforced
  minimum, which is what guarantees RETURNING support); no async; standard
  savepoints.
- **PostgreSQL:** full RETURNING; full async (`pg_async`/`pg_ready`/
  `pg_result`/`pg_cancel`); native `UUID`; `BYTEA` binary.
- **DuckDB:** embedded engine (mirrors SQLite); full RETURNING on all DML; no
  async; **no savepoints** (so nested ORM transactions are unsupported).
  Generated columns are detected by parsing the table's stored DDL for
  `GENERATED ALWAYS AS`. It tracks its own in-transaction flag, clearing it
  before issuing a COMMIT/ROLLBACK so a rejected statement cannot wedge the
  flag on. `supports_type` maps `text`/`varchar` (plus `uuid`/`json`/
  `timestamp`/`blob`) to native DuckDB types.
- **MySQL (base):** no RETURNING; async prepare/ready but no cancel; socket
  field differs by driver (`mysql_socket`/`mariadb_socket`).
- **MariaDB:** RETURNING on INSERT/DELETE but **not** UPDATE.
- **Percona / Community:** behave as base MySQL (validation only).

## 9. Source abstraction — `Role::Source`

A "source" is anything queryable. `Role::Source` defines common schema and
result metadata: `source_orm_name`, `row_class`, `primary_key`, field-name,
type, affinity, generated-column and alias translation, and fetch/omit field
lists. Its private `_projection` hook describes selected outputs without
rendering SQL; opaque sources inherit a conservative implementation. It
provides `cachable` (true when the source has a non-empty primary key) and
`is_writable` (default true; a derived `Handle` overrides it to false). The
role does not require every source shape to manufacture a single rendered SQL
moniker.

Implementations:

- **`Schema::Table` / `Schema::View`** — the common case (§6).
- **`Join`** — a synthetic multi-table source (§15).
- **`LiteralSource`** — an immutable object carrying trusted SQL, whether it
  is a complete statement, and an optional alias as separate facts;
  `field_*` return permissive defaults, `fields_to_fetch` is `['*']`, and it
  is not cachable. A capable producer chooses how to embed and quote it.
- **`Handle` (as a subquery source)** — a `Handle` also consumes
  `Role::Source`, so passing one to `Connection->handle` uses it as a derived
  table. The consuming producer recursively renders the inner Handle using the
  same producer class and threads its structured binds into the outer
  envelope; cross-producer embedding croaks. Its Projection exposes exact
  ordered output names, types, and affinities when the inner selection is
  enumerable. In that case `has_field` rejects absent outputs and `omit()` is
  legal using the stable derived output names. A literal or otherwise opaque
  selection falls back to `['*']`, keeps permissive field probes, and rejects
  `omit()` because its outputs cannot be enumerated safely. The source has no
  primary key and is not cachable. A derived table is read-only: it overrides
  `is_writable` to false, so `insert`/`upsert`/`update`/`delete`/`cas` through
  it croak. The alias defaults to `subquery`; `subquery_alias($alias)` returns
  a clone with a chosen alias. Refining an existing handle without wrapping
  it is done by calling refining methods on that Handle itself.

## 10. Query layer

### `DBIx::QuickORM::Handle`

An **immutable** fluent query builder. Mutating-looking methods return a new
`Handle` (a clone); calling such a method in void context croaks. The
constructor/`handle`/`clone` parse a flexible mix of positional and named
args: `Source`, `Row`, `SQLBuilder`, `Connection`, a `\%where` hashref, an
`\@order_by` arrayref, an integer `limit`, a table-name string, and named
pairs (`where`, `fields`, `omit`, `order_by`, `limit`, ...).

Attributes include `connection`, `source`, `sql_builder`, `where`, `row`
(when set, the WHERE derives from the row's primary key — and vice versa),
`order_by`, `limit`, `fields`, `omit`, the execution-mode flags `async` /
`aside` / `forked` (mutually exclusive), `auto_refresh`, `data_only`, and
`internal_transactions` (implicit per-statement transactions, default on).
Private relationship scope on a Handle returned by `follow` retains the source
Row strongly and freezes both the ordered link-column mapping and distinct
read/write snapshots.

- **Refining:** `where`/`and`/`or`, `order_by`, `limit`, `fields`, `omit`,
  `all_fields`, `data_only`, `sync`/`async`/`aside`/`forked`,
  `auto_refresh`/`no_auto_refresh`, `internal_transactions`.
- **Joining:** `join`/`left_join`/`right_join`/`inner_join`/`full_join`/
  `cross_join` build a `Join` source and return a `Handle` over it (§15).
- **Fetching:** `one` (exactly one, croak on >1), `first`, `all` (sync),
  `iterator` (lazy, async-capable), `count`, `iterate` (callback per row),
  `by_id`/`by_ids` (primary-key lookup with cache hit).
- **Mutating:** `insert`/`insert_and_refresh`, `upsert`/`upsert_and_refresh`,
  `update`, `delete`, `vivify` (return a loaded row or build a pending one
  without inserting).
  Mutations route through the connection's `state_*_row` methods so the
  `RowManager` cache stays correct (including PK-change invalidation).

A relationship-scoped `insert` materializes its frozen raw stored link values
into the target columns only when the source Row is still stored, the current
RowState agrees with the snapshot, no local link value is pending, no target
key was supplied, and no target link column is database-generated. It applies
these values before Perl defaults. `upsert` remains ambiguous and rejects.
Ordinary `where` state and unrelated mandatory criteria reject insert/upsert
at the Handle boundary. `by_id` and `by_ids` clear relationship scope.

In async mode, fetchers return a `DBIx::QuickORM::Row::Async` (single row)
or an `Iterator` whose readiness tracks the async statement.

### `DBIx::QuickORM::Iterator`

A lazy, caching iterator: a `generator` coderef yields one item per call and
returns undef when exhausted. `next`/`first`/`last`/`list` walk and cache
results; an optional `ready` coderef supports async readiness checks.

### `DBIx::QuickORM::Row::Async`

A transparent placeholder for a row from an async query. `ready` checks the
async statement and materializes the real `Row` (via the connection's
`state_*_row` method); `swapout` replaces itself with the real row; an
`AUTOLOAD` delegates method calls to the materialized row. Marks itself
invalid if the query yields no row.

## 11. Row and the row-state model

### `DBIx::QuickORM::Row` (with `Role::Row`)

A `Row` wraps a single `RowData` object (`row_data`) and exposes typed,
lazily inflated field access:

- **Field access:** `field` classifies and stages a value, `raw_field` and
  `inflated_field` stage an explicitly represented value, and
  `literal_field` stages explicit SQL from a string or scalar reference.
  Getting prefers pending literal/raw/inflated state, then STORED, fetching
  from the DB on demand if absent. `fields`/`raw_fields` and the
  view-specific `stored_field`/`pending_field` (and `raw_*` variants) expose
  the same precedence.
- **Inflation/deflation:** typed STORED and PENDING_RAW columns inflate lazily
  into separate caches. An explicitly or automatically inflated assignment
  is deflated once when staged, making PENDING_RAW the authoritative write
  snapshot. `conflate_args` assembles the `(field, value, source, dialect,
  affinity)` context.
- **State queries:** `in_storage`/`is_stored`, `is_valid`/`is_invalid`,
  `is_desynced`, `has_pending`, `field_is_desynced`, `check_sync`,
  `check_pk`.
- **Mutation:** `insert`, `save` (update when pending data exists), `update`,
  `delete`, `refresh`, `discard` (drop all pending views and DESYNC),
  `force_sync` (clear DESYNC), `insert_or_save`, `clone`.
- **Relationships (via `Role::Row`):** `follow` (Handle for related rows),
  `obtain` (the single related row for a unique link), `insert_related`,
  `siblings`, plus primary-key helpers and `display`.

`follow` uses the ordinary visible field value for its frozen read criteria
and separately captures raw stored values for a possible related insert.
Pending link fields keep the read usable but make that scope permanently
non-insertable. Later pending or conflicting locally observed values reject;
discard or transaction rollback can restore insertability when a scope was
originally safe and the confirmed value again matches. This is a local
RowState comparison, not a database concurrency check. `insert_related` is
the non-mutating convenience spelling for `follow($link)->insert($data)`.

`Role::Row` supplies the shared interface and defaults; `Row` sets
`track_desync` true.

### `DBIx::QuickORM::Connection::RowData`

The state engine behind every row. Constants name its value views and frame
metadata:

- **STORED** — pristine database-format values returned by the database or
  recovered from a completed write.
- **INFLATED** — a sparse, non-frame map of typed fields to inflated values.
- **PENDING_RAW** — authoritative database-format snapshots for local
  unsaved data values.
- **PENDING_INFLATED** — a transaction-frame-local cache of typed Perl values
  corresponding to PENDING_RAW.
- **PENDING_LITERAL** — explicit SQL expressions, mutually exclusive with
  PENDING_RAW/PENDING_INFLATED for the same field.
- **DESYNC** — fields whose STORED was refreshed while PENDING_RAW or
  PENDING_LITERAL still held a change to them (a conflict marker).
- **TRANSACTION** — the `Transaction` that owns a given state layer (undef at
  base level).
- **STORED_CLEAR** — an internal per-field set of distrusted STORED values to
  remove as the state merges into lower frames.

`RowData` holds a `stack` of state dicts ordered by transaction nesting, plus
the INFLATED map, `connection`, `source`, and an `invalid` reason. Transaction
frames carry an internal set of STORED fields changed relative to the frame
below. The `active` method computes the visible layer: starting from the
bottom, it discards layers owned by rolled-back transactions, merges committed
layers downward, and stops at the first still-open transaction (or the base
layer). A row whose every layer belongs to a rolled-back transaction becomes
invalid (e.g. a row inserted inside a transaction that rolled back).

State transitions go through `change_state`: when the incoming state shares
the active layer's transaction (or neither is in a transaction) it merges in
place via `_merge_state`; otherwise it pushes a new layer. Merging replaces
STORED field-by-field, sets DESYNC where a refreshed STORED value differs
from a field that has pending raw or literal data, and folds the pending maps
and DESYNC forward.
Field comparison uses the source's type (`qorm_compare`) or its affinity
(`compare_affinity_values`). `_merge_state` evicts an INFLATED entry only for
an incoming field whose STORED value compares different; a pending-only merge
and an identical refresh leave it cached. A transaction frame records those
fields so rollback evicts values inflated from discarded raw state. Commit
keeps inflations because the committed raw values remain visible, and carries
the changed-field set into an enclosing transaction for a possible later
rollback. A per-field STORED clear removes only those stored/desync fields,
evicts their inflations immediately, and remains on a transaction frame until
commit applies it to the lower frame. A later fetched STORED value supersedes
the clear. Clearing all STORED or invalidating a row clears the complete view.

## 12. RowManager — dedup / cache

`DBIx::QuickORM::RowManager` is the per-connection row-identity manager
holding a reference to the connection's `transactions` stack. It builds state
dicts (`_state`, stamping the current transaction) and vivifies rows
(`_vivify`, choosing the row class from the source, then connection schema,
then `DBIx::QuickORM::Row`). Its operations — `select`, `insert`, `update`,
`delete`, `vivify`, `invalidate` — translate a database result into the
right stored/pending/desync transition on a new or existing row via
`change_state`. The base class does no caching (`does_cache` is false).

`DBIx::QuickORM::RowManager::Cached` (the default) adds a weak-reference
cache keyed `source_orm_name → cache_key → row`, where `cache_key` joins
primary-key values with `chr(31)` (escaped). On `select`/`insert`/`update`
it looks up an existing row by PK and, on a hit, mutates that same object's
state rather than creating a duplicate — this is both the dedup and the cache
mechanism. That state transition evicts INFLATED entries only for changed
STORED fields, so an existing row cannot retain a stale typed value. PK changes
move the cache entry; weak refs let GC drop entries automatically. Caches are
per-connection and per-source, never global.

## 13. Transactions & savepoints

`Connection->txn` opens a transaction or, when one is already open, a
savepoint. The connection's `transactions` arrayref is the stack; each entry
is a `DBIx::QuickORM::Connection::Transaction`:

- The first `txn` calls the dialect's `start_txn` (and refuses to proceed if
  a transaction is already open outside the ORM's control); nested `txn`s
  create a uniquely named savepoint (`SAVEPOINT_<pid>_<counter>`).
- Each `Transaction` holds an `id`, optional `savepoint` name, success/fail/
  completion callbacks, a `result` (undef = active, true = committed, false =
  rolled back), `errors`, and caller `trace`. Parent/root fail callbacks can
  be attached at open time.
- A `finalize` closure pops the stack and issues the matching dialect call
  (`commit_savepoint`/`rollback_savepoint` for savepoints, `commit_txn`/
  `rollback_txn` for the root), then fires callbacks via `terminate`.
- `commit`/`rollback` (`abort` is an alias) set the result and, for
  block-managed transactions, exit via the `QORM_TRANSACTION` label.
- `DESTROY` rolls back any transaction that falls out of scope still active.

Transaction state flows into the row-state model: row state layers are
stamped with the owning transaction, so `RowData->active` reflects commits
and rollbacks automatically (§11).

## 14. Types & affinity

### `DBIx::QuickORM::Affinity`

Maps SQL types to one of four **affinities** — `string`, `numeric`,
`binary`, `boolean` — and provides value semantics. Exports include
`valid_affinities`, `validate_affinity`, `affinity_from_type` (normalizes a
type string — lowercase, strip `(...)`, resolve common aliases/prefixes —
to an affinity), and `compare_affinity_values` (affinity-appropriate
comparison: xor for boolean, numeric `==`, string/binary `eq`).

### `Role::Type` and type classes

`Role::Type` is the inflate/deflate contract, requiring `qorm_inflate`,
`qorm_deflate`, `qorm_compare`, `qorm_affinity`, and `qorm_sql_type`.
`qorm_value_type` classifies an unblessed caller value as `raw`, `inflated`,
or undef when it cannot tell; its default returns undef. An optional
`qorm_register_type` hooks a type into the autotype system.
`qorm_valid_as_column_type` defaults true and lets a per-value carrier reject
use in schema metadata. Column-type acceptance requires the role and this
capability, regardless of the class's namespace.

- **`Type::JSON`** — affinity `string`; classifies references as inflated and
  scalar values as ambiguous, inflates JSON text to a Perl ref, deflates a
  ref to JSON, compares canonically; picks `jsonb`/`json` then
  falls back to `longtext`/`text`. Registers the `json`/`jsonb` type names.
- **`Type::UUID`** — affinity depends on storage (`string` for native/text
  UUID, `binary` for 16-byte binary); classifies UUID strings as inflated and
  packed values as raw for binary storage; validates and normalizes both forms;
  `new` mints a uuid7; `qorm_sql_type` uses native `uuid` or `VARCHAR(36)`.
  Registers the `uuid` type name.
- **`Type::DateTime`** — affinity `string`; classifies unblessed scalars as
  raw and inflates a database date/time string to a lazy mask wrapping a
  `DateTime` (the `DateTime` is not built
  until the value is actually used, and stringifying the mask returns the
  original DB string); deflates a `DateTime`, mask, or plain string back to the
  database string form via the dialect's `datetime_formatter`; `qorm_sql_type`
  is `DATETIME`. Registers the `datetime`/`timestamp`/`timestamptz`/`date`/
  `time`/`year` type names.
- **`Type::Raw`** — an individual-value wrapper whose deflation returns the
  wrapped database-form value unchanged. It is available through exported
  `raw($value)` and `RAW($value)` on ORM, Connection, Handle, and Row objects,
  and is deliberately invalid as a column type or autotype.

Type/affinity flow into columns (§6), comparisons (§11), and field
inflation on rows (§11).

## 15. Links & joins

### `DBIx::QuickORM::Link`

A directed relationship between column sets on two tables: `local_table`/
`local_columns`, `other_table`/`other_columns`, `unique` (is the other side
a 1:1 unique key?), a `key` (`column_key` of the local columns), and
`aliases`. `parse` builds a `Link` from an existing object, a hash spec, or
a scalar-ref table reference (validating tables and inferring `unique`
against schema constraints); `merge`/`clone` combine and copy links. Schema
link resolution (§6) produces a `Link` for each direction.

### `DBIx::QuickORM::Join`

A synthetic `Role::Source` (and `Role::Linked`) representing a multi-table
join. It tracks structural join `components` (each an aliased table with its
`link`, `from`, and join `type`), assigns aliases (`a`, `b`, ...), and leaves
SQL rendering and identifier quoting to the selected producer.
`join`/`left_join`/`right_join`/`inner_join` add components and return a cloned
`Join`. `fields_to_fetch` emits structural alias-qualified `a.col` names; the
producer renders their output expressions and aliases. `fracture` splits a
fetched row into per-component data (dropping all-NULL components).

### `DBIx::QuickORM::Join::Row`

Wraps a joined result. At construction it `fracture`s the row data and
builds the per-component sub-rows through the connection's `RowManager`,
indexing them `by_alias` and `by_source`. Field accessors split an
alias-qualified name (`a.col`) and delegate to the right sub-row; sync/
discard/refresh/save/delete fan out to all sub-rows. Mutating methods that
have no well-defined join semantics (`insert`, `update`, `follow`, etc.) are
not implemented and croak.

### `Role::Linked`

Provides link resolution and caching for sources that expose `links`:
`resolve_link` accepts a `Link`, a spec hash/array, or a name and resolves it
(via `from` for joins), while `_link_from_name` lazily builds and queries an
indexed cache (`by_table`, `by_alias`, `by_table_key`, `by_table_alias`),
merging duplicate links and erroring on genuine ambiguity.

## 16. SQL building

`Role::SQLBuilder` is a partial, language-owning producer contract. It supplies
default croaks for `qorm_select`, `qorm_insert`, `qorm_update`, `qorm_delete`,
`qorm_where`, `qorm_and`, `qorm_or`, `qorm_count`, and `qorm_upsert`; a
producer overrides only the coherent subset it implements. The role does not
supply `new`; construction policy belongs to the concrete producer, normally
through `Object::HashBase` or a constructor-bearing engine/base class. Handle
passes opaque condition, ordering, and expression values without defining
their language. Descriptive `qorm_capabilities` are introspection, not
Handle-side preflight. Each statement operation returns an exclusively owned
`{statement, bind, source}` execution envelope. The producer must create a
fresh outer hash, bind array, and bind-spec hashes for every invocation;
QuickORM may add execution bookkeeping to them. Binds preserve their
parameter number, value, field/type semantics, optional DBI bind arguments,
and extension keys. Normal execution passes these containers through without
copying or structural validation.

When the owning Connection has `debug` enabled, Handle invokes the
non-overridable central validator. It accepts only plain untied containers,
defined scalar SQL, unique positive bind positions, and arrayref
`bind_args`, and rejects the executor-reserved `sent_value` field. Validation
returns the exact envelope and must not mutate, copy, retain, normalize, or
trigger application callbacks. The public `qorm_validate_envelope` method is
available for producer tests and conformance tools.

QuickORM-owned equality constraints are carried separately as immutable
`SQLBuilder::Criteria`. The producer must render all of them and combine them
with the opaque condition using an outermost `AND`. Row identity, relationship
keys, and cache correctness therefore do not depend on inspecting a producer's
language. Optional `qorm_analyze_guard` lets a producer report only equality
facts necessarily implied by a CAS guard for warnings and state sync; this
analysis never changes the guard sent to the database.

Builder selection is deterministic: an explicit Handle builder wins, then a
top-level blessed language value may advertise its builder, then the
connection default applies. QuickORM does not recursively inspect language
values, conflicting advertisements croak, and `and`/`or` use the same rule.

Four builders ship:

- `Internal` is the maintained in-tree builder. It preserves the documented
  SQL::Abstract 2.000001 core language, absorbs ExtraClauses full-statement
  structures, and implements QuickORM's extension and semantic JSON roles.
  External SQL::Abstract plugins, lazy parts, legacy subclass-hook rewiring,
  and undocumented object layout are excluded from its compatibility contract.

- `SQLAbstractPlus` accepts SQL::Abstract's language plus stable
  QuickORM extensions for structural sources, pagination/distinct selection,
  literal writes, count, and upsert.
- `SQLAbstract` accepts native SQL::Abstract condition and ordering structures
  for single-table CRUD. It deliberately rejects those QuickORM extensions so
  future native SQL::Abstract capabilities can be adopted without changing the
  meaning of SQLAbstractPlus queries.
- `LiteralSQL` accepts trusted SQL fragments and optional structured binds. It
  concatenates mechanically and never parses or rewrites the caller's SQL. It
  supports the stable QuickORM extensions but returns no CAS guard analysis.

Reusable roles implement structural Join/LiteralSource rendering,
same-producer derived Handles, generated SELECT projections, semantic count,
and dialect-assisted upsert. `Role::SQLBuilder::QuickORMExtensions` composes
the extensions shared with LiteralSQL; Internal and SQLAbstractPlus separately
adopt projection rendering because LiteralSQL intentionally keeps opaque
results. Sources expose structural facts, and unsupported producers croak
rather than receiving universal pre-rendered SQL. A derived Handle is rendered
recursively by the consuming producer and must use the exact same
connection-owned producer instance.

## 17. Statement handles & async

`Role::STH` is the iteration contract shared by all handles (`next`,
`result`, `ready`, `done`, `set_done`, `clear`, `got_result`, `only_one`,
plus `connection`/`source`/`dialect`); it provides default `cancel_supported`
(false) and `cancel` (croak). `Role::Async` extends it for asynchronous
handles, providing `wait` (poll `ready` until true) and a `DESTROY` that
cancels or drains an unfinished async handle.

- **`STH`** — synchronous. Wraps a prepared `sth`, exposes `next`/`result`,
  enforces `only_one`/`no_rows`, and supports an `on_ready` callback.
- **`STH::Async`** — extends `STH`; `result` blocks on the dialect's
  `async_result`, `ready` polls `async_ready`, `cancel` uses `async_cancel`
  when supported; cleanup via `connection->clear_async`.
- **`STH::Aside`** — extends `STH::Async` for connection implementations that
  manage async queries out-of-band; cleanup via `connection->clear_aside`.
- **`STH::Fork`** — runs the query in a forked child and streams JSON
  (result, then one object per row) back over an `Atomic::Pipe` with zstd
  compression (`Atomic::Pipe->pair(compression => 'zstd')`), so rows are
  compressed on the wire and more fit before the pipe buffer fills. Each
  row is one `write_message`; the reader pulls with `read_message`
  (non-blocking for readiness, blocking to fetch). Supports cancel (drop the
  pipe, TERM the child); cleanup via `connection->clear_fork`.

## 18. Utilities — `DBIx::QuickORM::Util`

Shared helpers (exported on request): `load_class` (dynamic require with
optional namespace prefix and `+`-absolute handling), `find_modules`
(`Module::Pluggable`-based discovery), `merge_hash_of_objs` /
`clone_hash_of_objs` (object-aware deep merge/clone used by schema, link, and
join composition), `column_key` (`join ', ' => sort @cols` — the canonical
column-set fingerprint used for keys and uniqueness), `parse_conflate_args`
(normalizes the flexible argument shapes accepted by type inflate/deflate,
deriving affinity from the source when absent), and `debug`.

`Object::HashBase` is the object base used throughout (see
`STYLE_GUIDE.md`).

---

This document reflects the implementation at version `0.000020`. Append
deviation addenda below as the architecture evolves.

## Addendum: Column name aliasing (ORM name ≠ DB name)

A column may use one name in the ORM and a different name in the database. The
ORM name is the canonical user-facing identity and the in-memory key; the
database name is what SQL emits.

- **Schema.** `Schema::Table::Column` carries both `name` (ORM) and `db_name`,
  each defaulting to the other (mirroring `Schema::Table`). `Schema::Table`
  stores columns keyed by ORM name, validates `db_name` uniqueness within a
  table, and resolves columns by either name. The source interface gains
  `field_db_name` / `field_orm_name` (both idempotent; unknown names pass
  through), and `has_field` / `field_type` / `field_affinity` accept either
  name.

- **SQL builder boundary.** Producers emit database names for QuickORM-owned
  structural inputs — insert/update keys, returning fields, upsert columns,
  source identifiers, and mandatory criteria. For generated SELECTs, Handle
  supplies an immutable Projection and Internal/SQLAbstractPlus emit physical
  expressions with stable ORM-facing output aliases. Their recognized
  `order_by` fields use qualified physical expressions so a result alias
  cannot capture a different physical field. Fetch-time `qorm_row_to_orm`
  remains idempotent for producer paths that return physical labels and for
  drivers that already return projected ORM labels. Opaque expression values
  remain in the selected producer's language. Narrow `SQLAbstract` does not
  adopt projection rendering, and `LiteralSQL` never rewrites identifiers
  inside caller-authored SQL. INSERT/UPDATE `RETURNING` continues to use
  physical labels plus fetch-time translation.

- **Read path.** `RowManager::parse_params` remaps fetched rows (database names
  → ORM names) for every row-creating path; `data_only` select paths remap at
  the fetch site. Type deflate continues to work unchanged because field
  lookups accept the database names carried on binds.

- **Skip when nothing diverges.** Each source exposes a cached
  `source_has_aliases` (true only when some column's ORM name differs from its
  database name; a join ORs its components). The per-query outbound translation
  (`_translate_params`) and the per-row inbound remaps (`parse_params`,
  `qorm_row_to_orm`) short-circuit when it is false, so a schema with no aliases
  pays effectively nothing for the feature.

- **Introspection.** The database stays canonical. `Schema::Table::merge`
  reconciles an introspected column (keyed by database name) with a user column
  by matching `db_name`, producing one ORM-keyed column whose database-derived
  metadata fills gaps and whose ORM name and explicit overrides win; the primary
  key is translated to ORM names. The same reconciliation happens at the table
  level: before merging, `Schema::merge` re-keys the introspected tables
  (`_rekey_tables`) so a declared table that renames a physical table via its
  own `db_name` is collapsed with its introspected twin into a single source
  rather than leaving two entries for one physical table. A declared `db_name`
  that points at a *different* real introspected table croaks instead of
  silently dropping one physical table.

- **Joins.** Joins translate aliased names through their `alias.field` protos:
  `field_db_name`/`field_orm_name` split the alias, translate the field against
  that component table, and re-attach the alias. Projection-aware producers
  select the qualified physical expression under a stable `alias.orm_field`
  output label, which `Join::Row` fractures directly into component rows.
  Fetch-time translation remains idempotent for non-projection producers.
  Join ON clauses use link columns, which are database names already. A bare
  field is accepted only when exactly one component has it; qualify with the
  alias to disambiguate.

## Addendum: Connection reconnect rebuilds the dialect

`Connection::reconnect` previously swapped in a fresh `dbh` while the
connection's dialect instance kept the old, dead handle; all transaction
control (BEGIN/COMMIT, savepoints, `in_txn`, async helpers) runs through the
dialect, so post-reconnect transactions were silently broken. Reconnect now
rebuilds the dialect from the current `dbh` via the same private constructor
`init` uses (`_build_dialect`), preserving vendor-specific promotion (e.g.
MySQL -> MariaDB/Percona/Community) which lives in the dialect's own `init`.

Reconnect also gained explicit state rules: it croaks while ORM-managed
transactions are open, tolerates a missing `dbh` left by a previously failed
reconnect, abandons any in-progress async query (it ran on the dead handle),
and clears the aside/forked registries — those queries hold their own private
connections but belong to the pre-reconnect (possibly pre-fork) state.
The old Row epoch ends even if releasing its handle reports an error.
Replacement-handle setup, session-local schema retirement, and SQL-builder
rebinding are one guarded transition; any failure releases the replacement,
removes its dialect, preserves the primary error, and leaves only a later
explicit reconnect able to restore the Connection.

## Addendum: Transaction finalize is recoverable until it succeeds

A transaction's finalize step (pop from the stack, COMMIT/ROLLBACK or
savepoint release, callback firing) used to consume its one-shot state before
running its guards. A commit attempted while an async query was active threw
after the one-shot was spent, leaving the transaction permanently wedged:
still on the stack, DB transaction open, later commit/rollback silent no-ops.
The contract is now: guard failures leave the transaction fully recoverable.
`Transaction::finalize` clears its callback only after the callback returns
successfully, and the connection's finalize closure marks itself spent only
after its guards pass. Additionally, commit/rollback on an already-completed
transaction croaks ("Transaction is already complete") instead of escaping
through a nonexistent `QORM_TRANSACTION` label, and `terminate` retains the
savepoint name so post-completion callbacks still see `is_savepoint`.

## Addendum: ORM-level cache_class / row_class attributes removed

`DBIx::QuickORM::ORM` carried `cache_class` and `row_class` attributes that
nothing consumed: `cache_class` fed a `cache` constructor parameter that
`Connection` never read (row caching is the row manager's responsibility),
and the ORM-level `row_class` was never referenced (row classes are a
schema/table concern, set via the `row_class` DSL inside `schema`/`table`).
Both slots and their POD were deleted. Caching behavior is configured by
passing a row manager (`row_manager`) to the ORM.

## Addendum: RowData frame stack mirrors transaction nesting

This supersedes the merge description in §11. A committed savepoint frame
used to pick its merge target by recursively resolving the stack, which
discarded rolled-back frames below it first and let committed inner data
leapfrog into the base frame past an enclosing rollback. The model is now:

- The frame stack mirrors the connection's transaction nesting exactly.
  Pushing a frame for a transaction first inserts carrier frames for any
  open transactions between the current top frame and the new one, each
  carrying a copy of the data beneath it. `RowData` construction normalizes
  a provided initial stack through the same path.
- A committed frame merges only into the frame immediately below it (single
  step, never recurse-then-merge), so an enclosing rollback discards the
  merged data along with its frame. The old late re-parenting branch is gone.
- When the stack empties under a committed frame it becomes the base state;
  a dataless frame surfacing on top is discarded, so a row inserted inside a
  rolled-back transaction subtree becomes invalid.
- `_merge_state` takes an explicit target frame and marks DESYNC by key
  existence, not truthiness, so a pending raw value of `0`/`''`/`undef` still
  counts as a pending change.

## Addendum: Desynced rows croak on save by default

A row whose STORED was refreshed out from under a pending change to the same
field (a DESYNC) croaks when saved, by default. A botched boolean collapse in
earlier join work had inverted this to silent-by-default; the guard is back to
`DESYNC && track_desync`. Resolution paths are unchanged: discard the pending
edit, force a re-sync then save, or update the field explicitly.

## Addendum: Pending edits are transactional

Field setters and `update()` route their pending maps through
`change_state` stamped with the current transaction, so edits staged inside a
savepoint are discarded when that savepoint rolls back, matching the row-state
model in §11 rather than surviving as orphaned pending data.

## Addendum: Conflicting primary keys croak at schema merge

When user-declared table metadata is merged with the database-introspected
metadata and the two name different primary-key column sets, `Schema::Table`
merge croaks, naming both keys and explaining the fix, instead of silently
preferring one. Identical key sets remain a no-op. A table-level
`primary_key_override` flag lets a caller declare that the user key wins; the
declarative surface for setting it is still pending.

## Addendum: Autofill hooks form a pipeline

Registered autofill hooks for a given stage are threaded: each hook receives
the previous hook's result rather than the original seed, so multiple hooks
compose. The seed key in the argument set is overwritten each iteration, so a
single-hook registration behaves exactly as before. `tables` is now a real
autofill hook, registered and invoked with the same argument convention.

## Addendum: SQLite identity and AUTOINCREMENT detection

A plain `INTEGER PRIMARY KEY` column is a rowid alias and is now marked as an
identity column even without the `AUTOINCREMENT` keyword. AUTOINCREMENT
detection was tightened to match the column's own DDL rather than any row in
`sqlite_master`, removing false positives where an unrelated table or index
mentioned the keyword.

## Addendum: Handle gained OFFSET and DISTINCT; GROUP BY/HAVING remain a gap

`DBIx::QuickORM::Handle` now supports `OFFSET` and `DISTINCT` (including
`COUNT(DISTINCT ...)` in `count()`), and `LIMIT 0` is honored as a real limit
rather than dropped. The previous guard that forbade `order_by`/`limit` on a
handle without a `WHERE` clause is removed. `GROUP BY`/`HAVING` are still not
modeled by the handle; use a raw-SQL source when they are needed.

## Addendum: Rows invalidate and croak on vanished or empty operations

Several row/handle operations that previously proceeded on impossible state now
fail loudly: refreshing or lazily fetching a single field of a row that no
longer exists in the database invalidates the row (reason: it is gone) and
croaks; and `insert_or_save` with nothing to write croaks with insert's "no
data to write" message.

(An earlier revision of this addendum also had `vivify` croak on a primary-key
collision with an already-loaded row. That was reverted — see the addendum
"vivify is a find-or-create primitive" below.)

## Addendum: qorm_compare uses an equality contract

`Role::Type`'s `qorm_compare($a, $b)` returns **true when the two values are
the same**, false when they differ — a boolean equality test, not a
three-way comparator. The built-in JSON, UUID, and DateTime types follow this,
and `RowData::compare_field` consumes the result directly (it previously
negated a comparator-style return). There is no ordering use case for type
comparison, so no `-1/0/1` contract is offered; a custom type that returns a
comparator result would invert desync detection.

## Addendum: Forked query pipe protocol and process ownership

The forked statement handle (§17) streams its results from the child over a
pipe. Each message is an envelope: `result` (always first, the driver result,
optionally accompanied by `sent_values` for a write), `row` (one row), then a
terminal `done` on success or `error` on failure. Previously the child
signalled end-of-rows by closing the pipe, which the parent could not
distinguish from a child that died mid-stream, and child-side exceptions only
reached STDERR. The whole child body runs under one eval, so an execute or
fetch failure emits an `error` frame; the parent raises a child `error` frame
as an exception carrying the child's message, and treats end-of-file with no
terminal frame as a truncated result, finalizing (reaping the child, releasing
the fork slot) on every exit path.

The handle's reap/cancel/clear operations are guarded by `owner_pid`, the
process that created it. If the owner forks again the child inherits the
handle; its destructor must not signal or reap the owner's child process or
release the owner's fork slot, so those operations no-op outside the owning
process.

A forked write maintains the parent's row state/cache in the parent, not the
child (whose updated state is discarded). The write's cache-maintenance
callback is passed to the forked handle as `on_finish` rather than `on_ready`:
the child executes the statement, adds the exact post-deflation values it
bound to the result envelope, and streams `done`; the handle retains those
values and runs `on_finish` once, in the owning process, at reap — after
confirming the child finished cleanly (`set_done` drives the stream to its
terminal frame when nothing else did). A handle carrying an `on_finish`
reports `cancel_on_destroy` false, so its destructor waits for the child to
finish rather than signalling it mid-write. Forked writes are limited to a
bound row: the parent maintains the state from that row and the relayed bind
values, so no rows need streaming back, and a bulk forked write (no bound row)
croaks. If the child errors or its stream is truncated, `on_finish` is skipped
and the reap warns. Insert already followed the streaming model — the child
streams the inserted row and the parent's `Row::Async` proxy applies
`state_insert_row` when it materializes.

## Addendum: vivify is a find-or-create primitive

This supersedes the `vivify` croak described in "Rows invalidate and croak on
vanished or empty operations" above. During a thorough pre-release human code
review, Chad "Exodist" Granum identified that croak as a mistake: it did not
match the original design intent for `vivify`.

`vivify` is a low-level primitive whose purpose is to hand the caller a row
object to work with *before* it is known whether that row is stored in the
database, named for Perl's own autovivification of a nested hash slot. Like
accessing an existing hash slot, an already-loaded row wins: if the supplied
data carries a primary key matching a row already in the cache, that existing
row is returned as-is. Otherwise a new row is created with the supplied data as
its pending (unsaved) state. `vivify` never queries the database and never
guarantees the row exists there; the caller reconciles with the database later
via `save`/`refresh`/`upsert`.

On a cache hit the supplied data is not applied to the existing row (existing
values win). Because that can silently drop information the caller supplied,
`vivify` emits a warning when a hit drops a non-primary-key field whose value
differs from the loaded row's current value. The warning points at the
database-backed ensure-exists path (`find_or_insert` / `update_or_insert`) and
at `->update` for changing a loaded row. Identity-only data and matching values
are dropped silently, since nothing is lost. Internal callers reach the row
layer through the private constructor and never trip this path; `Row::clone`
strips the primary key before vivifying, so it always creates rather than hits.

## Addendum: Volatile columns

A column is **volatile** when the database may set or change its stored value
during a write (generated/identity columns, server defaults, `ON UPDATE`,
triggers), so the value the caller sent cannot be trusted as the in-memory
truth. `DBIx::QuickORM::Schema::Table::Column` carries a `volatile` flag, set
via the `volatile` DSL marker or auto-detected during introspection.

Auto-detection is deliberately narrow: a dialect flags **generated** and
**identity/sequence-backed** columns (`Dialect::column_is_volatile_by_metadata`),
which are the database-owns-the-value cases detectable consistently across
engines. Server-side `DEFAULT`s and `ON UPDATE` clauses are **not** auto-flagged
— whether a default applies depends on whether the caller supplied the column,
engines report defaults inconsistently (e.g. MySQL's implicit `DEFAULT NULL`),
and an omitted default column already lazy-fetches — so they are left to explicit
marking.

Trigger effects are not statically resolvable in general. During introspection
`Dialect::_apply_trigger_volatility` does a best-effort parse of each
insert/update trigger (`NEW.col = …` / `UPDATE … SET col = …`), flags the columns
it can see, and otherwise warns once per table. A table can be asserted
volatile-free (the `no_volatile` DSL marker, `quick(no_volatile => …)`, or a
declared-schema table so marked); that skips the trigger flagging and the
warning but not the declarative generated/identity detection. Each dialect
implements `triggers_for_table` (SQLite batches all triggers in one cached query
per catalog to stay within the fixed introspection query budget; the base
reports none).

At write time (`Handle::_insert` / `Handle::update`), volatile columns are
**lazy, not eager**: QuickORM does not keep a stale in-memory value for one, but
it also does not add it to `RETURNING` — it lazily fetches the real value on next
access (`auto_refresh` reads the whole row at once). A value the caller sends for
a non-omitted column on insert is kept (a server default does not override it). A
column both **volatile and omitted** has any sent value dropped after the write
(the omit+volatile clear-and-lazy). On **update**, where an `ON UPDATE` or trigger
may change a value, any volatile column not read back by a literal-write readback
is explicitly cleared from stored row state and lazily re-read. The per-field
clear survives transaction/savepoint commit folds and never clears a primary
key. (An earlier
eager design added non-omitted volatile columns to `RETURNING`; that broke a
plain insert's "DB-set columns stay lazy" contract and dropped supplied `cas`
guard values, so volatile is lazy.)

`RETURNING` is computed before AFTER triggers run on every engine that supports
it (SQLite, PostgreSQL), so it does not reflect a value an AFTER trigger changes.
To keep results consistent across flavors, a table's triggers are detected
during introspection and recorded as `Table::has_triggers`, and
`Dialect::returning_reflects_write($source)` returns false for such a table
(unless it is asserted volatile-free). The write then keeps `RETURNING` only for
the primary key and reads everything else back with a follow-up fetch — a lazy
fetch of the dropped volatile columns, and a full `refresh` under `auto_refresh`
— exactly as on engines without `RETURNING` (MySQL/MariaDB). DuckDB has no
triggers, so it always keeps the fast `RETURNING` path. `triggers_for_table` is
implemented per dialect (SQLite `sqlite_master`, PostgreSQL `pg_catalog`, MySQL
`information_schema.triggers`), each a single cached query.

`Table::has_volatile_columns`, `Schema::volatile_free_tables`, and
`Connection::volatile_free_tables` report which tables are free of volatile
columns.

## Addendum: Row value representation and provenance

This supersedes the earlier row model in which typed inflation could replace
STORED and unsaved data occupied one representation-ambiguous PENDING map. A
row now has five value views with distinct ownership:

- **STORED** contains pristine database-format values. A fetch keeps exactly
  what DBI returned, including the byte representation of textual values. A
  completed write records the database-format value actually bound, with a
  trusted `RETURNING` value taking precedence when present.
- **INFLATED** is a sparse, non-transactional cache of typed STORED fields.
  Scalar, undef, blessed, and unblessed reference results use the same cache
  without replacing STORED.
- **PENDING_RAW** contains the authoritative database-format snapshot for
  each unsaved data value.
- **PENDING_INFLATED** caches the typed Perl value corresponding to
  PENDING_RAW in the same transaction frame. An explicitly inflated setter
  populates both at staging time; an explicitly raw setter populates only
  PENDING_RAW and inflates lazily when read.
- **PENDING_LITERAL** contains explicit SQL expressions. It is mutually
  exclusive with PENDING_RAW and PENDING_INFLATED for a field because the
  database result is unknowable until execution.

`field(name => $value)` determines provenance before staging. A field with no
type treats ordinary values as raw. A blessed typed value is inflated. Every
other typed value is passed, with the full conflate context, to the type's
`qorm_value_type`, which returns `raw`, `inflated`, or undef. Undef means the
type cannot distinguish the representations and the setter croaks, directing
the caller to `raw_field` or `inflated_field`. Undef as a value represents SQL
NULL and is safely raw. A scalar reference or the literal-with-binds array
shape is ambiguous even for an untyped field and must be disambiguated.

`literal_field(name => $sql, @binds)` is the explicit SQL escape hatch. It
accepts either a plain SQL string or scalar reference; optional binds produce
the normal literal-with-binds representation. `raw_field` and
`inflated_field` are also explicit "I know this representation" setters and
therefore bypass automatic classification. JSON classifies non-literal
references as inflated and scalars as ambiguous; DateTime classifies
unblessed scalars as raw; UUID classifies UUID strings as inflated and packed
binary UUIDs as raw for binary storage.

Deflation happens when an inflated value is staged, not when it is saved.
PENDING_RAW is consequently a snapshot and is the only data map used to build
a row write. PENDING_INFLATED is disposable: mutating a reference returned
from it does not rewrite PENDING_RAW. A caller that wants a later mutation
saved must assign the field again. Row writes wrap PENDING_RAW values in
`DBIx::QuickORM::Type::Raw` at the Handle boundary so the existing bind path records
and sends them without double-deflation. Literals pass through unchanged.

`RowData` invalidates STORED inflations field-by-field. A base-state merge
compares incoming fields that have cached inflations or pending changes and
deletes only cached entries whose values differ; other raw fields can be
replaced without a typed comparison. A transaction frame compares every
incoming field because rollback must evict a value that may be inflated later
inside that transaction. Identical refreshes, unrelated field updates, and
pending-only changes keep their cached inflations. A changed transaction
field is recorded on that frame. Rollback deletes those entries again because
older raw values become visible, while commit preserves them because the
visible values do not change and propagates the changed-field set to an
enclosing frame. A whole-STORED clear or row invalidation clears INFLATED
immediately. A per-field STORED clear evicts only the named inflations and
marks those fields dirty on a transaction frame so rollback cannot retain an
inflation made from discarded state. It survives commit folds until it reaches
the lower stored value, while a later fetched STORED value supersedes it.
Pending caches live in their transaction frames and commit or
roll back with pending raw/literal state; map merges enforce per-field
raw/inflated/literal exclusivity across savepoint commits.

Write completion follows the same boundary. Row insert and update recover
post-deflation values from the executed statement's bind descriptors rather
than placing inflated changes into STORED. A forked update cannot inspect
child-local binds in the parent, so the child relays its exact bound values in
`sent_values`; the parent uses them verbatim. This matters for non-idempotent
and non-deterministic types.

The Handle APIs that accept caller hashrefs directly (`insert`, `update`,
`upsert`, and `cas`) still use their existing value interpretation. Extending
the provenance/classification contract to those entry points is a separate
design and implementation task; this addendum defines the row-side contract
and the already-raw handoff used when a Handle writes a row.

Keeping inflation out of raw state has a deliberate memory cost: a typed
reference may retain both its database string and expanded value. The caches
are evicted as soon as their raw source changes, but no mode discards the
authoritative raw value because raw fidelity must not depend on access order.

## Addendum: Connection-owned RowScope transaction model

This addendum supersedes the RowManager, RowData frame-stack, transaction, and
iterator-transaction portions of sections 5 and 10–13, as well as earlier
addenda that describe RowData frames or preserving row cache state across a
reconnect. The representation and provenance rules above still apply, but each
flat `RowState` now belongs to one `RowScope` instead of containing transaction
frames.

### Policy and public surface

Every ORM and connection has two boolean policies:

- `dedup => 1, cache => 1` is the default. A complete database identity reuses
  its live RowIdentity cell and scoped state, and an adequate observation may
  avoid SQL.
- `dedup => 1, cache => 0` reuses identity/state but never skips a lookup
  because state is present.
- `dedup => 0, cache => 0` constructs an identity/state cell for each result
  and always runs lookups.
- `dedup => 0, cache => 1` is invalid because cache hits require stable
  identity.

`row_manager`, connection `manager`, mutable `row_data`, RowData frame APIs,
and `for_txn` are removed. There is one concrete internal RowScope
implementation. Per-table Row subclasses remain supported for domain methods,
but do not replace state, identity, or scope mechanics.

### Connection epochs and scope ownership

A connection epoch owns a permanent base RowScope. A root transaction,
savepoint, joined nested transaction, or ORM internal transaction pushes a
child RowScope. The connection strongly owns the active scope stack. Parent
links, identity entries, scope row indexes, and statement birth-scope links are
weak.

Reconnect and disconnect end the epoch. A reconnect preserves the connection
and schema objects but creates a fresh base scope; old Rows and statements
cannot observe data through the new database handle.

The identity map key includes the epoch, source identity, and a length-prefixed
encoding of every raw primary-key value. It distinguishes live, collected,
tombstoned, and absent entries. Transaction merge plans validate all identity
changes before database commit so composite keys, binary values, rekeys, and
identity swaps cannot partially corrupt the parent map.

### Row identities, facades, and detached snapshots

A managed Row is a thin public facade over a canonical internal RowIdentity
cell. The cell holds its connection, source, lineage, epoch, and an opaque
comparison token. Its accessors resolve the appropriate RowState at call time.
Any number of facades, including different application or generated
subclasses, may reference the same cell and therefore work before, during,
and after a transaction. `$row->row_identity` returns the opaque token for
comparing this underlying identity without relying on facade reference
equality.

A result without a complete primary key cannot be tracked coherently. It is an
immutable detached snapshot that owns one RowState directly. It may be read and
cloned for insertion, but cannot refresh, stage changes, update, delete, save,
CAS, or participate in deduplication.

Top-level RowState remains alive only while a facade or active operation
references its RowIdentity cell. Active child scopes retain the compact merge
and invalidation information needed to resolve their boundary, but weak
identity indexes do not retain otherwise unused cells or Rows.

### RowState and first use

One RowState contains pristine raw `STORED`, exact fetched completeness,
sparse `INFLATED`, independent pending raw/inflated/literal proposals, the
proposal's stored basis, DESYNC, and validity information. It has no transaction
stack or lazy transaction finalizer. Public Row map readers return copies.

The first ordinary use of a pre-existing lineage in a root transaction queries
the database by primary key. Base data is only a locator and comparison basis;
it is not promoted as a root observation. This rule applies even when base has
pending data. The child receives an independently owned copy of the proposal;
the original remains in the parent, while a changed fetched basis marks the
child DESYNC as appropriate. A proposal still pending after a successful child
close remains pending when that exact child state replaces its parent state.

The first use in a savepoint or joined child copies the nearest safe ancestor
state. Mutable maps and inflated references are independently owned. A child
query can replace that copy with a more complete observation.

Field-list CAS is the deliberate exception: it uses the closest already
materialized trusted raw observation and does not query solely because a scope
boundary was crossed. CAS never guards from pending values. A successful CAS
retains only values proven by the statement or read back from the database; a
loss does not relabel stale ancestor fields as current-scope observations.

### Query birth scopes

Every statement and iterator records a weak birth RowScope and its epoch.
Results always materialize into that scope, not whichever scope is current when
they are consumed. Consumption fails if the birth scope has closed or the epoch
has changed.

Ordinary synchronous and primary-connection async queries are born in the
current scope. Aside and forked queries are born in the base scope and may be
active while a transaction runs. A base-born iterator carried into a root
transaction still materializes into base; later ordinary use of each returned
Row performs the required root-first-use query. Building the iterator inside
the transaction avoids those extra per-lineage queries.

Result consumption requires any active managed root to remain committable. A
rollback-only root rejects every statement and iterator, including base-born
aside, forked, and carried results. The caller must roll back the root before
consuming more results; the surviving base scope then resumes normally.

A primary-connection async query blocks transaction start and close because it
shares the database session. Aside and forked queries do not require force or
ignore flags.

### Relationships across scopes

`follow`, `obtain`, and `siblings` resolve Row values through the scope current
when they are called. A Handle built from a Row captures its predicate at
construction; carrying that Handle across a boundary does not rebuild the
predicate from another scope. Relationship writes use confirmed stored link
values and reject a linking field with a pending proposal or DESYNC marker.
Detached snapshots may participate only when every required linking field was
fetched.

### Transaction boundaries

The outer `txn` call checks database/managed alignment, starts a database
transaction through the dialect, pushes a root RowScope, and creates a public
transaction facade. Nested behavior is selected by the dialect's explicit
`nested_txn_mode` capability:

- `savepoint` creates and later releases or rolls back a real savepoint;
- `join_doom_parent` creates an isolated logical child without a database
  boundary;
- `unsupported` rejects nesting before SQL.

DuckDB uses `join_doom_parent`. A joined child that fails before database work
may be discarded. Failure or explicit rollback after work starts makes the
root rollback-only because the child work cannot be undone independently.
Joined work propagates through joined ancestors for this determination.

Manual and callback transactions use the same stacks and must close strictly
last-in, first-out. Destroying an active innermost facade attempts rollback and
warns. Destroying an outer facade while a child remains active dooms the root;
the child and root must still be resolved in order.

ORM multi-statement update/delete maintenance always uses a normal managed
internal boundary: a root when outside a transaction, a savepoint when
available, or the dialect's joined policy. Internal results materialize and
finish inside that child before it closes.

### Outcome ordering and merge

Before requesting commit, a child builds an immutable merge plan and validates
state and identity collisions without mutating its parent. Boundary close then
follows this order:

1. validate stack and database alignment;
2. decide commit or rollback, including rollback-only state;
3. preflight the merge when committing;
4. ask the dialect to resolve the database boundary;
5. apply the exact child-to-parent replacement only after confirmed success,
   or discard child state after confirmed rollback;
6. pop both stacks and run callbacks.

Successful child state replaces the corresponding parent state exactly. Parent
fields absent from the child are cleared; child fields not formerly present in
the parent are added. Read-only observations merge as well. This may leave the
base observation stale relative to a later external write, but it publishes the
latest observation made by this connection without creating a mixed-freshness
state.

An unclassifiable database result is `unknown`. Unknown child state never
merges. An unknown nested boundary dooms the root. An unknown root quarantines
and advances the connection epoch. A failed root commit may be classified as a
confirmed rollback only if recovery rollback succeeds.

`auto_retry_txn` retries only an action-body failure whose complete boundary is
confirmed rolled back and has no additional boundary or callback error. Commit,
rollback, callback, and unknown-outcome failures are not replayed.

### Callbacks

Local `on_success`, `on_failure`, and `on_completion` queues belong to one
facade and run after that boundary's outcome and RowScope resolution.
`on_completion` also runs for unknown. The `add_*_callback` names remain aliases
for these local queues.

Durable `after_commit`, `after_rollback`, and `after_completion` queues are
promoted only through successful child boundaries. A failed or unknown child
discards them. The root runs the outcome-specific queue and then completion
after its confirmed database outcome. Relative `on_parent_*` and `on_root_*`
parameters are removed.

### External SQL and invalidation

Raw DBI transaction control is unsupported. Before managed boundaries and at
database-operation/materialization points, the connection compares the dialect
transaction state with the managed stack. An unmanaged database transaction is
rejected. If external control changes a managed transaction, the root is made
rollback-only. Already-local Row inspection may continue because it performs no
database operation.

Raw writes cannot be detected automatically. `Row::invalidate`, connection
source/key invalidation, and connection-wide `clear_row_cache` are retained.
Write-driven invalidation is a scoped effect: commit publishes it and rollback
discards it. Source and global invalidation reach existing local and ancestor
identities, including identities for which the child had not yet created
state. Explicit schema unload source retirement is a separate non-scoped
structural operation described below; rollback cannot resurrect a source
object removed from the connection schema.

### Joins

`Join::Row` remains a composite facade and implements the distinct
`Role::JoinRow`, not `Role::Row`. Each present component is resolved through
the same connection and query birth scope as the join result. Missing
outer-join components remain absent. Component Rows retain their normal source
subclasses and all save/delete ordering rules operate on those managed
components.

## Addendum: Classified database errors and retry provenance

This addendum supersedes the unqualified `auto_retry` reconnect-and-repeat
description in section 5 and the plain-string child-error behavior in the
fork-protocol addendum. It extends the RowScope transaction outcome and retry
contract above without changing which component owns transaction state.

### Native exception values

QuickORM has one native exception hierarchy. `DBIx::QuickORM::Exception` owns
the readable message, optional Perl location, retry count, and append-only retry
context. `DBIx::QuickORM::Exception::DB` represents all classified database
failures. `DBIx::QuickORM::Exception::Aggregate` is a sibling that preserves two
or more independent failures; it is not itself a database exception or
transient condition. No public exception role is part of the contract.

Database exceptions use one of these portable categories:

- `unique_violation`, `foreign_key_violation`, `not_null_violation`, and
  `check_violation`;
- `deadlock`, `serialization_failure`, `connection_lost`, and `lock_timeout`;
- `unknown` when a database operation failed but its kind was not recognized.

Only the middle group is transient. Classification and transaction outcome are
independent: a transient condition does not prove replay safe, and a database
category of `unknown` does not mean that durability is unknown.

The database value may also carry captured SQLSTATE and native error code,
stable QuickORM operation, explicit DBI method, SQL statement, and source name.
Bind values are never retained. Driver messages and literal SQL may still
contain sensitive values and are not promised to be safe to log.

Category constants and one-true-selector construction are supported, but
predicates such as `is_unique_violation` are the preferred inspection API.
Unknown fields and categories, competing true selectors, and a category
combined with a true selector are rejected at construction.

### Classification boundaries

Only a plain exception caught directly around an actual database call is
eligible for promotion. Driver metadata is copied immediately, before tracing,
cleanup, rollback, callbacks, pings, or any other DBI call can replace it. A
reference exception is always rethrown unchanged. If dialect classification
itself fails, QuickORM warns and preserves the original database error.

The classified surface includes runtime prepare, execute, and fetch; async and
aside completion and cancellation; managed begin, savepoint, release, commit,
and rollback operations; and the explicit `dbh_call` escape hatch. SQL
construction, type conversion, row inflation, validation, and callbacks remain
outside those boundaries. Connection establishment, schema introspection, and
operations invoked directly through the public raw `dbh` are not promised to
be classified.

The runtime boundary stores SQL but not binds and gives each operation a stable
name. Deferred fetches classify when data is collected rather than only when a
statement starts. Aside handles follow the same rule on their own connection.
Forked queries use a versioned JSON envelope to reconstruct only a native
database exception from scalar fields; ordinary child exceptions, malformed or
unknown versions, and truncated streams remain generic errors.

`Connection->dbh_call($method, @args)` invokes exactly one method on the primary
DBI handle while retaining PID, async, managed-transaction-alignment, and
rollback-only guards. It rejects lifecycle methods and recognizable
transaction-control SQL. An active innermost transaction facade delegates to
the same boundary. Every accepted call conservatively marks transaction work,
even if the requested method appears local, because arbitrary driver methods
cannot be categorized safely. A statement handle returned by the method is raw
and its later operations are outside the classified boundary. Raw writes still
require explicit Row, identity, source, or connection-wide invalidation.

### Transaction propagation

The transaction finalizer records each caught value with its phase and
operation internally. Public `errors` projects the exact values in
chronological order, while `exception` remains the original action error that
forced rollback. One failure is rethrown unchanged. Two or more independent
failures produce an aggregate whose `primary` is selected from the recorded
provenance, not inferred from message text or list position. Outcome and primary
operation are included when known.

Failures that occur before a transaction facade exists, including begin and
pre-facade RowScope cleanup faults, use the same aggregate rule. Recovery that
fails after a database boundary likewise preserves both errors. Exact reference
identity is kept whenever the process boundary permits; forked transport
necessarily constructs a new database-exception value in the parent.

### Retry policy and recovery

`auto_retry` may replay only a callback the caller knows is replay-safe. By
default it accepts native deadlock, serialization-failure, and lock-timeout
errors. It excludes connection loss because the failed operation may already
have completed. A `retry_if` callback may replace that category policy.

`auto_retry_txn` first requires the transaction controller to confirm that the
action body failed and the entire boundary rolled back without another error.
Only then does it test the original value in `Transaction->exception` against
the policy. Its default accepts every native transient category. `retry_if` may
replace the category test but cannot bypass provenance. Commit, rollback,
callback, recovery, joined-boundary, external-alignment, aggregate, and unknown
outcome failures are not replayed.

Neither retry helper may start inside an open transaction. Retry `count` is the
number of repeats, so zero means one attempt. Recovery occurs only after policy
approval and while another attempt remains. Approved native connection loss
reconnects directly; other approved errors use a throw-safe health check and
reconnect only when needed. A recovery failure combines the trigger and
recovery errors instead of replacing either.

The final propagated value is rethrown exactly. Before a native QuickORM
exception escapes, retry code increments its actual retry count and appends
readable context in place. Policy callbacks therefore inspect the untouched
failure, while any other holder of the same reference observes later retry
enrichment. Non-native values are never wrapped merely to attach retry data.

## Addendum: SQL producer and language boundary

This addendum supersedes the earlier assumption that SQL::Abstract structures
and pre-rendered source monikers form a universal SQL-builder language.

QuickORM owns query intent that must retain the same semantics across every
producer: operation kind, source structure, mandatory equality criteria,
pagination, result handling, and structured bind execution. It does not own a
universal representation for caller-authored conditions, ordering, or
expressions. Those values belong to the selected producer's language and pass
through Handle without recursive interpretation.

This separation is required for correctness as well as extensibility. Row
identity and relationship restrictions cannot safely be encoded by rewriting
an opaque condition. They use a distinct immutable criteria carrier which each
producer must render as an outermost conjunction. A producer that does not
support mandatory criteria must croak instead of ignoring them; the base role
provides a uniform assertion helper for partial implementations. CAS may ask a
producer for conservative facts about its own guard language, but an absent
fact never changes the SQL and never means the guard is unsafe.

The base producer role is partial and operation dispatch is authoritative.
Capabilities describe behavior but do not gate Handle calls. Producers return
one extensible execution envelope with fresh, exclusively owned outer, bind,
and bind-spec containers. Bind positions are unique positive integers.
Unknown envelope and bind keys survive so a future producer can add metadata
without changing the transport boundary. The final addendum below supersedes
this addendum's former always-on validation-and-copy requirement.

Composite sources no longer render SQL themselves. Join exposes components
and links, LiteralSource exposes trusted text and placement facts, and a
derived Handle exposes its inner semantic request. A producer renders only the
shapes it adopts. Derived Handles require the exact same connection-owned
producer instance on both sides so QuickORM never attempts an implicit
cross-language or cross-connection translation.

At this stage the default moved from the broad `SQLAbstract` name to
`SQLAbstractPlus`; the maintained-Internal addendum below supersedes that
intermediate default. The public `SQLAbstract` and `SQLAbstractPlus` classes
are siblings over a private adapter: the former preserves a native, narrow
SQL::Abstract boundary, while the latter preserves QuickORM's existing
extensions. `LiteralSQL` proves that Handle can carry another language while
retaining mandatory criteria and structured execution. Parsing literal SQL
for diagnostics was rejected because it would make a supposedly literal
producer depend on an incomplete SQL grammar and dialect-specific rewriting.
Generated identifiers are always quoted independently of connection-side
builder setup, while caller-authored literal text remains trusted and opaque.
LiteralSQL composition preserves structured bind provenance so raw values are
never reclassified for field deflation when a composed fragment is reused.

Reusable feature roles implement the stable QuickORM extensions without
claiming that their opaque query syntax is universal. A producer can consume
all of them, consume only a subset, implement equivalent operations itself, or
croak for unsupported semantics.

SQL-builder instances are query-stateless but connection-owned. Every builder
consumes the base producer role's read-only `dialect` attribute. A connection
constructs and caches one instance per configured builder class, adopts only
an unbound instance or one already bound to its exact dialect, and rejects
cross-connection reuse. Reconnect replaces the dialect on every owned builder,
including instances retained by long-lived Handles. Builders never retain a
strong connection reference.

ORM defaults and `Handle->sql_builder` accept short class names under
`DBIx::QuickORM::SQLBuilder`, already-prefixed names, leading-`+` external
classes, or blessed instances. A top-level language value advertising a
builder follows the same ownership rules.

An ORM-level blessed default is a prototype, not the instance adopted by a
connection. Each connection receives an outer copy whose nested unblessed
hashes, arrays, scalar references, and references are recursively isolated.
Blessed objects and other opaque reference types remain shared and must be
immutable unless the producer's connection-copy hook isolates them.

## Addendum: Maintained Internal SQL builder

QuickORM now ships a maintained SQL engine derived from SQL::Abstract
2.000001. The import retains exact source and license provenance, upstream
core tests, and differential fixtures. Its compatibility claim is deliberately
limited to documented SQL::Abstract core construction, condition, ordering,
quoting, CRUD, value, and bind behavior. General plugin loading, lazy statement
parts, DBIx::Class-private integration, 1.x subclass-hook rewiring, and
undocumented object layout are excluded and tested as such.

`Internal` places QuickORM's producer facade over that engine. It consumes the
same structural-source, derived-source, count, upsert, literal-expression, and
mandatory-criteria machinery as SQLAbstractPlus while owning its complete
language implementation. ExtraClauses statement forms are built into the
engine rather than registered as external plugins. Dispatch tables are private
implementation state, not an extension API.

Internal also owns semantic JSON values, extraction, text extraction, and path
existence. Dialects render those nodes or reject them before SQL is returned.
Path steps can explicitly distinguish `{key => "0"}` from `{index => 0}`;
plain digit-only steps retain index shorthand.
Containment is enabled only where shared fixtures establish compatible native
semantics; dialect-specific construction and mutation remain available through
producer-owned structured literal expressions.

Internal builds conflict targets, conflict assignments, and RETURNING through
its full-statement structures. The reusable upsert role may extend an insert
envelope for other producers whose contract is mechanical SQL composition.

Future projection, subquery, and correlation work treats Internal as its
primary complete producer. Internal may lower those features through its
absorbed statement structures, but Handle must continue passing producer-owned
language values opaquely and must not expose Internal's representation as a
universal query AST.

Internal is the connection default. SQLAbstractPlus remains available as the
external SQL::Abstract-backed migration choice, and changing this default does
not alter explicit Handle or ORM builder selection.

## Addendum: Relationship-scoped inserts and observational producer validation

This addendum supersedes the SQL-producer addendum's requirement that Handle
always validate and copy every execution envelope.

SQL producers are trusted extension code and own the mutable transport
containers they return. Every invocation supplies a fresh envelope hash, bind
array, and bind-spec hashes which QuickORM may annotate while executing.
Normal queries do not copy or validate these containers. A producer violating
that ownership or structural contract may fail at DBI or the database.

Strict envelope validation is instead controlled by the immutable
per-Connection `debug` boolean. Its purpose is earlier diagnostics in author
tests, producer conformance suites, and deliberate debugging sessions. Debug
is observational: for valid work it invokes the same producer operation once,
passes through the exact produced envelope, executes the same database path,
and does not add lazy work, caches, retained references, object mutation,
timing output, or alternate implementations. It may only add scrutiny,
warnings explicitly promised by a check, and earlier errors. In particular it
does not select experimental fast versus stock construction paths.

The default is resolved once per ORM and is true only when
`AUTHOR_TESTING && TEST_ACTIVE && !AUTOMATED_TESTING`; explicit configuration
always wins. Builder prototypes do not carry this setting between
connections. Connection adoption and reconnect binding install the owning
Connection's value.

Relationship read constraints and relationship insert provenance are now
separate. `follow` freezes read criteria, ordered local/target column pairs,
and—only for a stored Row with no pending link field—a raw stored write
snapshot. A derived Handle retains that Row strongly. Reads keep their frozen
meaning. Insert consumes only this recognized relationship provenance, after
confirming that current local RowState still agrees, and rejects every
ambiguous case. `insert_related` delegates to this mechanism. Other mandatory
criteria and ordinary WHERE state remain read constraints and cannot be
silently discarded by insert or upsert.

## Addendum: SELECT projections and Row materialization sources

Generated SELECTs have one immutable, producer-neutral Projection owned by the
Handle. It describes ordered stable ORM output names, originating source
metadata, structured producer expressions, type and affinity facts, and which
shape aspects remain unknown. Projection metadata describes result shape; it
is not a universal SQL expression language and is not retained in execution
envelopes.

Internal and SQLAbstractPlus render known fields from their physical
expressions and emit stable ORM-facing labels. Narrow SQLAbstract deliberately
keeps its native behavior, and literal or otherwise opaque outputs remain
incomplete. Fetch-time remapping remains idempotent for drivers and producers
which return physical names. Derived Handles expose exact fields, types, and
affinities only when their inner Projection is complete; incomplete shapes
remain non-enumerable and derived Rows have no inferred identity.

Every query source supplies `row_source`, defaulting to itself. The query
source remains authoritative for SQL generation, Projection construction,
writeability, and diagnostics. The effective Row source is carried separately
on every synchronous, asynchronous, aside, and forked statement handle and is
authoritative for Row construction, field types, RowScope identity, and cache
placement.

A distinct Row source is valid only when a complete Projection maps each
output name to a compatible Row-source field with compatible type and affinity
metadata. Every unbound Row query using a complete shape must include every
primary-key member and is rejected before statement execution otherwise.
Data-only and no-row operations do not materialize Rows and therefore do not
require identity fields. A Row-bound operation may use primary-key values from
that Row while fetching a partial shape. The statement freezes the exact
RowIdentity cell and raw primary-key tuple used to build its criterion.
Materialization completes or verifies the result with that tuple and rejects
it if the cell was invalidated or rekeyed after launch; it never rediscovers
an earlier query's identity from later mutable Row state. Such an observation
replaces the known stored-field set with the projected fields plus the
established primary key; unrelated omitted fields are not retained as though
they were fetched. A genuinely opaque shape cannot prove identity completeness,
so fetched data becomes a detached snapshot even if it happens to contain
primary-key-looking values. Row-bound operations always authorize
compatibility by exact effective source-object identity; equal display names
are diagnostic text, never identity.

## Addendum: Mixin-composed runtime subclasses and canonical Row identities

This addendum supersedes the abandoned generic-wrapper design. Runtime
composition uses real generated subclasses and a deliberately limited Mixin
facility. The only indirection retained is the RowIdentity cell required to
let multiple public Row facade classes share one canonical database identity
and scoped state.

Build-time DSL plugins and runtime object plugins are independent extension
channels. `plugin` and `plugins` construct objects whose `munge` methods modify
build frames. Runtime `P()` accepts plugin prefixes, never those instances, and
does not run `munge`.

A runtime prefix conventionally provides `Connection`, `Handle`, `Row`,
`Iterator`, and/or `JoinRow` Mixin packages. Short prefixes resolve below
`DBIx::QuickORM::Plugin`; a leading `+` names an exact external prefix.
Ordinary kinds require every explicitly requested prefix to provide their
Mixin. A configured Row prefix is accepted when it provides Row, JoinRow, or
both, and each Mixin applies only to its matching result kind.

Runtime Mixins use `DBIx::QuickORM::PluginMixin`, not Role::Tiny. Import
arguments declare simple Object::HashBase attributes. `inject` supplies a
method only when it is absent at that point in ordered composition. `override`
supplies a method only when it is present and receives the prior coderef as
its first argument. A Mixin may declare both forms for portability. Anonymous
implementations receive meaningful names with `Sub::Util::set_subname`.
PluginMixin is deliberately not a general role system: ordinary QuickORM
contracts continue to use Role::Tiny.

The process-global factory validates the configured/application base, creates
a namespace with that base in `@ISA`, aggregates Object::HashBase attributes,
installs a leading explicit composition map, applies Mixins in order, and
publishes immutable metadata only after successful construction. A Mixin base
must subclass the corresponding native QuickORM class. A contract-only
Iterator class may be selected exactly without subclassing when no Mixin must
be applied. Generated classes are cached by kind, original base, ordered
normalized prefixes and resolved Mixins, and explicit composition identity.
The registry retains generated namespaces for the process lifetime. Reusing
the same coderefs reuses a class; each fresh anonymous closure is a distinct
composition and creates a distinct namespace.

Mixin attributes are ordinary generated-object state. There is no delegate,
plugin-state hash, `AUTOLOAD`, `unwrap`, return classifier, autowrap, or
autoimmu behavior. A Mixin override participates in ordinary Perl polymorphism
and must preserve the contract of any native method it replaces. QuickORM does
not guess which return values need changing or recursively rewrite returned
containers. Contract-breaking compatibility behavior must use new method
names.

Lifecycle declarations are purpose-specific. `init` runs after a freshly
constructed object is usable. `recompose` runs after instance `P()` creates a
Handle or Row of another generated class. `reinit` runs after an immutable
Handle successor copies and resets ordinary state. Callbacks run in Mixin order
and return values are ignored. One lifecycle does not imply another. Failure
of a configured Connection `init` releases the already established primary
database handle through the normal disconnect lifecycle before propagating the
initialization error.

`P()` is a class operation for Connection, Handle, Row, Iterator, and JoinRow.
It returns the generated class. Handle and Row also support instance `P()`.
Handle composition creates an immutable successor and Row composition creates
a new facade over the exact same RowIdentity cell. Connection, Iterator, and
JoinRow instances reject `P()` because their composed class must be selected
before construction.

ORM configuration has independent application bases and ordered default
plugin specifications for Connection, Handle, Row, and Iterator. Table
`row_class` remains the Row application base. Handle's `rows_as` and
`iterators_as` immucessors select exact result classes and accept `undef` to
clear back to configured defaults. An exact selection wins without silently
adding configured Mixins. `row_class` remains source metadata and rejects an
argument with a suggestion to use `rows_as`.

Handle Mixins do not activate Row Mixins automatically. Row Mixins never apply
to JoinRow; a plugin supplies the distinct JoinRow Mixin when joined-result
behavior is wanted. Outer JoinRow Mixins do not propagate to fractured
component Rows. Dynamic Handle Mixins follow that Handle's immutable successor
lineage but do not become ambient defaults for independent Handles.

Deduplication, RowScope, and identity maps retain RowIdentity cells rather than
public facades. One cell identifies a live Row lineage within a connection
epoch; any number of facade classes may reference it. RowScope owns managed
RowState, while a detached cell owns its immutable snapshot state. Facade-local
Mixin attributes remain outside shared identity and state. The public
`row_identity` method returns an opaque token suitable for reference comparison
between facades.

`Row::Async` carries the exact eventual Row class chosen by its Handle.
Relationship traversal uses the target Handle/source class selection rather
than inheriting Mixin state from the originating facade. Iterator construction
uses the `Role::Iterator` contract and its stable `from_generator` entry point.
Every generated Iterator class owns a constructor shim around the effective
application-base or Mixin implementation, validates that it returned an
instance of the selected generated class, and runs Mixin `init` exactly once.
The native Iterator constructor does not itself dispatch Mixin lifecycle, so
an application base may override `from_generator` without bypassing or
duplicating initialization.

Already published generated classes cannot safely observe methods later added
to their base, because a generated Mixin method could mask the new accessor.
Schema autorow growth asks the factory to reject such collisions before
installing a new base-class method. Table growth validates a complete autorow
installation plan against a candidate Schema before changing the live Schema
or installing package methods.

## Addendum: Ordered connection lifecycle and query hooks

Database and ORM definitions may each contribute ordered `on_connect`,
`on_disconnect`, and `on_query` lists. A scalar entry is treated as a
one-element list, repeated DSL declarations append without mutating a caller's
array, and build-time plugins may append the same normalized metadata while
compiling a frame. Effective Connection lists place database entries before
ORM entries. Lifecycle lists accept nonempty SQL strings and coderefs; query
lists accept coderefs only. Ad-hoc runtime `P()` composition remains a separate
extension channel and never replays lifecycle hooks.

Every database handle owned by a Connection runs its connect list after DBI
attributes and required dialect setup have completed. The callback context is
a plain hash containing the dialect, database definition, connection purpose,
and executor pid. Primary, reconnect, and private ORM-managed aside and
fork-child handles all use this contract; dialect-detection probes and public
`aside_dbh` handles do not. SQL entries run through `dbh->do`. A connect
failure identifies its ordered entry, closes the unusable handle, and prevents
it from becoming observable as a live Connection handle.

Reconnect is an atomic Connection transition: public Connection operations
remain unavailable through replacement-handle setup, connect hooks,
connection-local schema cleanup, and SQL-builder rebinding. Reconnect hooks
must use their supplied DBH and context. Transition-in-progress and retained
transition-failure diagnostics are distinct, and a retained exception marks
the Connection unavailable even when that exception overloads boolean false.

Disconnect entries run in deterministic order before an owned live handle is
closed. Their failures warn and do not prevent later entries or the actual
disconnect. They are deliberately skipped for an inactive or already-dead
handle, an inherited handle in the wrong process, and global destruction.
Private aside and fork handles are explicitly finalized in their owning
process so their normal disconnect lifecycle does not depend on destruction.
Warning handlers cannot promote hook-failure diagnostics into exceptions which
replace the primary operation or interrupt later hooks and handle cleanup.

`on_query` observes generated data statements once their result or error is
available. Each callback receives exactly `statement`, `binds`, `duration`,
`source`, `connection`, `pid`, and `error`; binds can contain sensitive
application data. Callback failures warn and never replace the database
result or classified exception. Transaction control, connection liveness,
schema introspection, lifecycle SQL, and raw `dbh` or `dbh_call` work remain
outside this observation boundary. A query issued recursively from an
`on_query` callback on the same Connection is also outside the boundary, which
prevents callback recursion while leaving other Connections independent.

Synchronous queries deliver the event on return or failure. Driver-async and
aside successes deliver it at terminal statement finalization, after releasing
their primary async slot or private handle; this permits a callback's
non-observed recursive query on the same Connection to proceed. Their deferred
failures likewise release owned resources before delivery. A fork child sends
transport-safe statement, bind, duration, pid, and outcome metadata through
the existing result pipe, but only the parent invokes callbacks, restoring
its own source and Connection objects. Destruction delivers an event only when
it successfully obtains a result; cancellation, invalidation, and non-owner
destruction do not manufacture one. Dropping an unread ORM-owned aside handle
drains its private query so the terminal event is delivered; destruction may
block until that query finishes. Duration measures executor work, not time
waiting for later result collection. When no query hooks exist, the execution
path allocates neither timing state nor an event payload.

`add_query_hook` is the only mutable operation: it appends one callback to a
Connection's private effective list. Existing database and ORM definitions
remain immutable.

Public `aside_dbh` is an unmanaged convenience operation. It returns a new raw
DBI handle obtained from the database definition, registers no ownership with
the Connection, runs no connect, disconnect, or query hooks, and leaves
disconnect responsibility with the caller. Private ORM aside and fork query
paths remain owned and use the lifecycle and parent-observation rules above.

## Addendum: Restricted initial schema introspection

An autofilled ORM may restrict its initial schema with `only_tables`.
Selectors are normalized once across the DSL, `quick()`, ORM configuration,
and per-connect overrides. Exact names and regular expressions share one
mapping of declared ORM names to physical relation names. The Schema hash key
is a declaration's authoritative ORM name and remains so when it differs from
the Table object's `name` attribute. A sole `undef` or `*` is unrestricted, an
empty direct selector loads no tables, and the DSL uses the unambiguous
`no_tables` spelling for that case. Exact unknown or autoskipped names fail;
patterns may match nothing and silently respect autoskip.

The unrestricted connection path remains the existing eager path. A
restricted connection first takes one physical catalog snapshot, selects from
the union of catalog and declared spellings, and constructs only that subset.
Dialect implementations push the subset into fixed metadata sweeps where
practical, but the contract promises omission of excluded Table construction,
autofill hooks, link resolution, and validation rather than a universal SQL
query-count reduction. Every relation kind treated as a table, including
views and dialect-visible temporary tables and views, participates.

A restricted Schema enumerates only loaded Table objects while retaining the
initial physical catalog, deferred declarations, a canonical spelling map,
and pending direct links. The catalog records that a relation existed and any
classification facts available at enumeration time; it is not cached column
metadata and does not promise continued existence. Links whose known endpoint
was excluded remain pending until both endpoints are available. Ordinary
lookup distinguishes such a known unloaded endpoint from a true unknown
name. Initial restricted construction does not itself grow or refresh the
Schema; those operations are explicit Connection lifecycle APIs.

## Addendum: Explicit connection-local schema lifecycle

`load_tables` grows a connection schema without replacing its Connection.
Exact names are idempotent when already loaded and otherwise select from the
retained catalog or perform one live catalog probe, which permits newly
created permanent tables/views and temporary tables/views. Regular
expressions expand only the retained initial catalog. Every subset is selected
from introspection results by physical `db_name`, merged with its pristine
declaration, and integrated through the same canonical link and autorow path.
Each physical relation may have only one ORM Table declaration; Schema
construction and later table addition reject duplicate `db_name` ownership.
Exact loading accepts either that declaration's authoritative Schema key or
its unique physical name, and unloading plus later loading preserves that key
independently of the Table object's `name`.
Loading never recursively expands a relationship closure.

`load_all` loads every remaining non-autoskipped initial-catalog relation and
then requires all direct links to resolve before discarding restricted state.
A failure retains restricted state so the caller can correct the database or
configuration and retry. The Dialect owns a narrow schema-cache reset seam for
memoized facts such as trigger catalogs; there is no general statement-cache
flush.

When `autoload_links` is enabled—by default only for an initially restricted
Connection—the shared direct-link resolver may load one omitted,
catalog-known target and retry once. It never probes an arbitrary unknown
traversal spelling, loads a relationship closure, or affects ordinary table
lookup and enumeration. An exact autoskipped target fails explicitly.

`unload_tables` is metadata-only. It removes a source and dependent resolved
links, retains definitions as pending where applicable, purges that exact
source from every live Row identity map, and permanently retires the old
source object. Retained Rows and Handles therefore report the structural
unload reason and cannot attach to a later Table object with the same name.
The complete retirement batch is preflighted against an independent candidate
Schema before live Table objects or identity maps are changed. Link rebuilding
and autorow planning must both succeed before the live transition is
published.
Unloading does not remove package-global methods already published by
`autorow`; unload followed by another load is not a supported hot-schema
refresh mechanism.
Generated relationship accessors resolve their current Link dynamically by
both sides' columns (or by an explicit alias), so an accessor cannot retain a
removed Link object and distinct foreign keys are not collapsed merely because
their local columns match.

Schema growth is additive. Metadata for an already loaded relation is not
re-introspected or replaced in place. Schema changes normally accompany Perl
code changes and require a process restart; migration code establishes a fresh
application lifecycle after its DDL completes. Temporary tables and views use
distinct names rather than shadowing loaded permanent relations.

Managed transactions permit only exact additive loading. Every source records
the policy by which it first entered the transaction lineage. An explicit
load promotes across committed savepoints but is unconditionally unloaded at
outer completion. A source introduced by bounded traversal promotes across
savepoints and survives outer commit, because successful traversal may have
returned Rows or Handles, but unloads on rollback. A later traversal does not
change an explicit source's policy. Pattern loading, `load_all`, and unloading
a pre-existing source are prohibited inside a managed transaction.
Structural retirement is non-scoped and occurs even as a RowScope is being
discarded. Rollback cleanup also removes post-snapshot discovery facts and
source-owned relationship definitions learned only within that failed
boundary, leaving long-lived schema metadata unchanged. Successful completion
retains relationships learned from the committed database as deferred facts.
Application-declared relationships survive both rollback and reconnect as
deferred facts; only discoveries owned by the failed boundary or former
database session are discarded. An unexpected bookkeeping failure after a
database boundary has resolved reports the already confirmed commit or
rollback outcome rather than implying that the database operation failed.

In-place reconnect preserves the original permanent Schema and restricted
catalog while retiring every dialect-identified connection-local loaded
source and every source discovered by an exact post-snapshot probe. Temporary
facts are removed from the retained catalog, so later exact loading probes the
new database session. When an application declaration still relates a
retired session-local source to a surviving source, that endpoint remains
known but unloaded and the Schema becomes restricted. An explicit
`load_tables` call must validate that endpoint against the current session,
but only a successful `load_all` completes and clears the restricted state. An
unlinked session-local retirement does not make an otherwise eager Schema
restricted. ORM-level reconnect still creates a new Connection from the ORM's
configured initial restriction. Schema catalog reads use the primary handle
and inherit the database's own transaction visibility rules.
