# ARCHITECTURE.md

Authoritative design for the `DBIx::QuickORM` rewrite. Where this
file and any other project document disagree, this file wins. Flag the
conflict instead of silently picking one.

Status: decisions the owner has made are stated as rules. Open questions go in
`PLAN.md` under "Open decisions". Work not yet built lives in `PLAN.md`
under "TODO". Recorded rulings, with their evidence, live in
`RULINGS.md`.

This design restarted the rewrite from the owner's simplified notes (`RULINGS.md`,
"The MVP restarts from the simplified `mvp2` design"). The `old*/` trees and
the first MVP (`mvp/`), both now in the archive beside this repository
(`AGENTS.md`, "Reference trees"), are prior art only. Code and
facts from them are brought in piece by piece where this document asks for
them. None defines behavior here.

---

## 1. Principles and scope

- **Simple and modular.** Each part does one job, and the least code that
  keeps the essentials wins. When transaction management needs more than
  ordering commits and rollbacks and expanding and collapsing the lookup
  table, that is a sign of drift: stop and flag it.
- **The database is the only schema.** The ORM scans it. Users adjust what the
  scan found (types, omitted fields, row classes, virtual foreign keys). They
  never declare tables or columns. Temporary tables are one exception
  (section 10.9, `RULINGS.md`, "Temp tables and views"). Schema building is
  the other, and only creates a new database: once it exists, the scan is
  the truth and the definitions go unused (section 10.10, `RULINGS.md`,
  "Schema building").
- **The ORM operates on plain hashrefs.** Row objects are optional wrappers
  that hold a row hash and handle inflation. Everything the ORM does works the
  same with no row class at all.
- **The ORM owns its database handle.** Once it creates or is given a handle
  it may set attributes on it, and other code changing attributes, running
  SQL, or controlling transactions on that handle is unsupported and
  considered broken.
- **IPX.** The project follows `~/projects/Agents/IPX.md`: thin Interface
  objects, complex work in Process modules. The ORM itself keeps only
  primitive operations. Anything more elaborate is a Process module that
  decides for itself how to use them.
- New development: no legacy callers and no backward compatibility.

Built:

- Construction from a handle, a connect sub, or credentials.
- A scan of the live database into a map.
- Class-based definition through a small DSL.
- Backends: PostgreSQL, MySQL, MariaDB (separate from MySQL), SQLite, DuckDB,
  all from the first cut (`RULINGS.md`).
- Row lookup table with canon checks and a row cache.
- CRUD operations: insert, bulk insert, fetch, refresh, update (with
  compare-and-swap), delete, follow a foreign key.
- Types: JSON, UUID, DateTime, Boolean, chosen at scan time.
- Transactions and savepoints, retry of root transaction blocks, classified
  database errors.
- Handles over tables or queries, iterators, value markers, `RETURNING` where
  the backend supports it.
- Joins (flat join rows) and aggregation (`group_by`, `having`, computed
  fields).
- Async, aside, and forked queries.
- Temporary tables and views (section 10.9), and schema building (section
  10.10).

Not built yet (`PLAN.md`, "TODO"): row identity (one object per database row: without it, several
row objects may track the same row), field aliases and table aliases outside
joins, collapsing join results into nested structures.

---

## 2. Toolchain and dependencies

- Build: Dist::Zilla, following `~/projects/Agents/DZIL_GUIDE.md`.
- Objects: `Object::HashBase`. Roles: `Role::Tiny`, composed with `with` after
  the `Object::HashBase` import.
- Database access: `DBI`. Drivers: `DBD::Pg`, `DBD::MariaDB` (the only
  MySQL-family driver, `RULINGS.md`), `DBD::SQLite`, `DBD::DuckDB`.
- SQL building: the Handle's builder, `SQL::Abstract` 2.x by default (section
  10.4). The CRUD operations generate their own trivial SQL.
- Types: `Cpanel::JSON::XS`, `UUID`, `DateTime`, `DateTime::Format::Pg`,
  `DateTime::Format::MySQL`, `DateTime::Format::ISO8601`.
- Forked queries: `Atomic::Pipe`.
- Tests: `Test2::V0`, `DBIx::QuickDB` and `Test2::Tools::QuickDB`.

Prerequisite tiers:

- Runtime requires: `DBI`, `Importer` (the DSL), `Object::HashBase`,
  `Role::Tiny`, `SQL::Abstract` 2.000003+, `DBD::SQLite` 1.70+ (required so
  one backend always works, 1.70+ for RETURNING), `Cpanel::JSON::XS`, `UUID`,
  `DateTime`, `DateTime::Format::Pg`, `DateTime::Format::MySQL` 0.08+,
  `DateTime::Format::ISO8601`, `Atomic::Pipe` 0.033+.
- Runtime suggests and develop requires: `DBD::Pg`, `DBD::MariaDB`,
  `DBD::DuckDB`.
- Test requires: `Test2::V0`, `Test2::Tools::QuickDB`,
  `DateTime::Format::Strptime`.

Perl floor (5.14), signatures (off), POD layout, and test layout are declared
in `AGENTS_OVERRIDE.md`.

---

## 3. Modules

Keep the set small. Add a module only when a real need appears.

| Module | Job |
|---|---|
| `DBIx::QuickORM` | The ORM: configuration, map setup, row-class resolution and row building, connector, current Connection. Users hold this object. Its CRUD operations delegate to the Connection and wrap the returned data in row classes. |
| `DBIx::QuickORM::ORM` | Base class for class-based ORMs (`My::ORM`). Its `new` collects DSL specs (section 13). |
| `DBIx::QuickORM::DSL` | The `orm`, `table`, and `row` blocks and their keywords. |
| `DBIx::QuickORM::Connection` | The data layer: dbh, dialect, pid, the map, `retain_cache`, `enforce_canon`, `isolation`, `time_zone`, `datetime_parsers`, transaction stack, lookup table, and the CRUD operations over hashrefs. Holds no reference to the ORM. |
| `DBIx::QuickORM::Role::LookupTable` | What a Connection calls on its lookup table, with defaults for `differ`, `canon_reason`, and `lookup_value` (section 6). |
| `DBIx::QuickORM::LookupTable` | Base class: the weakly held connection and the settings taken from it (section 6). |
| `DBIx::QuickORM::LookupTable::Identity` | The default lookup table: levels, canon checks, ingest rules, cache clearing (section 6). |
| `DBIx::QuickORM::LookupTable::Scoped` | No cache, canon only within the transaction boundary (section 6). |
| `DBIx::QuickORM::LookupTable::Unchecked` | No cache and no canon checks (section 6). |
| `DBIx::QuickORM::Debug` | What `debug => 1` records: the caller slot, why hashes stopped being canon, the last clears (section 6.8). |
| `DBIx::QuickORM::RowState` | Whether a row hash is stored (deleted, vivified, rolled_back, key_lost), and the per-transaction undo of those marks (section 6.7). |
| `DBIx::QuickORM::Txn` | A transaction or savepoint: commit, rollback. |
| `DBIx::QuickORM::Map` | The database map: one object over plain data, each table behind a `Map::Table`. |
| `DBIx::QuickORM::Map::Table` | One table of the map: a blessed closure over its record, which rows keep. |
| `DBIx::QuickORM::SchemaBuilder::Table` | A table's description as plain data: fields, indexes, primary key, constraints, foreign keys, row class, `fill`. The base for every table builder, and what a `schema` block builds. |
| `DBIx::QuickORM::SchemaBuilder::Table::Temp` | The table builder `temp_table` hands out. `build` creates the table as temporary. |
| `DBIx::QuickORM::SchemaBuilder::ORM` | What the `orm` block's `schema` block describes: settings, extensions, and the header and footer SQL around the tables. |
| `DBIx::QuickORM::Connection::Offline` | The stand-in connection of an offline ORM: a dialect and a map, no database, a `dbh` that croaks. |
| `DBIx::QuickORM::Command::GenerateSQL` | What `qorm-generate-sql` runs: loads an ORM class and prints its `build_sql`. |
| `DBIx::QuickORM::Process::BuildSchema` | Turns table definitions into the SQL that creates them, in an order that works (section 10.10). |
| `DBIx::QuickORM::Source::Table::Temp` | A temporary table or view the ORM created: a `Source::Table` that also drops it, reports whether it still exists, and refuses use once it is gone. |
| `DBIx::QuickORM::Role` | Namespace package only: `$VERSION` and POD, no logic. |
| `DBIx::QuickORM::Role::Source` | What a handle reads from. |
| `DBIx::QuickORM::Source::Table` | A table source: its name and the map. |
| `DBIx::QuickORM::Source::Query` | A query source: SQL and binds. |
| `DBIx::QuickORM::Source::Join` | A join source: base table plus joined components, its select list and labels. |
| `DBIx::QuickORM::JoinRow` | A join result row: component rows by alias, and raw data. |
| `DBIx::QuickORM::AggregateRow` | A computed row: the ORM, source, column records, and row data. It inflates and follows foreign keys per column. |
| `DBIx::QuickORM::Handle` | Query construction. It delegates to CRUD operations and iterators. |
| `DBIx::QuickORM::Iterator` | Iteration over fetched rows: its own position over the query its handle shares. |
| `DBIx::QuickORM::Role::Row` | Row logic. It requires `orm`, `table`, `row_data`, `set_row_data`. |
| `DBIx::QuickORM::Row` | Default row class, consuming the role. |
| `DBIx::QuickORM::Role::Type` | Type interface. |
| `DBIx::QuickORM::Type::{UUID,JSON,DateTime}` | Built-in types. `Type::DateTime::Lazy` is what DateTime inflates to. |
| `DBIx::QuickORM::Value` | Value markers: `raw`, `inflated`, `binary`, `sql` (section 10.5). |
| `DBIx::QuickORM::Exception::DB` | A classified database error (section 9). |
| `DBIx::QuickORM::Role::SQLBuilder` | The Handle's SQL builder interface. |
| `DBIx::QuickORM::SQLBuilder::SQLAbstract` | The default builder. |
| `DBIx::QuickORM::Role::WhereBuilder` | A where builder's interface: `can_build_where`, `build_where` (section 10.4). |
| `DBIx::QuickORM::WhereBuilder::{RawSQL,Simple,SQLAbstract}` | The default where builders: raw SQL, plain equality hashes, and SQL::Abstract syntax. |
| `DBIx::QuickORM::Dialect` | Base for backend facts, scan helpers, session setup. |
| `DBIx::QuickORM::Dialect::{PostgreSQL,MySQL,MariaDB,SQLite,DuckDB}` | One per backend. MySQL and MariaDB share code where they behave the same. |

Ownership: the ORM owns its Connection, the Connection owns its map reference,
lookup table, and transaction stack. The Connection never refers back to the
ORM: it takes hashrefs and returns hashrefs, and building row objects is the
ORM layer's job (the ORM's delegators, Handles, rows). Handles hold the ORM
and their source, and rows hold the ORM and their table name. Nothing but the
Connection keeps a database handle: everything else asks the ORM, because a
fork or reconnect replaces the Connection.

The distribution is one unit: any of its modules may call another's private
methods where it makes sense. A method goes public only when users would
want it (`RULINGS.md`).

---

## 4. Construction and connection

### 4.1 Arguments

```perl
DBIx::QuickORM->new(
    # exactly one connection form
    dbh         => $dbh,
    connect     => sub { ... },        # must return a new, uncached handle every call
    credentials => {dsn => ..., user => ..., pass => ..., attrs => {...}},

    db_map          => $map,           # optional, deep-cloned, the scan is skipped
    row_class       => $class_or_undef,    # default DBIx::QuickORM::Row, undef = hashrefs
    row_classes     => {table => $class_or_undef},
    row_namespace   => $namespace,     # a row class per table, named from it (section 5.3)
    row_class_name  => sub { ... },    # table in, class name part out (section 5.3)
    omit            => {table => \@fields},
    default_fields  => {table => \@fields},
    auto_omit       => {types => [...], db_types => [...]},   # default none (section 5.3, step 4)
    types           => {table => {field => $type_or_undef | {class => ..., format => sub {...}, generate => $mode}}},
    type_options    => {TypeName => {format => sub {...}, generate => $mode}},   # every field of a type (sections 7.4, 8.2)
    autotype        => [...],          # default [UUID, JSON, DateTime], undef or [] = off
    append_autotype => [...],
    fks             => {table => {other_table => [{our_field => other_field}]}},
    lookup          => $name,          # lookup table class, default 'Identity' (section 6)
    retain_cache    => $bool,          # default 0, croaks with a lookup table that does not cache
    enforce_canon   => $bool,          # outside transactions, default 1
    isolation       => $level,         # root transactions and the session, default 'read committed' (section 10.1)
    time_zone       => $tz,            # default 'UTC' (section 7.3), alias: tz
    datetime_parsers => [...],         # extra DateTime parsers (section 7.3)
    sql_builder     => $class_or_obj,  # default DBIx::QuickORM::SQLBuilder::SQLAbstract
    where_builders  => [...],          # default [RawSQL, Simple, SQLAbstract] (section 10.4)
    like_aggregates => [...],          # added to the built-in min, max (section 10.8)
);
```

`new` takes a flat list or one hashref. Mixing connection forms croaks, and
so does any unknown argument.

### 4.2 One connector

All three forms reduce to one internal connector the ORM calls when it needs a
handle. Credentials become a connector over `DBI->connect`. `connect` is used
as given. `dbh` becomes a connector that returns that handle once and croaks
on any later call. With `dbh`, nothing that needs a second handle works (fork
reconnect, aside, forked queries) and each croaks when asked. Nothing else in
the code branches on which form was used.

### 4.3 Handle checks and session setup

Run once on every new handle, whatever form produced it:

- `RaiseError` must be on: credentials force it on, and a `dbh` or `connect`
  handle with it off croaks. `PrintError` is turned off and
  `AutoInactiveDestroy` on. `HandleError` is set to raise classified errors
  (section 9).
- The driver name is looked up in one table of supported drivers. Anything
  absent croaks naming them. No DSN parsing. `new(dialect => $class_or_object)`
  skips that lookup: the given dialect (a class loaded when missing, or an
  object whose settings are copied) is built for each handle, the ORM's first
  and every later connection (`_connect_like`), and for schema building with
  `new(build_schema => 1)`. The Dialect base
  croaks, naming the method, when a dialect lacks one every dialect needs.
- Without one, the dialect is chosen in the same step, for the first
  connection. Later connections (`_connect_like`) copy the first one's
  dialect. For the MySQL family it comes from
  the server version, never the driver: MySQL versus MariaDB is a server fact.
  Percona and MySQL Community are not split.
- The dialect is an object, one per Connection, holding the server's version
  (`server_version`), read once here: PostgreSQL's `pg_server_version`, and
  `major * 1_000_000 + minor * 1_000 + patch` from `version()` (MySQL,
  MariaDB, DuckDB) or `sqlite_version()`. Version-dependent SQL reads it (the
  PostgreSQL unique-key scan before and after 11). Methods keep their names,
  and ones that need no server fact still work on the class, which code
  running outside a Connection (the MySQL family's exit-time release) relies
  on (`RULINGS.md`).
- The dialect turns on UTF-8 for the session (`pg_enable_utf8`, `utf8mb4` on
  MariaDB, `sqlite_string_mode` strict Unicode) and sets the session time zone
  to the ORM's `time_zone` where the backend has one (section 7.3). PostgreSQL
  also sets `DateStyle` to `ISO, YMD`, the form its parser reads. SQLite also
  gets `PRAGMA foreign_keys = ON`, a connection setting SQLite needs before it
  enforces foreign keys (`RULINGS.md`). Where the dialect can set isolation
  levels, the same setup sets the session's isolation baseline when needed,
  unless the isolation is `'server'` (section 10.1). DBD::DuckDB neither decodes fetched UTF-8 nor
  accepts un-upgraded Latin-1 strings, so the DuckDB dialect decodes and
  upgrades in the fetch and bind paths.
- A forked child on the MySQL family must also detach its copy of the socket:
  DBD::MariaDB closes every handle it knows when any child exits, killing the
  parent's session.

### 4.4 Current namespace

The map describes one namespace, taken from the live connection:

- PostgreSQL and DuckDB: `current_schema()`.
- MySQL and MariaDB: `DATABASE()`. When it is NULL, croak: no database is
  selected, so pick one in the DSN.
- SQLite: `main`. Attached databases and `temp` are excluded.

### 4.5 Fork safety and reconnect

The Connection records the pid that opened its handle. When the ORM is used
from another pid, the inherited handle is set `InactiveDestroy` (the child
never closes the parent's session) and, if the ORM has a connector, a new
Connection replaces the old one: fresh lookup table, no transaction. With the
`dbh` form this croaks. A transaction object inherited by a child issues no
SQL. Rows the child inherited are not canon there (their hashes are not in the
new lookup table). When the backend cannot open a second connection to the
same data (DuckDB's exclusive file lock, or an in-memory SQLite database, as
the dialect's `supports_second_connection` reports), reconnect croaks with our
own message instead of failing inside the driver or silently opening an empty
database.

Replacing the whole Connection is why it is a separate object: handle, dialect
session, pid, transactions, and the lookup table reset together in one
assignment (`RULINGS.md`). The ORM keeps the map as it finished building it
(after section 5.3), which never changes after construction. Each Connection
holds a shallow copy: the table records are shared and read-only, but the
table hash is the Connection's own, so its temporary tables and views (section
10.9) never reach another Connection. A new Connection copies the ORM's
finished map, never the old Connection's, and gets the same settings.

Construction: the Connection is built from the new handle and the settings it
owns (`retain_cache`, `enforce_canon`, `time_zone`, `datetime_parsers`). It
prepares the handle and, when no map is given, takes a copy of the process's
cached scan of that database, or scans it (section 5.2). The ORM
then applies its map setup (section 5.3) to that map in place. A reconnect
builds the new Connection through the same path, passing the finished map and
the old Connection's settings, so there is one handle-preparation path. The
settings live only on the Connection.

Addendum (2026-12-03, `RULINGS.md`): `disconnect()` and `reconnect()` close the
current Connection (its pid becomes 0) and the ORM builds the next one through
the same `_connect_like` path, lazily after `disconnect()`. Closing rolls back
open transactions when the handle still works, marks every open Txn failed,
and takes them off the stack, so a held one's `commit()` croaks and its
`rollback()` does nothing. A `txn()` block whose transaction ended this way
croaks when it returns. With `ping_after`, `connection()` pings a handle
idle that long, outside a transaction and with no async query pending, and
replaces the Connection when the ping fails, through the same checks as
`disconnect()` (`new()` refuses `ping_after` with the `dbh` form). If a
statement fails, even inside a transaction, the ORM sets its last-use time to 0
(it wraps the handle's `HandleError`), so the next `connection()` outside a
transaction pings. The ORM never pings or reconnects on its own inside a
transaction. A rollback that fails, as on a lost connection, still takes the
transaction off the stack.

Addendum (2026-12-17, `RULINGS.md`): `init_session()` in the MySQL dialect
turns off DBD::MariaDB's `mariadb_auto_reconnect` on every handle. A session
that the driver opens on its own lacks the ORM's session setup and
multi-statements, so only the ORM may reconnect.

---

## 5. The map

### 5.1 Shape

One object over plain nested data: strings, hashes, and arrays only, plus a
field's `format` code reference (section 7.4). If anything blessed ever needs
to go in, flag it first. Each table's record sits behind a
`DBIx::QuickORM::Map::Table`, a blessed closure returning it (RULINGS
2026-12-01): `$map->table($name)` gives the object, `table_ref($name)` the
record, `tables` the objects by name, and `dump` the records by name. Every
row keeps its table's object (`qorm_table_record`), so it reads its own
table's fields without the ORM, and a dropped or reused temporary table does
not change them. A closure keeps a dumped row or map short. The record gains
its table's `name`. Code references cannot be dumped, so a map written
out as data (a `PLAN.md` TODO item) leaves them out, and loading it reattaches them from
the ORM's arguments (`types`, `type_options`).

```perl
{
    users => {
        fields => {
            id    => {affinity => 'binary', db_type => 'binary(16)', type => 'binary', size => 16,
                      orm_type => 'DBIx::QuickORM::Type::UUID'},
            name  => {affinity => 'string', db_type => 'varchar(255)', type => 'varchar', size => 255},
            prefs => {affinity => 'string', db_type => 'jsonb', type => 'jsonb',
                      orm_type => 'DBIx::QuickORM::Type::JSON'},
        },
        pk             => ['id'],             # undef when the table has none
        unique         => [['email']],        # each sorted, the pk is not repeated
        fk             => {orgs => [{org_id => 'id'}]},   # several links may name one table
        default_fields => ['id', 'name'],     # absent = all fields
        row_class      => 'My::User',         # absent = ORM default, undef = hashrefs
    },
}
```

- A view's record has `view => 1`, and a PostgreSQL materialized view's
  also `materialized => 1`. A temporary table's or view's has `temp => 1`
  and lives only in a Connection's copy (section 10.9).
- `triggers => 1` marks a table with an enabled trigger. The key is absent on
  other tables. Only the SQL Server scan sets it. That dialect's
  `supports_returning_*()` read it, since `OUTPUT` without `INTO` fails on
  such a table, and so do its `write_count_sql()` and `write_count()`.
- The scan also puts the field's own `table` and `name` in each field
  record (left out above), so type croaks can name the field. A computed
  column's record (section 10.8) takes the column's name, and the source's
  table when it has one, not those of the field it took facts from.
- `db_type` is the full declared form as the database reports it (PostgreSQL
  `format_type()`, MySQL-family `COLUMN_TYPE`, SQLite as declared, DuckDB
  `data_type`). `type` is the base name, lowercased, with size, unsigned, and
  array markers stripped, and `size` is the declared length or precision. More
  facts are added only when a built-in type or a feature needs them.
- `db_fills` (1, or absent) marks a column the database fills when an insert
  leaves it out: a default (domain defaults too), identity, serial,
  auto-increment, the SQLite rowid alias, a DuckDB sequence default, or a
  generated column. `db_fills_after_insert` (1, or absent) marks one filled
  after the insert, too late for `RETURNING` (a SQLite trigger-numbered
  identity). `db_refuses_value` (1, or absent) marks one that rejects
  an explicit value: PostgreSQL `GENERATED ALWAYS AS IDENTITY` and generated
  columns (DuckDB cannot report these, and allows no key on one). Key
  generation reads both (section 8.2). No default expression is stored. A
  hand-written map without them reads as "the database does not fill":
  `generate => 'prefer_db'` then generates, and the `prefer_orm` croak
  cannot fire.
- Column order is not kept.
- Names are kept exactly as the database reports them. Lookups are exact and
  case-sensitive. Every name check tests definedness and length, never truth,
  so a table or field named `0` works.
- A foreign key may name a table outside the map (another schema). Following
  it croaks.

### 5.2 Scanning

Each dialect scans its own catalog (`$dialect->scan($dbh)`) and returns plain
map data. The base `Dialect` holds shared row-grouping helpers, and `Map`
holds no database knowledge.

The Connection keeps each process's first scan of a database, keyed by the
dialect's `scan_cache_key`, and later Connections built without a map start
from a clone of it. The default key is the driver, DSN, user name, and
namespace. PostgreSQL adds the resolved host, port, database, and user, the
server address, the current user, the search path, and
`quote_all_identifiers`, and skips the cache for a session with temporary
tables. MySQL and MariaDB add
the server, the resolved account, the active roles, and on MySQL 8.0.30+ the
invisible primary key setting. SQLite
uses the file's path, DuckDB its path and namespace. `rescan => 1` on `new` scans again and refreshes the entry.
In-memory SQLite and DuckDB databases have no key, so they are never cached.
The cache holds the raw scan only: each ORM applies its own arguments to its
clone (section 5.3).

- Tables and views (PostgreSQL materialized views too). A view gets no
  primary key, foreign keys, or fill facts (a base table's default shows
  through it). Temporary objects are left out, and so are SQLite's identity
  helper tables (`<table>_<column>_seq_<h>` beside a
  `<table>_<column>_identity_<h>` trigger on `<table>`, with the same `<h>`),
  so a scan lists the tables an offline map does.
  System objects are excluded: `sqlite_*`, PostgreSQL `pg_catalog` and
  `information_schema`, MySQL-family system databases, DuckDB internal
  schemas.
- Each kind of metadata (tables, columns, primary keys, unique keys, foreign
  keys) is one query per namespace, grouped in Perl, never one query per
  table. Slurp each result before the next query.
- A dialect's `fields_sql` returns
  `(table, field, db_type, base_db_type, db_fills, db_refuses_value)` rows,
  the last two 1 or NULL, and `field_facts` turns them into the field record.
  PostgreSQL reads `atthasdef`, the domain's `typdefault`, `attidentity` (10
  and later), and `attgenerated` (12 and later). The MySQL family reads
  `EXTRA` for auto-increment, `GENERATION_EXPRESSION`, and `COLUMN_DEFAULT`
  (MariaDB reports a nullable column's missing default as the text `NULL`).
  SQLite reads `dflt_value`, generated `hidden` values, the rowid alias (a
  key column of a table with no `pk` origin index), and the
  `<table>_<column>_identity_<h>` trigger that numbers an identity column other
  than the rowid alias, returned in a seventh column as
  `db_fills_after_insert`. DuckDB reads `column_default`.
- SQLite columns come from `pragma_table_xinfo` (`pragma_table_info` omits
  generated columns). Unique keys come from `pragma_index_list` and
  `pragma_index_info`, and foreign keys from `pragma_foreign_key_list`.
- PostgreSQL unique keys come from `pg_index` (`indisunique`), and
  MySQL-family ones from `information_schema.STATISTICS` (`NON_UNIQUE = 0`).
- DuckDB columns, keys, and constraints come from `duckdb_columns()` and
  `duckdb_constraints()`, scoped to `current_schema()`. Lateral pragma joins
  do not parse on DuckDB. Unique indexes come from `duckdb_indexes()`: its
  `expressions` column is a string, matched by one regex for a plain list of
  bare or simply quoted names. Anything else is skipped.
- Partial and expression unique indexes are excluded: they do not make the
  columns unique across all rows.
- The old3 tree has foreign-key and unique-key scan queries for every backend,
  and the first MVP has the rest (both in the archive).

### 5.3 Building the ORM's map

After the scan, or after deep-cloning a map passed as `db_map`, the ORM
applies, in order:

1. **Autotyping** (section 7.2): always on a fresh scan. On a passed map it
   runs only when `autotype` or `append_autotype` is given, and then the
   clone's `orm_type` entries are cleared first.
2. **`types`** overrides. `undef` removes a type. The hashref form
   `{class => ..., format => sub {...}, generate => $mode}` (no other keys)
   also sets the field's hints, `format` and `generate`. Without `class` the
   field keeps its type. Then `type_options` gives its hints to every field of
   that type without its own. Each type it names is loaded, and one that
   cannot be croaks. A field left with a hint but no type croaks. `generate`
   is `none`, `prefer_db`, or `prefer_orm`, and absent means `prefer_db`
   (section 8.2). A primary key field with `prefer_orm`, whose type can
   generate, on a column with `db_refuses_value` croaks once the map is built
   (with the key-type check), naming `generate => 'prefer_db'`.
3. **`fks`**: virtual foreign keys added to `fk`. One identical to a scanned
   key is ignored, and one that conflicts croaks.
   Then **`pks`**: a declared primary key (`pks => {name => [...]}`, the
   DSL's `pk`), for a view, or a table the database reports none for (the
   ORM trusts it to be unique). Naming a table that has one, or a missing
   field, croaks. The lookup
   table clears by table name, so a write to a view's base table does not
   clear rows read through the view: a known, documented stale-cache case
   (`RULINGS.md`).
4. **`omit` / `default_fields`**, normalized into `default_fields`: `omit`
   becomes all fields minus the omitted ones, and `default_fields` gets the
   primary key fields added. The list is deduplicated and sorted. Croaks: both
   given for one table, a primary key field in `omit`, or nothing left. A
   table with neither selects every mapped field by name. Then
   **`auto_omit`**, on each table neither names that has a primary key and no
   `default_fields` from a given map: its fields whose `orm_type` is (or
   inherits from) a named ORM type, or whose base `type` is a named database
   type, are left out, except primary, unique, and foreign key fields. Nothing
   is left out by default (`RULINGS.md`, "auto_omit replaces leaving JSON out
   by default").
5. **`row_classes`** into each table's `row_class`.
6. **`row_namespace`** for each table still without a `row_class`: the class
   is the namespace plus the table name with each `_`-separated part
   upper-cased first and joined (`user_posts` gives
   `${namespace}::UserPosts`). Explicit `row_classes`, a map's own
   `row_class`, and a class already loaded win. A class whose file is missing
   leaves the table the default row class, but a file that fails to compile
   croaks. `load_class` tells the two apart.
   `row_class_name => sub { my ($table) = @_; ... }` replaces the derivation:
   it returns the part after the namespace, and undef leaves the table the
   default row class quietly. One derivation serves both, and one check: a
   part that is not `/^[A-Za-z_]\w*\z/` (from the default rule or the
   callback) warns, naming the table and the part, and leaves the table the
   default row class.

A table or field named in any of these that is not in the map croaks.
Arguments replace a passed map's entry for the tables they name. Other tables
keep what the map had.

---

## 6. Row lookup table and canon

The Connection talks to its lookup table through
`DBIx::QuickORM::Role::LookupTable`, and builds it from the class the ORM's
`lookup` argument names (type-style: a bare name gets the
`DBIx::QuickORM::LookupTable::` prefix, `+` marks a full class, the class is
loaded when needed and must compose the role). The default, `Identity`, is
what this section describes. The role is the contract: the transaction events
the Connection sends once the database has changed (`begin_root`,
`push_level`, `commit_level`, `rollback_level`, `clear_txn_levels`: a begin
before `txns` lists the new transaction, a commit or rollback after it left
`txns`, and `clear_txn_levels` when an outcome is unknown), the reads and
writes (`ingest`, `ingest_many`, `store`, `update_entry`, `lookup`, `gone`,
`forget`, `clear`, `remove_table`), `is_canon`, `canon_status`, and `caches`, which is
false for a lookup table that finds no rows by key: its `lookup` and
`lookup_value` always give undef, so `cache` options miss, and `retain_cache`
croaks. Whether a transaction is open is
the Connection's to say (`txns`), never the lookup table's. The lookup table
holds the connection weakly, since the Connection holds it, and cannot be
used once the connection is gone. The base class `DBIx::QuickORM::LookupTable`
takes the connection, weakens it, and takes `db_map`, `retain`, `debug`, and
`row_states` from it. Role defaults are installed even over a parent's method,
so an implementation composes the role in its root class only.

`Scoped` caches nothing (`caches` is false) and guards only the transaction
boundary. Row data read or written inside a transaction is marked stored with
the RowState level token (section 6.7). A rolled-back token reads as
`rolled_back` through the row state. Row data with no token, or with a live
token that a root commit marked outside, counts as outside data. Outside a
transaction it is canon. Inside one its status is `txn`. Scoped keeps only the
transaction depth. Outside rows are never marked, so outside a transaction a
read costs only returning the row. Its documented risks (`RULINGS.md`): no
check at all outside a transaction (stale copies, rows inherited across a
fork, raw hashes from another connection), and row data from before a
transaction is canon again after it, even after a commit that changed the row.

`Unchecked` caches nothing and checks nothing: every method of the role does
nothing, `is_canon` is true, and `canon_status` is undef. Row state still
applies, through the Connection and the row methods.

Identity's merge policy is one hook, `merge_or_replace($table, $canon,
$data)`, returning `merge` or `replace` (section 6.4), and its mechanics stay
private. A merge only adds fields the held hash lacks, so a row's inflated
values stay true to the hash they were built from whatever a subclass
decides: a merge despite a difference keeps the stale value, the subclass's
risk.

### 6.1 What canon means

The lookup table maps each table and primary key to the ORM's canonical copy
of that row: the *canon* row data. A row hash is canon when it
**is** (same reference) the hash a lookup finds for its key (section 6.2).
Single-field primary keys use the raw value as the key. Compound keys use a
length-prefixed join of the stringified values in primary-key order. All key
values are stringified, so `1` and `"1"` match.

`$orm->is_canon($table, $row_or_data)`: true when it matches, false when it
does not or when no entry exists, croaks when the primary key cannot be
determined. Given a row object, the ORM uses `->row_data`.

### 6.2 Levels

The lookup table is a stack of levels, and `$stack[-1]` is the top.

- **Outside a transaction:** one level.
- **Root transaction begin:** pushes a new empty level above the outside
  level. Canon is decided by the transaction's levels only, so nothing fetched
  before the transaction is canon inside it (a firm boundary). Such rows are
  refreshed before use. The outside level is kept as a cache.
- **Reads inside a transaction** walk from the top level down to the root
  transaction level, never the outside level, and stop at the first level
  that holds the key or marks it cleared. **Writes** (a store, or an ingest
  that replaces the hash) go to the top level only.
- **Touching a key inside a transaction** (a store, a write, a delete, or an
  ingest that replaces the hash, at any level above the outside one) removes
  that key from the outside level. A bulk update or delete removes that
  table's entries from the outside level too, and `clear_cache` removes what
  it clears (section 6.5).
- **Verified reuse:** when a read inside a transaction ingests a key the
  transaction does not hold yet, and the outside level holds that key with no
  difference on the fields both contain and no field the read lacks, the
  outside hash is reused (and newly
  fetched fields added to it in place) instead of a new hash. That data has
  just been verified inside the transaction, so a pre-transaction row object
  holding that hash is canon again. Nothing is removed from the outside level.
- **Savepoint:** pushes an empty level. The parent's canon rows stay canon in
  it through the walk. Nothing is copied, so a savepoint costs the same
  however many rows are held.
- **Clearing inside a transaction:** a clear or forget removes from the top
  level and leaves a mark there, for the key, the table, or everything, which
  hides the same entries in the levels below. The root transaction level keeps
  marks too.
- **Commit of a savepoint:** applies its marks to the parent (carrying them
  up when the parent is a savepoint too), then copies its entries into the
  parent. The cost follows the keys the savepoint touched. No promotion: a
  parent's entry read inside the savepoint stays in the parent.
- **Rollback of a savepoint:** `pop`, dropping its entries and marks. Rows
  that only that level held stop being canon. Fields an ingest added in place
  to a parent's hash stay (section 6.4).
- **Root commit:** the transaction level's marks are applied to the outside
  level, clearing what they name, then its entries are merged into it,
  replacing what it held for those keys, and the level is popped. The merged
  entries are weakened unless `retain_cache`.
  **Root rollback:** pop the transaction level and its marks. Untouched
  outside entries are still valid and stay. Touched keys were already removed.

### 6.3 Weak and strong

- Outside a transaction, entries are held weakly by default. With
  `retain_cache => 1` they stay strong until cleared.
- Inside a transaction, entries are always strong. The root commit weakens the
  entries it merges into the outside level unless `retain_cache` is set.
- A freed weak slot reads as a miss and is deleted when met. No fieldhash
  guard (`RULINGS.md`). The row-state fieldhash (section 6.7) is separate.

### 6.4 Ingest: data arriving from the database

A row hash records what was fetched: a missing key means "not fetched", a key
holding `undef` means NULL. Every table query selects the primary key fields,
whatever else it asks for, so every ingested row can be keyed.

- **Reads** (fetch, refresh, query results) compare the new data with the
  canon hash on the fields both contain:
  - no difference, and the read holds every field the canon hash holds: keep
    the canon hash and add any newly fetched fields to it in place.
  - any difference, or a field the canon hash holds that the read lacks:
    replace it with a new hash holding only the newly fetched fields (the
    primary key is always among them), so every holder of the old hash stops
    being canon and knows to drop caches built on it. A read that lacks a
    field cannot vouch for it, so it never leaves a held value marked canon
    unverified (`RULINGS.md`, "A read lacking fields the canon hash holds
    replaces it"). The holders keep their fields, and refresh before writing.
- **Writes** through the ORM always replace the canon hash, with no "did
  anything change" check.
- Fields added in place inside a savepoint stay visible to the parent after
  that savepoint rolls back. That is harmless because nothing changes data
  behind the ORM inside a transaction (section 1). Documented.
- Rows without a usable primary key (query sources, tables without a primary
  key) bypass the lookup table.

### 6.5 Clearing

```perl
$orm->clear_cache;                    # everything
$orm->clear_cache($table);            # one table
$orm->clear_cache($table => $pk);     # one row: any primary-key form
```

Every user-facing primary-key argument (`clear_cache`, and `find` and
`refresh_row` on the ORM or a table handle) takes one of four forms: a hashref
of the key fields (extra fields allowed, so row data works), a row object (its
row data), an arrayref of the values in the primary key's declared order (not
the column order), or a single value for a single-field key. One private
Connection method turns any of them into the raw key-field hash: `Map`'s
`normalize_pk` judges the form (it croaks on an unblessed reference that is
not a hash or array, no primary key, a single value for a compound key, an
arrayref of the wrong length, or a missing or undef key value, while any other
object is a value), then each value is deflated through its field's type, so a
`DateTime` or a value marker works (`RULINGS.md`). The one shortcut: `find`
and `refresh_row` with no options and one defined plain value, on a table whose
key is a single field with no type, use that value as the lookup key directly,
since that is what this path would produce.

The lookup table takes only that key-field hash (row data works). Converting
key forms is the callers' job. It builds the key string the same way
everywhere: an untyped key field contributes its value as it is, a typed one
its type's `canonical_key_value` (section 7.1), so database text, an inflated
value, and other forms of one value (a UUID in upper case or as bytes, a
timestamp in any offset) file and find the same entry. The map records each table's key field
types once, as `pk_types`, so untyped keys pay nothing. It croaks on a table
with no primary key, a missing or undef key field, and a reference in an
untyped key field.

Inside a transaction it clears the top level and the outside level, and leaves
a mark in the top level (section 6.2). A savepoint rollback restores the
enclosing transaction level's entries, and a root commit keeps whatever that
level then holds (a row the transaction had re-read comes back that way).
Otherwise a root commit does not bring the cleared entries back, and a root
rollback never restores them. Those rows are read from the database again when
next looked up.

### 6.6 Enforcing canon

Writing CRUD operations take `enforce_canon`: true throws when the given row
data is not canon. Undef or absent picks the default: inside a transaction 1,
outside the ORM's `enforce_canon` setting (default 1). Passing 0 inside a
transaction bypasses the check. It is allowed but not recommended.

The croak names why the data is not canon, from `canon_status` (section 6.8),
and the call behind it when known.

### 6.7 Row state

Whether a row is stored lives beside its row data, never in it: one
fieldhash in `DBIx::QuickORM::RowState`, keyed by the row data hash, shared by
every connection and read through class methods (`state`, `mark_vivified`,
`copy`). Each key is present
only when it applies (`RULINGS.md`):

- `deleted`: set by a row `delete`, a `delete_row`, and a refresh or find
  that finds nothing in the database. A handle's bulk delete marks nothing
  unless given `mark_deleted` (section 10.2): otherwise rows already held
  keep `is_in_db` true until refreshed. A modified copy of a deleted hash
  holds the hash it follows instead of 1, and follows that hash's whole
  state, so unmarking that hash unmarks the copy.
- `vivified`: built by `$orm->vivify`, never read from the database.
- `stored` and `inserted`: the level token of the transaction or savepoint
  that last stored the hash (a read or a write) and of the one that inserted
  it. A level token is the RowState level record itself. A rollback turns it
  into `{dead => 1}`, a savepoint commit into `{into => $parent}`, and a root
  commit into `{outside => 1}`. `rolled_back($data)` follows each token to its
  end and returns `'inserted'` or `'stored'` for a dead one. A rollback walks
  only the hashes `_defer_stored` recorded (below). A new mark
  (`mark_stored`, `mark_inserted`, or `carry_inserted`) replaces the hash's
  token, with two exceptions. A dead token is never replaced, so a
  rolled-back hash stored again stays `rolled_back`. `carry_inserted` copies
  no token that a root commit made outside, so it never replaces the new
  hash's own token with one. `rolled_back()` drops a token that resolves
  outside. `state` reports either as `rolled_back`. Writes croak on either.
  Fetches and `insert` croak on `'inserted'`, which `is_in_db` reports as
  not in the database. `refresh` repairs `'stored'` by handing the row a new
  hash. A refresh that finds the row gone marks the hash deleted and repairs
  nothing (`RULINGS.md`, "2026-12-12 — row data from a rolled-back
  transaction never writes", item 7). `insert`, `modify`, every write, and
  every read that needs the database then croak, and `_blocked_reason()`
  says to build a new row, not to refresh. `insert_refused()` refuses any
  `rolled_back` hash, into any table, on the ORM's `insert()`,
  `insert_many()` and `find_or_insert()`, and on the Connection's
  `insert()` and `insert_many()` (`RULINGS.md`, item 8 of the same entry).
  Its message is the row's: advice to refresh, or to build a new row for an
  inserted or gone hash. Only a hash with row state pays more than one
  lookup, and a copy of it has none, so a copy inserts. A raw SQL delete
  marks nothing. A bulk `delete(mark_deleted => 1)` marks only the hashes
  the lookup table holds, and the lookup table no longer holds a
  rolled-back hash. So neither marks the hash gone. Until a refresh finds
  it gone, every insert path refuses it with advice to refresh. After that,
  the message says to build a new row. No path writes it.
- `key_lost`: an insert or update set the primary key with `sql()` and the
  database could not return the key (section 8.2). Holds the frame of the user's
  call, taken from the Debug object's `caller` slot with `debug` on, or 1
  without it.

Nothing else is kept there: the lookup key string is built each time it is
needed (`RULINGS.md`). Why and by which call a hash stopped being canon, or
was marked deleted, are `debug` notes the Debug object keeps (section 6.8).

Row state follows the transaction. Each Connection holds a RowState instance
(`row_states`) whose levels its transaction code pushes and pops directly,
beside the lookup table's, so this works the same under any lookup table. Each
level records the hashes it marked deleted (a list) and the old hashes it
marked `key_lost` (a list), and is the token above. `mark_inserted(@hashes)`
records inserts. `insert`, and `insert_many` outside void context and without
`count`, call it. A lookup table records what it hands out inside a
transaction. Identity calls `_defer_stored($hash)` from `_store()`, and when a
read merges into an entry. That entry then moves to the top level and out of
the levels below, so a rollback leaves no level that holds a dead hash.
`_defer_stored()` puts a weak reference in the level's stored set, keyed by the
hash's address, and sets no token, so a transaction walks the hashes only when
it rolls back (`RULINGS.md`, "2026-12-12 — stored marks wait for a
rollback"). A live hash stored again adds nothing, and a freed hash leaves an
undef value that a new hash at that address replaces. The level drops the undef
values each time its key count has doubled since the last drop, so memory
follows the distinct rows stored, not the stores. `rollback_level()` and
`clear_levels()` walk the set and give each live hash the dead token. A
savepoint commit merges its set into the parent's by the same rule, or moves it
when the parent has none, and a root commit drops it. `copy` records
`stored_via` on a copy of a hash with no stored token that is not vivified. It
names the hash first copied, never a copy, so `rolled_back` follows one hop.
That link outlasts the transaction, so a copy made outside one still follows a
later rollback of its original. The owner accepted this limit (`RULINGS.md`,
"2026-12-12 — stored marks wait for a rollback", item 5). Scoped calls
`mark_stored(@hashes)` from every read and write, since its `canon_status`
reads the token mid-transaction. Unchecked never calls it, so under it only
inserts become `rolled_back` (`RULINGS.md`, "2026-12-12 — row data from a
rolled-back transaction never writes", item 6). Outside a transaction neither
records anything. A write or refresh that gives an inserted row new row data
(`update_row`, so `cas_update`, and `refresh_row` given a row) calls
`carry_inserted($old, $new)`, which gives the new hash the old one's `inserted`
token unless that token resolves outside. The Connection marks and carries the
row data it is given. The lookup table marks the hashes only it holds (below,
and an entry an ingest or an update replaces) through the same instance. A
rollback of a level unmarks its deletes and its `key_lost` marks, then kills
its token. `clear_levels` kills every open level's token and gives each level a
fresh one. A row inserted and then deleted in a rolled-back level ends up
`rolled_back`. Every write refusal reads one predicate, `RowState->blocked`
(`key_lost` or `rolled_back`), whatever `enforce_canon` says. A savepoint
commit carries its records to its parent, and a root commit drops them. Inside
a transaction, a delete or a row found gone also marks the hash the outside
level holds for that key, recorded in the current level. A row's `is_in_db` and
`was_deleted` read the state, so rows gain no attribute and `fast_bless` is
unaffected. `is_canon` is false for a row not in the database. `update`,
`cas_update`, `delete`, and `refresh` croak on such a row, and `insert` and
`modify` croak on a stored one.

### 6.8 Who made a hash stop being canon

`$orm->canon_status($table, $row_or_data)` is the primitive (the Connection
and `LookupTable` do the work), and `$row->canon_status` calls it. It returns
undef for canon data, otherwise `{cause => ...}` with `by` or `last_clear`
when known (`RULINGS.md`). Recording the call is opt-in: the ORM's
`debug => 1` builds one `DBIx::QuickORM::Debug`, held by the ORM (so a call
checks it without reaching the Connection), the Connection, and the lookup
table, and passed to the new Connection on a reconnect. Without it
`$orm->debug` is undef, the module is never loaded, no slot is set, and no
note is written. The Debug object refers to nothing, so anything may hold it
strongly. It holds the `caller` slot, the notes (its own fieldhash, keyed by
row hash), and the last-clear records.

- The Debug object's `caller` slot is a documented contract. The public APIs
  which may write or replace canon row data set it, and modules of the
  distribution set it directly, as a frame of package, file, line, and the
  call: `local $debug->{caller} = [(caller(0))[0 .. 3]] if $debug &&
  !$debug->{caller}`, with `$debug = $orm->debug`. A call made while
  the slot is set builds no frame and sets nothing, so a row method that calls
  an ORM method sets it once.
  The outermost such call wins, as with `Test2::API::Context`, and it clears
  when that call returns. No call stack is walked. The entry points are the
  ORM's CRUD operations, `clear_cache`, and `txn`, the handle's CRUD
  operations and bulk `update` and `delete`, `Txn` `commit` and `rollback`,
  and the row's writes, `refresh`, and `insert`. Where the work happens
  further down, the public call's `caller(0)` frame is passed down and set
  only there, so a read of rows already collected pays nothing: a handle's
  first read (which sends the query), a pending query's collection (through a
  handle reader, whose frame rides in the query hash, or an iterator),
  `follow_fk`, `insert_fk`, `insert_many_fk`, and `find_or_insert` (whose
  error frame it is too), and a row's fetch of missing fields, unless it came
  through another reader of the row role (`field` through `inflated_field`),
  when no call is recorded. Building row objects from rows already read runs
  outside the reader's frame, so a public call a row class's `init` makes is
  recorded as itself, unless an enclosing call (a `txn`, say) already set the
  slot.
- A note is written only with `debug`, and only when a hash stops being
  canon, never on an ordinary ingest (a fieldhash write costs about a quarter
  of a cached fetch's time per row). Without `debug`, `store` and a keyed
  `clear` look up no entry just to note it. The Debug object notes the old
  hash as `decanon => [$cause, $frame]`: `replaced`
  where `_store` replaces an entry (an ingest of changed data or of fewer
  fields, a write, a primary key change, an outside entry a transaction drops),
  `cache_cleared` for a key cleared on its own (the hash canon for it at any
  level, since the clear hides the levels below). `update_row` hands the
  lookup table's `update_entry` the old key, the old data, and the new data:
  it carries an inserted mark and stores the new data over the entry, working
  out each key once. Only a changed key first clears the old key (noting
  `replaced`), and only `debug` looks up the entry being replaced.
- Clearing a whole table or everything records the call once (per table, or
  for everything, which resets the per-table records), reported as
  `last_clear`. A reconnect records a clear of everything, since the new
  lookup table holds nothing. A rollback records nothing.
- `canon_status` checks in order: `deleted` (with the marking call),
  `not_in_db`, canon (undef), `txn` (the hash is the outside entry while a
  transaction is open), the note, then, without `debug`, `replaced` when
  another hash holds the key (it cannot tell a copy that was never canon),
  then `not_cached`.
- Nothing is removed when a hash becomes canon again (a savepoint rollback),
  so a note can predate a later whole-table clear.

---

## 7. Types

### 7.1 Interface

Types are stateless classes named by string. The map stores class names, never
objects.

- `inflate($raw, $field, $conn)` and `deflate($value, $field, $conn)`.
  `$field` is the map's field record. The Connection gives the dialect and the
  time zone. Rows reach it through `$row->orm->connection`.
- `is_inflated($value)`: true, false, or undef when it cannot tell (the
  default).
- The determination check: the declared base types it claims, plus an
  optional `matches($field_name, $field, $dialect)` for name patterns such as
  `_uuid`, `uuid_`, `_uuid_`, `_json`. Checks use affinity too, so
  `uuid_count int` is not a UUID.
- `inflated_is_immutable_for_cache`: true when nothing can change an inflated
  value, so rows hand out the one cached value, and false (the role default)
  when rows hand out a copy. UUID and DateTime declare it true, and JSON keeps
  it false.
- `canonical_key_value($value, $field, $conn)`: the lookup table's key string
  for a primary key value in any form it arrives in (database text, an
  inflated value, a deflated one). Optional, but building the map croaks for a
  primary key field whose type lacks it, naming
  `types => {table => {field => undef}}` as the way to key it plainly. UUID
  gives lowercase hyphenated text. DateTime gives
  `YYYY-MM-DDTHH:MM:SS.nnnnnnnnnZ` (the UTC instant) for a timestamp with time
  zone, the same without `Z` (its wall clock, floating, as stored) for one
  without, and `YYYY-MM-DD` for a date. JSON has none: a JSON key must be made
  plain.
- `generate_key_value($field, $conn)`: optional. It returns a new inflated
  value for a primary key field an insert left out. UUID gives a version 7
  UUID string (`UUID::uuid7()`). A binary column gets it through `deflate`. No
  other built-in type has one.
- `inflate_is_identity(\%field)`: optional, false by default, and true when
  `inflate` returns its input unchanged for that field (UUID on a non-binary
  column). The map build records it as the field record's `passthrough`, and
  rows hand out such a field's raw value without inflating or caching it.
- `clone_inflated($value)`: called on the type class with an inflated value
  (not necessarily an object) and returns a copy sharing nothing changeable.
  Role default: a plain value as it is, a reference through
  `Storable::dclone`, croaking when that cannot copy it.
- `validate_raw($raw, field => \%field, connection => $conn)`: optional. True
  when `$raw` is in the field's database form. The ORM calls it only on what
  an object's `qorm_deflate()` returned (section 7.4). UUID wants 16 bytes for
  binary affinity, otherwise the text `deflate` writes (`text_form()`, then
  the `format` hint). JSON wants valid JSON text, DateTime text the dialect's
  parser reads as the field's kind, and Boolean 1 or 0.
- `inflate_on_each_read`: false by default. True when inflating the raw value
  again is cheaper than copying an inflated one: rows then inflate on every
  read and cache nothing for the field. JSON is true (decoding beats
  deep-copying the decoded data at every size measured, 23 bytes to 6 KB).
- `TO_JSON($field, $conn, $raw)`: converts a non-NULL raw value (as read, or
  deflated and not yet written) for `TO_JSON` on a row. The raw value comes
  last, and `TO_JSON` on every type converts its last argument, so
  `$obj->TO_JSON` on a blessed value works too. The context comes first
  because the raw text alone can be ambiguous: MySQL and MariaDB `TIMESTAMP`
  and `DATETIME` read back alike, and the zone is the connection's
  `time_zone`. The role default returns the last argument unchanged. UUID
  returns the lowercase string for 16 binary bytes and anything else
  unchanged, Boolean returns `JSON::PP` true or false, and JSON returns its
  decoded data (a reference is returned unchanged). DateTime returns ISO 8601
  text: `YYYY-MM-DD` for a date, the UTC instant ending in `Z` for a value
  with a zone (on every database), and the wall clock with no suffix for a
  floating value. Fractional seconds appear only when they are non-zero. The
  last argument may be text, a lazy value, or a DateTime, and all three go
  through one formatter. Without the field and connection, the result is a
  best effort: text is read with `DateTime::Format::Pg` and
  `DateTime::Format::ISO8601` only, not `datetime_parsers`. Text of the form
  `YYYY-MM-DD` is a date, and other text has a zone only if it carries an
  offset. If text does not parse, it is returned unchanged with no croak. The
  lazy value has its own `TO_JSON`, which calls `TO_JSON` on the type with
  itself, so JSON encoders accept it. `TO_JSON` on a row calls `TO_JSON` on
  the type of every non-NULL typed field, so a class outside the role must
  provide it. Apps change the JSON form of a type by subclassing it.

The custom-type contract (`RULINGS.md`): inflate to immutable values, or to
objects that hand out copies to change (like a Handle or a lazy DateTime), and
declare the fact true. Otherwise, declare `inflate_on_each_read` true when
inflating again is the cheaper copy, or leave both false and provide
`clone_inflated` when `dclone` is unsuitable. With the fact false every field
read gets its own copy, by inflating or by cloning, so large values may prefer
`raw_field` or an immutable type. Rows call `inflated_is_immutable_for_cache`
for every typed field, `inflate_on_each_read` (when the class has it) only
when that is false, and `clone_inflated` only when both are false, so a type
class that does not consume the role must provide the first, and the last
unless the first is true or it provides a true `inflate_on_each_read`.

A type is named the same way everywhere (`types`, `autotype`,
`append_autotype`, the DSL): a bare name gets the `DBIx::QuickORM::Type::`
prefix, and a leading `+` marks a fully qualified class. The map stores the
resolved full name. The ORM's public `require_type($type, $context)` resolves
and loads one. `$context` only names the asker in its error.

### 7.2 Choosing types

Type determination runs once, when the map is built (section 5.3), and its
result is stored as `orm_type`, so rows never repeat it and constructor
overrides work on the stored result. `autotype` lists the classes asked, in
order, and the first match wins. Default: `[UUID, JSON, DateTime]`. `undef` or
`[]` turns autotyping off. `append_autotype` adds to whatever `autotype`
resolved to. Each listed class is loaded at construction and must have the
determination check. Autotyping skips every field whose `db_type` ends in `[]`
or `[N]` (PostgreSQL arrays, DuckDB lists and fixed-size arrays): an element
type's class would mishandle the whole array. `types` can still give such a
field a type.

### 7.3 Built-in types

- **JSON:** a reference is inflated, and a plain scalar is taken as already
  encoded.
- **UUID:** chooses 16-byte storage for `binary` affinity, text otherwise. 36-character text
  going to a binary column is inflated, so `is_inflated` is true for it. Text
  goes through `text_form()` in writes and query values, in the case the
  dialect's `uuid_case()` names: lower (RFC 9562's canonical form) by
  default, upper on SQL Server. Generated keys and text from 16 bytes use
  that case too, and text columns read as the server sends them
  (`RULINGS.md`, 2026-12-16). A subclass overrides `text_form()`, and a
  `format` hint applies after it (`RULINGS.md`, 2026-12-03).
- **DateTime:** auto-attaches to date, timestamp/datetime, and timestamp with
  time zone. `time` and `interval` stay raw (a MySQL `TIME` is a duration).
  Values inflate to `DBIx::QuickORM::Type::DateTime::Lazy` (`RULINGS.md`): a
  blessed closure over the build step and the field's kind (`date`,
  `timestamp`, `timestamptz`), which builds the DateTime once, on first need,
  and shows only a code reference in dumps. It has three methods and no
  others: `datetime` (a clone, free to change), `datetime_ref` (the DateTime
  itself, discouraged and for reads only, since every reader shares it), and
  `string`, ISO 8601 by kind, for display only and never sent to the database:
  `YYYY-MM-DDTHH:MM:SS+HH:MM` for a timestamp with time zone, no offset
  without one, `YYYY-MM-DD` for a date, fractional seconds only when non-zero,
  built from DateTime's own methods. Overloads: `""` is `string`, `bool` is
  always true (no parse), and `<=>` and `cmp` are one `_compare` through
  `DateTime->compare` (a lazy operand counts as its DateTime, and a
  non-DateTime one croaks as DateTime does), so `==`, `eq`, `<`, `sort`, and
  the rest derive. A value nobody can change is what lets the type declare
  `inflated_is_immutable_for_cache` true. The type recognises a lazy value by
  one `isa` check (`_unwrap`) and uses its `datetime_ref` in `is_inflated`,
  `deflate`, and `canonical_key_value`, never its string. Dates and timestamps
  without a zone are floating, as stored (`RULINGS.md`): inflate gives a
  floating DateTime holding the stored wall clock (floating unless the stored
  text carries an offset, such as SQLite text ending in `Z` that
  `DateTime::Format::ISO8601` reads, which keeps that zone), and deflate and
  the key write a DateTime's own wall clock, whatever its zone. Neither ever
  calls `set_time_zone`. Only a timestamp with time zone converts: a floating
  DateTime is taken to be in the ORM's `time_zone` (default `UTC`, also the
  session time zone), and offsets survive a round trip. A MySQL-family
  `TIMESTAMP` is a timestamp with time zone (`RULINGS.md`): the server stores
  the instant and reads and writes it in the session zone. The dialect says so
  in a third value from `datetime_format`, the base types that hold an
  instant, and since `DateTime::Format::MySQL` writes no offset, a value is
  converted to the session zone before it is formatted. `DATETIME` is the
  zoneless type there. No parsing of our own (`RULINGS.md`): PostgreSQL and
  DuckDB parse and format with `DateTime::Format::Pg`. MySQL and MariaDB use
  `DateTime::Format::MySQL`. SQLite parses with `DateTime::Format::Pg` and
  formats with DateTime's own methods, keeping a colon in offsets for SQLite's
  date functions. One parse chain serves inflation and keys: the dialect's
  parser, then `DateTime::Format::ISO8601`, then the ORM's `datetime_parsers`
  in order (a class or object with `parse_datetime`, or a code reference).
  They are checked at construction, where a class is loaded and one that
  cannot be croaks, and carried on the Connection. A parser fails by returning
  undef or dying. The first DateTime wins and anything else croaks. A failed
  attempt leaves the caller's `$@` alone. Text none reads croaks naming it,
  the field, and the ways out (`datetime_parsers`, or
  `types => {table => {field => undef}}`).

### 7.4 Who converts

The ORM deflates, and rows inflate (`RULINGS.md`).

- Writing CRUD operations deflate unless called with `raw => 1`, which says the
  caller (a row object, a person, a Process module) already deflated
  everything. Rows always pass `raw => 1`.
- Without `raw`, per field: a reference on a typed field is deflated, a
  reference on an untyped field throws, a scalar on a typed field is deflated
  when `is_inflated` is true, and anything else is sent as given. Value
  markers (section 10.5) override this per value.
- Applies to insert values, update `changes`, compare-and-swap values, and
  primary key values in lookups. A Handle's `where` is passed to its builder
  untouched.
- A blessed object with a `qorm_deflate` method deflates itself wherever a
  value is sent (inserts, updates, `where` values, `sql()` binds, query
  sources' binds), under `raw` too: the Connection's one deflate path calls
  `$obj->qorm_deflate(field => $field_or_undef, connection => $conn)` (`field`
  is undef for a bind tied to no field). On a typed field it wins over the
  type, and the type's `validate_raw()`, when it has one, checks the result:
  a false answer confesses, naming the class, the field, and its `db_type`. A
  `raw()` marker sends the object itself. `sql()` binds are otherwise sent as
  given (`RULINGS.md`, 2026-12-03).
- A plain scalar cannot always be classified (JSON `123`, a DateTime string).
  It is sent as given. Round-trip tests are the caller's safeguard.
  Documented.
- A PostgreSQL array bind is a reference on an untyped field: it needs
  `raw => 1` or a `raw()` marker.
- After a type deflates a value to plain text, a field with a `format`
  (section 5.3) sends `format->($text)` instead. Binary fields never do. This
  happens only in the Connection's one deflate path, so rows, CRUD operations,
  compare-and-swap values, and keys all get it. Canonical keys are unaffected.
  `format` must be a code reference.
- Key values go to the database as passed (deflated). Only the cache matches
  canonical values. On a text column, pass the stored form or give a `format`.
  The UUID type is the exception: its `text_form()` lowers text UUIDs.
- The ORM never inflates.

---

## 8. CRUD operations

The CRUD operations live on the Connection and work on hashrefs in and
out. The ORM's methods of the same names delegate to the current Connection
(the fork-safe public entry: a stored Connection is stale after a fork) and
wrap the returned data in the resolved row class. Each accepts a row object wherever row data is expected and uses
its `->row_data`. Each checks its arguments against a known-key list and
croaks on unknown ones.

Arguments follow the project rule: required ones positional, optional ones
named (`RULINGS.md`).

```perl
my $data  = $orm->insert($table, \%fields, %opts);    # read_back: section 8.2
my $rows  = $orm->insert_many($table, \@rows, %opts);    # arrayref, data => 1 for row data
my $count = $orm->insert_many($table, \@rows, count => 1);

my $new = $orm->update_row($table, $row_or_data, \%changes,
    enforce_canon => $bool,     # section 6.6
    cas           => \@fields,  # compare these fields' current values
    auto_cas      => $bool,     # cas on fields present in both row_data and changes
    raw           => $bool,
    data          => $bool,     # return row data, not a row
);    # undef when compare-and-swap matched no row

$orm->delete_row($table, $row_data, %opts);

my $data = $orm->refresh_row($table, $row_data, cache => 1, db => 1, fields => \@fields);

my $row = $orm->find($table, $pk, %opts);    # refresh_row on a key (section 10.2)

my $h = $orm->follow_fk($table, $row_data, $other_table, link => \%link);   # section 8.5, on the ORM only

my $new  = $orm->insert_fk($table, $row_data, $other_table, %opts, \%fields);    # section 8.5, on the ORM only
my $news = $orm->insert_many_fk($table, $row_data, $other_table, %opts, @fields);
```

The row-returning CRUD operations (`insert`, `insert_many`, `update_row`,
`refresh_row`) share one return rule, in the ORM layer
(`RULINGS.md`, "One return rule for the row primitives"):

- Void context: do the work, return nothing.
- Given a row object (`update_row`, `refresh_row`): return that same object
  after `$row->set_row_data($new)`, in void context too. Undef (nothing
  matched) returns undef and leaves the row alone.
- `data => 1`: return the row data (an arrayref of them for `insert_many`). A
  given row object still takes it.
- `row_class => $class_or_undef`: build this call's rows with that class, or
  return the row data for undef. `data` wins when both are given. A handle
  passes its own `row_class` this way, and internal helpers carry it as a
  named option, never a list of zero or one items (RULINGS.md, 2026-11-29).
- `insert_many` returns an arrayref, never a list (`count => 1` returns the
  number inserted instead).
- Otherwise: a new row object of the row class resolved for the table
  (section 11.1), or the row data when that class is undef.

`delete_row` returns a count. Handles' CRUD operations follow the same rule with
the handle's row class.

`$orm->find_or_insert($table => \%fields, by => \@fields)` is composed from
them. A table handle's `find_or_insert` passes its table and row class to the
same private implementation: a handle find by the `by` fields (default the
primary key), then, when nothing matches, the insert inside `txn` (a savepoint
when a transaction is open). Each `by` field must be in the fields, more than
one match croaks, and every field name is checked first, hit or miss. When the
insert fails it finds again and returns that row, or rethrows the insert's
error. That recovers the race outside a transaction and at the default
`read committed`. Inside one at a chosen REPEATABLE READ or SERIALIZABLE (or
the MySQL family's server default under `'server'`) the second find reads the
transaction's snapshot, so a row another session committed after it started
stays invisible and the error is rethrown. `raw` covers the `by` values too,
which must then be in database form exactly. DuckDB has no savepoints, so
inside an open transaction there the insert runs bare. It returns by the rule
above.

### 8.1 SQL

The CRUD operations build their own SQL (`INSERT INTO t (...) VALUES (...)`,
`UPDATE t SET ... WHERE ...`, `DELETE ...`, `RETURNING ...`), quoting
identifiers through the dialect, with every value a bind. They do not use the
SQL builder. One helper turns column-to-value pairs into a `WHERE` for both
primary keys and compare-and-swap: `undef` becomes `IS NULL`. Bind attributes
come from each field's affinity (PostgreSQL `bytea`, DuckDB blobs).

The single-row CRUD operations build their SQL text once per shape (table and
field set) on the Connection and run it through `prepare_cached`. SQL holding
an `sql()` or `binary()` marker and `insert_many` are prepared each time.
Handle reads (`one()`, `only()`, `all()`, iterators, `count()`) go through
`prepare_cached()` when their SQL is the same for any values. That holds when
the handle:

- has no `limit()` or `offset()` of its own (the limits that `one()` and
  `only()` add are fixed)
- has no `group_by`, no `having` and no computed fields
- does not read from a query source
- has a `where` that `WhereBuilder::Simple` accepts, or none

Other Handle SQL, and async, aside and forked reads, are prepared each time,
so values written into the SQL text do not fill the statement cache.
When a temporary table or view ends, the Connection also deletes DBI's cached
statements whose SQL names it (matching the name as a word, so a column with
the same name only causes an extra prepare). A new table under that name may change a column's type, and
PostgreSQL refuses a statement prepared against the old one ("cached plan must
not change result type"). The Connection does not notice DDL sent through the `dbh` directly.
Transaction-mode poolers (such as PgBouncer) need server-side prepares off
(`pg_server_prepare => 0`).

One query method, `$conn->select($source, $sql, \@binds, %opts)`, runs SQL
built elsewhere (the Handle) and returns the fetched rows, and the source's
`results` ingests them, a table's rows as one batch (`ingest_many`, which reads
a single untyped key and the entries directly outside a transaction). `$conn->bulk_write($source, $sql, \@binds, %opts)`
runs a Handle's bulk `UPDATE` or `DELETE`. `mark_deleted => 1` (and, without
`RETURNING` on `DELETE`, `keys => [$select_sql, \@binds]`) serves
`delete(mark_deleted => 1)` (section 10.2).

### 8.2 After a write

- Written rows come back through `RETURNING` the table's field list
  (`default_fields`, or every field) plus any field the statement wrote, and
  for an update any field the row held, where the backend supports it for
  that statement: SQLite, PostgreSQL, and DuckDB for all statements, MariaDB
  for INSERT and DELETE, and MySQL never. That is the same statement, so the
  new canon hash is a fresh row. `refresh` (a `refresh_row` with no `fields`)
  likewise reads the default fields plus those the row holds.
- Where `RETURNING` is missing but the dialect `supports_write_read_batch`
  (MySQL and Percona for INSERT and UPDATE, MariaDB for UPDATE), the same
  fields come back through one multi-statement batch (`RULINGS.md`,
  "2026-12-11 — MySQL-family writes read back through one multi-statement
  batch"): `BEGIN; <write>; SELECT <fields> ... FOR UPDATE; COMMIT` in
  autocommit, `<write>; SELECT ... FOR UPDATE` in a transaction or
  savepoint. The Connection's transaction API is not used for it. The
  batch's own `BEGIN` ... `COMMIT` states no level, so it runs at the
  session's level: the baseline set at connect (section 10.1), or the
  server's under `'server'`.
  `_batch_sql()` builds it inside the per-shape statement cache, keyed on
  the form, and `_run_batch()` runs it with the dialect's
  `batch_prepare_attrs` (server-side prepare off) and walks the results by
  position. After an error once the batch is sent, it reads and discards the
  results left on the handle, sends `ROLLBACK` in the autocommit form, and
  rethrows the original error. A server error stops the batch before its
  `COMMIT`, so the `ROLLBACK` undoes the write. An error raised after the
  server ran the whole batch (a check of the row read, a `die` from a signal
  handler or DBI callback while reading) comes after the `COMMIT`, so the
  write stays committed, as with `RETURNING` on every database. Inflation is
  lazy, so it never raises such an error while the row is read. Inside a transaction the
  error marks that level failed, as any failed statement does.
  - An insert selects by the key given, or by `LAST_INSERT_ID()` for a single
    key it did not give. The key the write generated must match the row read,
    since `LAST_INSERT_ID()` keeps an earlier key when the insert generated
    none. `LAST_INSERT_ID()` ignores a key that `sql()` sets explicitly, so an
    insert with a `sql()` key sends no batch: it reads `last_insert_id`, which
    is the key written for an `AUTO_INCREMENT` field, and reads the row by it
    in a second statement under `load_txn` or `load`. The MySQL-family scan gives each
    field `auto_increment` (1 or 0). `_read_back()` refuses, before the write
    and whatever the list, an insert whose `sql()` key field the map marks 0,
    and the ORM's `_primitive()` resolves every insert without `RETURNING` so
    that refusal croaks at the caller's line. The insert id is trusted only
    when the field's `auto_increment` is 1, from the scan or from `identity`
    in a declared schema (`Process::BuildSchema` passes it to
    `field_facts()`). Otherwise, even when an id comes back,
    `_insert_lost_key()` returns the plain values written, kept out of the
    lookup table, marked `key_lost` and recorded as inserted. A key written
    as 0 gives no id either. An update selects by its new key.
  - The write's row count, not the `SELECT`, detects a compare-and-swap miss.
    Inside a transaction a miss still takes the `FOR UPDATE` lock on the row
    the `SELECT` finds, until the transaction ends. The docs show
    `cas_update(..., read_back => ['load'])` to avoid it: that update sends
    no batch, and a hit reads the row with a second query.
  - The row read is stored as a `RETURNING` row is, after `_run_batch()`
    returns, so after the batch's `COMMIT`. A read that finds no row croaks.
  - `multi_statements` (1, 0, or `'auto'`) decides whether a connection can
    send the batch. The default is 0 (`RULINGS.md`, "2026-12-17 —
    multi-statements and the batch are opt-in").
    `Connection::init` runs `_init_batch()` on every new handle where the
    dialect has the batch: the dialect's `enable_multi_statements()` sets
    the driver attribute and runs `SELECT 1; SELECT 2`. With 1 a failure
    croaks. Under `'auto'` it is quiet and the connection has no batch.
- How a write reads its row back is decided in one place, `_read_back()` on
  the Connection (`RULINGS.md`, "2026-12-11 — read_back is an ordered list
  of entries"). `read_back` is an ordered list, by default
  `[qw/returning batch load_txn/]`, each of which reads the exact row this
  write stored (`RULINGS.md`, "2026-12-13 — the default read_back reads the
  stored row"). The write uses the first entry that applies:
  - `returning`: applies where the dialect has `RETURNING` for this kind of
    write. The row holds what the database stored, read by the write itself.
  - `batch`: applies where the connection has the batch and the write can
    use it. Not for a table with no primary key, an insert whose key is set
    with `sql()`, or an update that sets a key with `sql()`.
  - `as_given`: always applies. The deflated values written go in the new
    hash beside the key, except `sql()` values and a
    `db_fills_after_insert` field.
  - `load_txn`: applies when there is a key to read by. The write, then a
    `SELECT` by primary key of the fields `RETURNING` reads above, with
    `FOR UPDATE` where the dialect `supports_select_for_update`
    (PostgreSQL and the MySQL family). In autocommit both run inside a
    transaction of their own (`RULINGS.md`, "2026-12-12 — the final
    read_back entries").
  - `load`: applies when there is a key to read by. The write, then the same
    `SELECT` without `FOR UPDATE` and with no transaction of its own. There
    is no key to read by on a keyless table, or for a write that sets the key
    with `sql()` that the database cannot return.
  - `as_given`: listed above.
  - `key_only`: applies when the table has a primary key. The key only.
  An entry that cannot apply is skipped. With none left, the write uses
  `as_given`. `load_txn`, `load`, `as_given` and `key_only` are final, and
  `_bad_read_back()` refuses a list with an entry after one.
  `_read_back()` walks the list on every write and returns one entry.
  There is no cache of the result. The statement-shape cache keys include
  the entry and the fields read. An insert in void context reads nothing.
- `%KEY_READ` in the Connection is the one read path for the entries that
  read the row by key with SQL of their own: `batch` (one multi-statement
  batch, locked), `load_txn` (two statements, locked) and `load` (two
  statements, no lock). The closure that builds the write in
  `_insert_statement()` or `update_row()` also builds the read
  (`_key_read_sql()`), once per shape, so a write builds no SQL of its own.
  `_run_batch()` and `_run_roundtrip()` run them and return the row count,
  the row read and the key. They store nothing. The insert or update tail
  stores the row after they return, which in autocommit is after their own
  `COMMIT`, so a failed `COMMIT` dies before anything is stored. Their
  `BEGIN` goes behind the Connection's transaction API, as the batch's does,
  and an error sends `ROLLBACK` through `_end_batch()`.
  - The read binds the key given, or an update's new key. In the two
    statement forms a generated key comes from `RETURNING` of the key on the
    write where the dialect has it, else from the driver's insert id. Only
    the batch uses `LAST_INSERT_ID()` inside SQL.
  - An update whose write changed no row (a compare-and-swap miss) sends no
    read in the two statement forms.
  - Under `load` in autocommit, another session can delete the row or change
    its key between the write and the read (`RULINGS.md`, same entry). The
    write then returns the plain values given with the key, marked deleted,
    not stored, through `_gone()`, the tail `refresh_row()` uses for a row
    it no longer finds. Under `batch` and `load_txn` a read that finds no
    row croaks, since the write holds the row's lock.
- When `load_txn`, `load` or `key_only` cannot apply, a list given to the write is
  refused and a configured list falls back to `as_given` (`RULINGS.md`,
  same entry). `_read_back()` returns the refusal instead of croaking, so
  each entry point asks it before the write and croaks at its own level.
  The ORM's `_primitive()` resolves a call's own list once, croaks at its
  caller (or at the frame a row method, `find_or_insert()` or `insert_fk()`
  passes in its leading `[$frame, $name, $entry]`), and hands the entry to
  the Connection in the private `_read_back_entry` param, so the list is
  not walked twice. `_find_or_insert()` resolves before the find and passes
  its entry the same way. Without such a param, the Connection's own
  `insert()` and `update_row()` resolve the list themselves.
  `_apply_read_back()` puts the table lists into their records and checks
  them in map setup, and checks every record only for a map given to
  `new()`, the only map that may hold lists of its own. It croaks when a
  table list asks for `load_txn`, `load` or `key_only` on a table with no
  primary key.
- A list given to an insert in void context is refused too, since that
  insert returns no row (`RULINGS.md`, same entry). A configured list is
  skipped there quietly. A row's `insert()` always reads its row back,
  since it takes the new row data, so it never refuses a list for this.
- An insert that reports no row never croaks for it (`RULINGS.md`,
  "2026-12-12 — an insert that reports no row does not croak"). A trigger can
  skip the row (SQLite's `RAISE(IGNORE)`, a PostgreSQL `BEFORE` trigger that
  returns `NULL`) or write it where the count does not see it (a view's
  `INSTEAD OF` trigger, a routing trigger into a child table). The insert sees
  no `RETURNING` row, a `RETURNING` row with a `NULL` generated key, or a row
  count of 0 where it reads nothing back, and `_insert_unsure()` decides:
  - The row is read once by a key the caller gave, or by the key that the
    query from `insert_id_after_no_row_sql()` gives. Connection runs that
    query through `_run()`. On PostgreSQL that is the `currval` of the
    sequence the key column owns, but only for an identity column or a
    default that is exactly `nextval()` of that sequence, and only when the
    session holds `SELECT` or `USAGE` on the sequence (`currval` checks it,
    an identity draw does not). Defaults run before any `BEFORE` trigger, so
    that sequence drew this insert's value, and `currval` is defined. The
    query calls `currval` only then, so it cannot fail and abort a
    transaction. Anything else gives no key. A default written another way
    (`quote_all_identifiers` on, or a backslash in the table name) does not
    match, so its key is unknown too. If a `BEFORE` trigger draws the
    sequence again, the key is the trigger's draw. Other dialects give no
    query, since an insert id after such an insert is stale.
  - A row found by a key the caller gave in full is stored as a fetch stores
    it, canonical and not recorded as inserted, since the row at that key may
    predate the insert. A row found by a key this insert generated, in whole
    or in part (the ORM's key generator, or a draw from the sequence), is its
    own, so it is stored and recorded as inserted. No row at that key gives
    the gone state of `_insert_gone()`, which also records the hash as
    inserted, so a rollback leaves it `rolled_back`, not live.
  - Under `load_txn` in autocommit, a read by the sequence's value runs after
    the insert's own transaction commits, without a lock, as under `load`.
  - Without a key, `_insert_lost_key()` returns the values given, marked
    `key_lost` and recorded as inserted. A table with no primary key ends
    here too.
  - Only an insert that reports no row pays for this. A batch insert with no
    key given ignores the row it read by `LAST_INSERT_ID()`, which may be an
    earlier insert's. A void insert reads nothing back, so none of this runs.
- Reading the key back is a separate step, not an entry. When the entry
  used does not bring the key back and the write cannot otherwise know it,
  the key is read first: `RETURNING` the key columns where the dialect has
  it for the write (even under `as_given`, `load_txn`, `load` or
  `key_only`), else `last_insert_id` on MySQL, with the batch's
  `LAST_INSERT_ID()` cross-check. `as_given` cannot supply a generated key,
  and `load_txn` and `load` select by the key this step gives. An update that sets a key with `sql()` reads
  the new key with `RETURNING` where it exists, and is otherwise
  `key_lost`. Nothing turns this step off but a write that returns no row:
  a void `insert()`, or `insert_many()` in void context or with `count`.
- `_read_back()` takes the call's `read_back`, else the table record's, else
  the Connection's attribute. The ORM's `read_back` takes a list or
  `{-default => \@entries, $table => \@entries}`. `-default` (or the plain
  list) stays on the ORM, which passes it to every Connection in
  `_connect()`. `_setup_map()` puts the table lists into their map records,
  as it does for `omit`, so the map holds only tables given a list. Every
  write (the ORM's `insert()`, `insert_fk()`, `update_row()`, `cas_update()`
  and `find_or_insert()`, and a row's `insert()`, `update()` and
  `cas_update()`) takes `read_back`. `find_or_insert()` applies it only to
  its insert. One Connection helper, `_bad_read_back()`, checks a value
  against `%READ_BACK_ENTRY`. `new()`, the DSL, the row methods, the ORM
  and the Connection each call it and croak at their own level, so a bad
  value names the caller's line. The ORM checks it only for the methods
  that take it, so `insert_many()` and `refresh_row()` report it as an
  unknown argument.
- `as_given` trusts that the database stored the values written. If it
  stored one differently (a trigger, coercion, DECIMAL rounding), the row
  holds the given value until the first lazy fetch of another field. That
  fetch reads the held fields back and replaces the canon hash. A written row
  is stored in the lookup table whenever its key is known. `insert_many`
  takes no `read_back`.
- `RETURNING` may miss the value of a field a trigger changes, and this
  depends on the backend. PostgreSQL and SQLite `RETURNING` do not see an
  `AFTER` trigger's own update of the row. A `BEFORE` trigger that sets `NEW`
  is seen where supported. MySQL-family triggers cannot update their own
  table. The docs point such tables to `read_back => ['load_txn']`, which
  reads the row before another session can change it, or to `refresh()`, since
  `refresh()` reads every field again and `load()` fetches only missing ones.
- An update that sets a key field with `sql()` where the new key cannot be
  read back (no `RETURNING`, and the batch selects by key) still writes. The
  row then leaves the lookup table, its new hash has no key fields, and every
  hash of the row is marked `key_lost` in `RowState`. With `debug` on, the
  mark records the frame of the user's call from the Debug object's `caller`
  slot. No call stack is walked for it. A rollback unmarks the old hashes,
  since the old key is back in the database. The new hash stays marked, so a
  row object that holds the new hash must be fetched again by its old key. A
  later fetch, update, or delete croaks with `canon_reason()` for the
  `key_lost` cause. With `debug` on, the message names the call. Without it,
  the message says to construct the ORM with `debug => 1` to record the call.
  Where `RETURNING` exists, the new key is read back whatever entry applies.
- `insert` in void context sends no `RETURNING`, stores nothing in the lookup
  table, and builds no row. An update in void context still reads its row
  back, so a row object that `$row->update` writes stays current. A table
  without a primary key returns a copy that bypasses the lookup table: the
  `RETURNING` row when the insert reads one, otherwise the values written,
  since nothing can read the row by key. Inserting a row with no fields
  croaks.
- Before deflating, `insert` and `insert_many` pass the table and the given
  values to one Connection function, `_generate_keys`. For each primary key
  field missing from the values whose type has `generate_key_value`, the
  field's `generate` hint decides: `none` generates nothing, `prefer_db` (the
  default) generates a value unless the field has `db_fills` and the dialect
  `supports_returning_insert` (the ORM must be able to read the key back), and
  `prefer_orm` always generates one. Given values always win. Generated values
  are inflated, deflated like given ones (even under `raw`), count as given,
  and appear in an `as_given` row. Nothing in the Handle, the ORM, or the DSL decides
  this.
- An insert needs its new primary key: from the given values when they hold
  all of it, otherwise `RETURNING`, otherwise (MySQL) the batch's
  `LAST_INSERT_ID()` or `last_insert_id` for a single auto-increment column.
  Anything else croaks. Every MySQL-family session adds
  `NO_AUTO_VALUE_ON_ZERO` to its `sql_mode` in `init_session()`, so a given
  0 is an ordinary key value there as on every other dialect.
- A primary key change re-keys the lookup entry.
- A compare-and-swap miss returns undef and leaves the lookup table alone.
  Compare-and-swap uses equality, so it does not suit PostgreSQL `json` (no
  `=` operator), MySQL JSON (JSON comparison), or floats. Documented.
- A delete removes the entry from the top level and, inside a transaction,
  from the outside level. A savepoint rollback revives the entry the enclosing
  transaction level held (including a pre-transaction row the transaction
  re-read, which the root commit then merges back). A root rollback does not
  revive a row held from before the transaction, which is read from the
  database again when next looked up.

### 8.3 Refresh

`refresh_row` returns the canon row data for the given primary key (other
fields ignored). `cache => 0` forces a database read. `db => 0` returns undef
when nothing is cached. Both false croaks. Default: both true, the cache
first. `fields` fetches only those fields (plus the primary key) and applies
the ingest rules.

### 8.4 Bulk insert

`insert_many` sends multi-row `INSERT` statements, batched under the dialect's
bind limit and, where it has one, its `byte_limit`, atomically: a single
statement is atomic by itself, and more than one runs in one transaction. On
MySQL and MariaDB, `byte_limit` is half of `max_allowed_packet`, read in the
version query on connect. A row's estimated size is twice its value lengths
plus its SQL, and a row too big to share a statement goes alone. Inside an
open transaction it takes a savepoint, even for one statement, so a caught
failure never aborts the caller's transaction (PostgreSQL aborts a transaction
on any failed statement), unless the call passes `savepoint => 0` (for callers
that roll back the whole transaction on failure). DuckDB has no savepoints and
relies on the outer transaction. A multi-statement call outside a transaction
begins a root transaction, which layers over the cache like any root
transaction (section 6.2), so unrelated cached rows stay canon. Every row must
have the same keys. Outside void context it ingests the `RETURNING` rows and
returns them as an arrayref in the order the database gives. On MySQL that
croaks unless every row carries its full primary key (yielding
primary-key-only row data), pointing at `count => 1`. `count => 1` returns the
summed statement row counts and never adds `RETURNING`. Void context returns
nothing. Neither caches anything. An empty list sends nothing and returns `[]`
(0 with `count`). No forked staging (`RULINGS.md`).

### 8.5 Following foreign keys

`follow_fk` returns a table Handle whose `where` holds the link pairs taken
from the row's values, each field qualified as `other_table.field`, so the
handle can be joined and narrowed with `and` (section 10.2).

- `link` is a mapping in the map's own format, `{our_field => their_field}`,
  so direction is part of it and self-referencing keys disambiguate:
  `{manager_id => 'id'}` is my manager, `{id => 'manager_id'}` my reports.
  Without it the link must be unambiguous. Ambiguity, or a mapping that
  matches no foreign key, croaks.
- Reverse links (another table's key pointing here) are found by searching
  the map.
- `via` takes the same mapping with no foreign key behind it, wherever `link`
  is taken (`follow_fk` on the ORM, rows, and aggregate rows, `insert_fk` and
  `insert_many_fk`, and joins). Both tables and every named field must exist.
  `via` with `link` croaks. One resolver (`_link_for`) dispatches to the key
  lookup or to the field check (`RULINGS.md`, "via: follow a key the map does
  not know").
- The handle's iterator is **single** when the target columns are exactly the
  target table's primary key or one of its unique keys, otherwise **multi**,
  whatever the data: a NULL link or no rows never changes it.
- Link fields missing from the row data are fetched first (one refresh for
  those fields).
- A NULL in any link field references nothing: the handle matches no rows
  (and keeps its single or multi state).

`insert_fk` and `insert_many_fk` insert rows into `$other_table` that point at
the row, filling their link fields from it (`RULINGS.md`, "insert_fk and
insert_many_fk").

- Arguments: the other table, then options, then rows. After the table a
  string is an option taking the next argument, and any other unblessed
  hashref is a row. Options may sit anywhere among the rows. The deliberate
  exception to the argument-order rule: the rows are a list, so they come
  last.
- `link` resolves the key as `follow_fk` does, but only keys of the other
  table pointing at this one count. A `link` pointing from the row croaks. So
  a self-reference needs no `link`.
- The other options pass through: `insert`'s to `insert_fk` (exactly one row,
  returned as `insert` returns it), `insert_many`'s to `insert_many_fk`
  (section 8.4's return rules), checked up front so errors name the method
  called.
- Croaks before inserting: a row that sets a link field (even to the same
  value), a NULL linked value, a parent not in the database (by its row
  state). A linked field missing from the row data is fetched first, as for
  `follow_fk`. Linked values are sent as `raw()`: row data is already in
  database form.

---

### 8.6 Upsert

`upsert()` writes a row by a unique key. It inserts the row, or, when a row
with that key exists, updates it. `upsert_many()` does the same for many
rows. Both return the stored rows, ingested and canon, and the return value
follows the return rule of section 8.

```perl
my $row = $orm->upsert(users => \%fields, by => ['email']);
my $row = $orm->handle('users')->upsert(\%fields, by => ['email']);

my %bump = (visits => sql('users.visits + 1'));
$orm->upsert(users => \%fields, by => ['email'], update => ['name']);    # update only these
$orm->upsert(users => \%fields, by => ['email'], update => \%bump);      # values for the update
$orm->upsert(users => \%fields, by => ['email'], update => []);          # insert or leave as is

my $rows = $orm->upsert_many(users => \@rows, by => ['email']);    # arrayref, input order

my $u = $orm->vivify(users => {email => $e, name => 'Draft'});
$u->upsert(by => ['email']);              # the row's values win
$u->find_or_insert(by => ['email']);      # the stored row wins
```

#### Where it lives

- The Connection: `upsert($table, \%fields, %opts)` and
  `upsert_many($table, \@rows, %opts)`, beside the other CRUD operations.
- The ORM: the same two methods, delegating through `_primitive()` like
  `insert()` and `insert_many()`.
- Table handles: `upsert(\%fields, %opts)` and `upsert_many(\@rows, %opts)`.
  The table and row class come from the handle. The call croaks if the handle
  sets `where`, `order_by`, `limit`, `offset`, `group_by`, or `having`
  (`_row_table()`).
- Rows: `$row->upsert(%opts)` and `$row->find_or_insert(%opts)`.
  - Both take the table from the row. Both croak if the row is already in the
    database (the error points at `update()`), or if its data comes from a
    rolled-back transaction.
  - `upsert()` takes `by`, `update`, `read_back`, and `retry`. `find_or_insert()`
    takes `by` and `read_back`. Both croak if given any other option.
  - The row data is in database form, so both pass `raw => 1`. A hashref
    `update` is in Perl form, so `$row->upsert()` deflates it first.
  - Afterward the row holds the stored data, `is_in_db()` is true, and the
    method returns the row, in void context too.
  - When `$row->find_or_insert()` finds a row, the row's own values are
    replaced by the stored ones. Its POD must say so.

#### Options

- `by`: the conflict key, an arrayref of field names. Default: the primary
  key.
  - The `by` fields must match the primary key or one entry of the table's
    `unique` list in the map, in any order. If they do not, the call croaks
    before sending anything, and the error lists the table's keys.
  - Every `by` field must be given, with a value that is defined after
    deflation and is not `sql()`.
- `update`: what a conflict changes. Every name and value is checked, and
  every value deflated, before anything is sent, even when the row ends up
  inserted.
  - Default: every given field except the `by` fields, the primary key
    fields, and any key field generated by the ORM for this call
    (`_generate_keys()`). When no field is left, a conflict changes nothing.
  - An arrayref of field names: only those fields change, each to the value
    given in the call. Each must be a field in `\%fields`. A primary key
    field may be named on purpose.
  - A hashref of field names to values: a conflict sets those fields to those
    values. Each value is deflated through its field's type, and `sql()`
    values are allowed. In `sql()`, qualify a field with the table name
    (`users.visits`) to read the stored row's current value. PostgreSQL
    rejects an unqualified name there as ambiguous.
  - `[]`: change nothing. The row is inserted, or the stored row is read
    back as it is.
  - Croaks if `update` is an empty hashref, or if it names a `by` field. The read-back finds the row by its `by` values, so those values must not change.
  - A primary key field set with `sql()` is allowed only where nothing is read back: `upsert()` in void context or with `void => 1` on the Connection, and `upsert_many()` with `count`, `void => 1`, or in void context. Elsewhere the call croaks, and the message names void context. `$row->upsert()` always croaks on it, since the row must be read back.
- `read_back` sets how the row is read back (section 8.2 and "Reading the
  row back" below). `upsert_many()` does not take it.
- `retry` sets how many more times `upsert()` sends its statement when a
  conflict changes nothing and another session deletes the stored row before
  the read-back ("Reading the row back" below). The default is 0. `upsert()`
  takes it on the ORM, the Connection, table handles, and rows.
  `upsert_many()` does not take it.
- `raw` takes the values in database form. `data`, `row_class`, and
  `canonical` set the shape of the returned row (section 8, return rule).
- `upsert()` on the Connection takes `void => 1`, which returns nothing. The ORM passes it for `upsert()` in void context.
- `upsert_many()` also takes three options. `count => 1` returns the number of input rows instead of the rows. `void => 1` returns nothing, and on the native path reads nothing back. `savepoint => 0` skips the savepoint inside an open transaction. The default for `savepoint` is 1.
- Croaks if given an unknown option.
- Nothing reports whether the row was inserted or updated.
- Croaks on row data from a rolled-back transaction (`RowState->insert_refused()`).

#### How the write runs

Each call takes the native path or the composed path. The ORM picks one
before sending anything, and both give the same result.

- **Native path**, where `supports_upsert($t, $map, \@updates)` on the dialect
  returns true:
  - PostgreSQL 9.5 and later (`server_version` 90500), SQLite 3.24 and later,
    DuckDB: `INSERT ... ON CONFLICT (by) DO UPDATE SET ...`, or `DO NOTHING`
    for `update => []`.
  - The MySQL family: `INSERT ... ON DUPLICATE KEY UPDATE ...`. For
    `update => []` the ORM writes `pk = pk` (the first primary key field, or
    the first `by` field on a keyless table). It never uses `INSERT IGNORE`,
    which also turns data errors into warnings.
  - The base dialect returns false, and so does every dialect for a view.
- **Dialect methods**, public and documented in the dialect POD:
  - `supports_upsert($t, $map, \@updates)`: returns true when the native path applies to this table. It checks the server version, views, and the DuckDB rule below. `\@updates` holds the `[$field, $sql]` pairs of the update set, empty for "do nothing", since the DuckDB rule applies only to a `DO UPDATE`.
  - `upsert_read_locks()`: returns true when the read-back always uses `FOR UPDATE`, under `load` too. The base returns 0, and the MySQL dialect returns 1 (MariaDB and Percona inherit it).
  - `upsert_sql($t, \@by, \@updates)`: the conflict clause. `\@updates` is an
    ordered list of `[$field, $sql_expr]` pairs, sorted by field name, and
    empty for "do nothing".
  - `upsert_value_sql($field)`: returns the SQL that refers to the field's proposed insert value. `excluded."f"` on PostgreSQL, SQLite, and DuckDB.
- **MySQL and MariaDB value forms:**

  | Server | Form |
  |---|---|
  | MySQL 8.0.19 and later | a row alias: `... AS _qorm_new ... _qorm_new.f` |
  | Older MySQL, every MariaDB | `VALUES(f)` |

  MySQL 8.0.20 deprecated `VALUES(f)`. The MariaDB dialect always uses `VALUES(f)`. A version check alone would read MariaDB 10 and 11 as newer than MySQL 8.0.19. The alias is
  `_qorm_new`, so a table named `new` cannot clash with it.
- **DuckDB and foreign keys:** DuckDB's `ON CONFLICT DO UPDATE` fails with a
  foreign key error when another table's row references the conflicting row,
  even when no key field changes (DuckDB 2.0). So on DuckDB,
  `supports_upsert()` is false for a `DO UPDATE` on any table referenced by another table's foreign key (`$map` holds the inbound links). `DO NOTHING` is not
  affected. DuckDB also refuses `UPDATE ... RETURNING` on such a row, so when
  the composed path updates it, `update_row()` reads it back with `load_txn`
  instead of `returning`, unless the call gave `read_back` (the private
  dialect hook `_update_returning_refused($t, $map)`).
- **MySQL family: any unique key fires.** `ON DUPLICATE KEY UPDATE` has no
  conflict target. It fires on a conflict with any unique key, so with a
  second key it can update the wrong row. The native path is used only when
  no unique key other than the `by` key can collide, the primary key
  included. A key cannot collide when one of its fields:
  - is given as undef (a NULL never collides),
  - is not given and is `auto_increment`, or
  - gets a value generated by the ORM for this call.

  If any other key can collide, the call takes the composed path. The check
  uses only the map. A field with no `auto_increment` fact (a hand-built map)
  counts as able to collide.
- **Composed path**, used everywhere else and wherever the native path is
  not safe. It runs inside `txn()`, which takes a savepoint when a
  transaction is already open. On a dialect without savepoints (DuckDB, Exasol),
  inside an open transaction, it runs in that transaction without a savepoint.
  1. Read the row by the `by` fields through `_key_read_sql()` with
     `lock => 1`, so it adds `FOR UPDATE` where
     `supports_select_for_update()` returns true. If `lock_hint_sql()`
     returns a hint, the read also gets that hint after the table name.
  2. If the row is found and the update set is empty, it is the result, and
     nothing is written. If the row is found and the update set is not
     empty:
     - on a table with a primary key, call `update_row()` with `raw => 1` and
       `enforce_canon => 0`, and the read-back entry resolved for the call.
     - on a keyless table, send `UPDATE ... WHERE <by fields>` and read the
       row back by the `by` fields.
  3. If the row is not found, call `insert()` with `raw => 1` inside its own nested `txn()`, which takes a savepoint where the dialect supports savepoints. If the insert fails, its savepoint rolls back
     and the outer transaction stays usable. Then the ORM repeats step 1. If
     the row is there now, the ORM continues with step 2. If not, it
     rethrows the insert's error.

  This recovers the race outside a transaction and at `read committed`.
  When the update sets a primary key field with `sql()` (void only), step 2
  sends the keyless `UPDATE ... WHERE <by fields>` on every table, and nothing
  is read back after the write.
- **The race at REPEATABLE READ.** A row another session inserted after the
  transaction began can be hidden from `upsert()`, `upsert_many()`, and
  `find_or_insert()`. Measured with two sessions:

  | Database | Result |
  |---|---|
  | PostgreSQL 9.5 and later | serialization failure, also at SERIALIZABLE (retriable) |
  | PostgreSQL before 9.5 | the unique key error from the insert |
  | MariaDB with `innodb_snapshot_isolation` (default from 11.6.2) | error 1020 (retriable) |
  | MySQL and Percona | the upsert finds the row and updates it, since the read-back locks |
  | every database, `find_or_insert()` | the unique key error |
  | Exasol, two sessions at once | a transaction collision, which is a serialization failure (retriable) |
  | Oracle at SERIALIZABLE | the unique key error. A row another session changed after the transaction began cannot be locked: ORA-08177, a serialization failure (retriable) |
  | SQL Server at SNAPSHOT | the unique key error |
  | SQL Server at SERIALIZABLE | the other session's insert waits, since the locked read holds a key-range lock |
  | Firebird at REPEATABLE READ (snapshot) | the unique key error |
  | Firebird at SERIALIZABLE (snapshot table stability) | after the transaction's first read of the table, the other session's insert waits, since the transaction reserves the tables it reads. A row committed after the transaction began but before that read: the unique key error |

  `txn(retry => $n)` retries the serialization failure and error 1020, never
  the unique key error.
- **Versions.** `supports_upsert()` is false for PostgreSQL before 9.5 and
  SQLite before 3.24, so those take the composed path. The test sets include
  PostgreSQL 9.3 and 9.4, which keeps the composed path tested on a real
  server.

#### Reading the row back

After the write, the ORM reads the row back through `_read_back()` and the
`read_back` list (section 8.2), called with the kind `upsert`. These entries
work differently for upsert:

- The ORM always reads the row by its `by` values, never by the primary key or `LAST_INSERT_ID()`. So `batch`, `load_txn`, and `load` also apply to a
  keyless table with a unique key.
- `returning`: applies on the native path on PostgreSQL, SQLite, and DuckDB.
  If the statement skips the row (`DO NOTHING`), `RETURNING` returns no row,
  and the ORM reads it by the `by` values through `_key_read_sql()` with
  `lock => 1`. The MySQL family never uses
  `returning` for an upsert: MariaDB's `RETURNING` leaves out unchanged rows.
- `batch`: on the MySQL family with multi-statements on (opt-in), the ORM sends `<upsert>; SELECT ... FOR UPDATE` and selects by the `by` values. The select runs even when the write reports 0 rows, which MySQL reports for an unchanged row.
- `load_txn` and `load`: the ORM sends the write, then selects by the `by` values, even when the write reports 0 rows. Under `load` the select uses `FOR UPDATE` where `upsert_read_locks()` returns true. On the MySQL family at REPEATABLE READ, a plain select reads the snapshot, which can lack a row another session inserted that the statement left unchanged.
- A skipped insert with no update set: on PostgreSQL, SQLite, and DuckDB, an
  empty update set sends `DO NOTHING`. The MySQL family writes `pk = pk`
  instead, so none of this applies there. The statement wrote and locked
  nothing if `RETURNING` is empty under `returning`, or if it reports 0 rows
  affected under `load_txn` and `load`. The ORM cannot tell apart the two
  causes:
  - It skipped a stored row, and another session deleted that row before the
    read.
  - A trigger skipped the insert.

  If the read then finds no row, `upsert()` croaks and names both causes.
  With `retry => $n`, it first sends the statement up to `$n` more times, and
  such a trigger runs again on each try. No other read-back ever resends the
  write.
- A skipped insert with an update set: `DO UPDATE` has no `WHERE`, so only
  a trigger that skips the insert can leave `RETURNING` empty under
  `returning` or give 0 rows affected under `load_txn` and `load`. If the
  read then finds no row, `upsert()` croaks saying a trigger may have
  skipped the insert. It never retries in this case. If the row already
  exists, such a trigger skips the update too, and `upsert()` returns the
  existing row unchanged.
- `as_given` and `key_only` are refused when the call names them. When a
  table's or the connection's list holds no entry that applies, the ORM uses `load_txn` for an upsert instead of falling back to `as_given`.
- The ORM reads back the fields that `_insert_read_back_fields()` returns for the inserted fields, plus the fields in the update set.
- A single-row `upsert()` always reads its row back, in void context too, so
  a cached copy of an updated row never stays canon. The exception is an
  update that sets a primary key field with `sql()`: the native path sends
  the `INSERT` alone, the composed path skips its reads after the write, and
  `lookup->forget($table)` runs.

#### `upsert_many()`

- Every row must give the same set of fields. If one row differs, the call croaks before sending anything.
- If two rows in one call have the same `by` values, the call croaks before
  sending anything, on every dialect. Without this check, PostgreSQL would
  raise an error and MySQL would apply the last row. Keys are compared after deflation, with `canonical_key_value()` for types that have it.
- Statements hold as many rows as both `bind_limit()` and `byte_limit()`
  allow, counting the binds and length of the conflict clause too.
- The ORM picks the path once per call, since every row gives the same fields. On the composed path, including a call that fails the MySQL any-key check, the rows are written one at a time with `upsert()`. With `count` or `void`, each `upsert()` gets `void => 1`, so it still reads its row back unless its update sets the primary key with `sql()`.
- If the call returns rows, or sends more than one statement, it runs in one `txn()`, so a row missing from `RETURNING` is read in the same transaction as the write. Inside an open transaction, that takes a savepoint unless the call passes `savepoint => 0`.
- The rows come back in input order, matched to the input by their `by`
  values, never by the order of the `RETURNING` rows. Rows that `RETURNING`
  did not return, and every row on a dialect without it, are read back by
  their `by` values in chunked `IN` queries, inside the same transaction. The
  `IN` reads use `FOR UPDATE` where `upsert_read_locks()` returns true. A row
  still unmatched after them, which the database matched under another form
  of its `by` values (a case-blind collation), is read on its own by its `by`
  values. The call croaks only if that read also finds nothing.
- If `\@rows` is empty, the call checks the options and returns `[]`, or 0 with `count => 1`.
- In void context, or with `void => 1` or `count => 1`, the native path reads
  no rows back (the composed path still reads each row, as above). On both
  paths `lookup->forget($table)` then runs, since cached copies of updated
  rows would otherwise stay canon.

#### Canon and row states

- The stored row goes through the normal write path. It replaces the canon
  hash (section 6.4), and `enforce_canon` does not apply.
- The ORM never calls `mark_inserted()` for an upsert, on either path, since it may not know whether the row was inserted. After a rollback, `refresh()` then finds the
  row if it existed before, or marks it deleted if it did not.
- When the update set includes a primary key field, the ORM runs
  `lookup->forget($table)` before storing the result, since the old key's
  cached entry would otherwise stay.
- If the replicas branch merges, `upsert()` and `upsert_many()` on a table
  handle go through the write chokepoints, so a replica handle croaks on
  them.

#### Dialect hooks used by upsert

- The native path places its returned columns with `returning_sql()`, and
  checks `supports_returning_insert($t)` and `supports_returning_update($t)`
  with the table record.
- The composed path's read goes through `_key_read_sql()`, so if
  `lock_hint_sql()` returns a hint, the read also gets it after the table
  name.
- Upsert code never reads a generated key itself. The composed path calls
  `insert()`, which reads the key with `last_insert_id()` and
  `generated_key_sql()`.

Native `MERGE` for SQL Server, Oracle, Firebird, and Exasol is a follow-up.
Until then those dialects take the composed path.

## 9. Errors

Database errors on the ORM's handle are thrown as
`DBIx::QuickORM::Exception::DB`, through DBI's `HandleError`. The object
carries `kind`, `state` (SQLSTATE), `native`, `errstr`, and `statement`, and
stringifies to DBI's message, so matching `$@` against DBI's text keeps
working. The ORM's own mistakes-by-the-caller are plain croaks. No stack-trace
or error-location machinery.

Each dialect maps SQLSTATE, native codes, or error text to kinds (SQLite and
MySQL report generic SQLSTATEs, so native codes matter there, and DuckDB
matches the message): `deadlock`, `serialization_failure`, `lock_timeout`,
`unique_violation`, `foreign_key_violation`, `not_null_violation`,
`check_violation`.

`$err->retriable` is 1 for deadlock, serialization failure, and lock timeout.
It is 0 for the constraint kinds, and undef when the kind is unknown. Retry
(section 10.1) uses it.

---

## 10. Transactions, handles, iterators

### 10.1 Transactions

```perl
my $txn = $orm->txn;
...;
$txn->commit;                       # or $txn->rollback

$orm->txn(sub { my $txn = shift; ... });             # commits on normal return
$orm->txn(retry => 3, sub { ... });                  # root only, the block first or last
$orm->txn(isolation => 'serializable', sub { ... }); # root only
```

- Nested `txn` calls use savepoints. DuckDB has none, so a nested `txn` there
  croaks. Savepoint names are unique per Connection (PostgreSQL shadows
  duplicates, and the MySQL family errors on them).
- Only the innermost open transaction may be committed or rolled back. An
  unfinished transaction object going out of scope rolls back (along with any
  level above it) and warns, naming where it was opened. During global
  destruction it cannot tell, so it stays silent. The database discards a
  transaction left open when the connection closes.
- Coderef form: a normal return commits, and an exception rolls back and is
  rethrown. With `retry => N`, a root block is replayed while the error's
  `retriable` is true, up to N times. `retry` on a nested transaction croaks.
- The ORM never calls `begin_work()`. On most backends it issues `BEGIN`,
  `COMMIT`, and `ROLLBACK` as SQL. Where the dialect's
  `driver_transactions()` is true (Oracle, SQL Server, Firebird, Exasol), it
  turns `AutoCommit` off and calls `commit()` or `rollback()` on the handle.
  It turns `AutoCommit` on again only after the transaction ends. On SQLite
  `begin_work()` defers `BEGIN` so a savepoint becomes the outer
  transaction, and DBD::DuckDB breaks `begin_work()` after a rollback.
- A transaction is marked finished only after the database confirms it:
  - A refused commit attempts a rollback. When that succeeds, the original
    database error is rethrown unchanged, so its `kind` and `retriable`
    survive (a serialization failure at COMMIT is retried).
  - A refused rollback, explicit or the one `commit()` runs on a transaction
    that already failed, still drops the levels, as below, and its error
    reaches the caller: on a lost connection no retry could succeed, and the
    stack must not keep a dead frame (`RULINGS.md`, 2026-12-03). This replaced
    leaving the transaction open for another try.
  - When the outcome is unknown (commit and rollback both refused, or the
    rollback of a block or an out-of-scope transaction refused), the failed
    levels are dropped from the stack anyway, so later transactions are not
    savepoints inside a phantom one. The error or warning says the outcome is
    unknown, and every remaining transaction lookup level is emptied, so every
    row held from inside the transaction is non-canon until refreshed. The
    outside level is kept: the transaction's writes already removed their keys
    from it.
- Each transaction boundary drives the lookup table (section 6.2).
- A transaction's level is decided in one place, the Connection's `_begin`:
  the `txn` call's `isolation`, else the ORM's `isolation` argument, else
  `read committed` where the dialect's `supports_isolation` is true
  (PostgreSQL, the MySQL family, Oracle, SQL Server, Firebird), else
  `'server'`. A level is a name the dialect accepts: the dialect validates it
  with `check_isolation()` against its own `isolation_levels()`, and the ORM
  keeps no list of names (`RULINGS.md`, "2026-12-16 — Dialects own their
  special cases"). PostgreSQL and the MySQL family take the four standard
  levels (`read uncommitted`, `read committed`, `repeatable read`,
  `serializable`), SQL Server the four plus `snapshot`, Oracle only `read
  committed` and `serializable`, Firebird all but `read uncommitted`, and
  Exasol, SQLite, and DuckDB none. `'server'` states no level, so the
  transaction runs at the session's level. A level the dialect refuses croaks
  at the `txn()` call, and an ORM-wide one at connect. `isolation` on a nested
  transaction croaks. Savepoints inherit, and each retry begins at the same
  level.
- The dialect's `begin_sql($level)` gives the root's opening statements:
  PostgreSQL `BEGIN ISOLATION LEVEL ...`, the MySQL family `SET TRANSACTION
  ISOLATION LEVEL ...` (next transaction only) then `BEGIN`, and Oracle `SET
  TRANSACTION ISOLATION LEVEL ...` once AutoCommit is off. With
  multi-statements on, `_begin()` joins the MySQL steps into one call through
  `_do_batch()`, which reads every result and cleans up with `_end_batch()` on
  an error (`RULINGS.md`, "2026-12-12 — MySQL states the level and BEGIN in
  one call"). On these three, every root transaction not at `'server'` states
  its level, so a changed or injected server or session setting cannot alter
  it. SQL Server sends its session-level SET before the driver transaction
  (`begin_sql_before_driver()`), and only when the wanted level differs from
  the tracked session level, so a level set through the raw handle is
  inherited. Firebird has no statement for the level, so its `begin_sql()`
  returns nothing, and the Connection calls the dialect's
  `set_driver_isolation()` instead, only when the wanted level differs from
  the tracked session level. It sets the level with DBD::Firebird's
  `fb_set_tx_param()`, which replaces the handle's whole transaction
  parameter block. SQLite and DuckDB send `BEGIN` alone. Exasol
  uses driver transactions and states no level.
- The session has a baseline level too, for statements outside transactions
  (`RULINGS.md`, "2026-12-16 — The ORM manages the session's isolation
  baseline"): the ORM's `isolation` argument, else `read committed` where the
  dialect's `supports_isolation` is true. `_init_session()` passes it to the
  dialect's `init_session()`, which sets it in the session setup, when it
  differs from the dialect's `session_isolation_level()` (the level a new
  session starts at) or that is undef, as on the MySQL family and PostgreSQL,
  whose servers choose it. Under an ORM-wide `'server'` nothing is set at
  connect. On SQL Server, where a level lasts for the session,
  `after_txn_sql()` returns the session to the baseline after a transaction
  at another level. On Firebird, `set_driver_isolation()` returns the session
  to the baseline, and `session_isolation_level()` is `REPEATABLE READ`,
  since DBD::Firebird starts a handle at `snapshot`.
- Commits and rollbacks also move or end the Connection's temporary tables
  and views (section 10.9). The owner accepted this one addition to
  transaction management beyond commit ordering and lookup levels
  (`RULINGS.md`, "Temp tables and views").

### 10.2 Handles

```perl
my $h  = $orm->handle($table);          # or \$sql, \[$sql, @binds], or a source
my $h2 = $h->where(\%where)->order_by($order)->limit($n)->offset($n)->fields(\@names)->row_class($c_or_undef);
my $h3 = $h2->and(\%more)->or(\%other);   # combine with the current where
my $n  = $h->count;                     # SELECT COUNT(*), nothing ingested
my $it = $h->iter;                      # a new iterator every call, own position
my $row = $it->next;
my @all = $h->all;                      # the handle's one cached query
my $any = $h->one;                      # LIMIT 1, kept apart
my $one = $h->only;                     # LIMIT 2, kept apart; croaks on two rows
my $nxt = $h->next;  $h->reset;         # the handle's own iterator
$h->clear;                              # forget the cached query, in place
$h->update(\%changes);                  # bulk
$h->delete;                             # bulk
$h->insert(\%fields);  $h->insert_many(\@rows);
$h->find($pk);  $h->update_row(...);  $h->delete_row(...);  $h->refresh_row(...);
$h->find_or_insert(\%fields, by => \@fields);
my @data = $h->data_only->all;          # row_class(undef)
```

- A handle's settings are immutable: every modifier returns a clone, and a
  clone never carries the original's query. A modifier that would return a
  clone (one setting it, or `async`, `aside`, `forked` and their `maybe_`
  forms, `data_only`, `no_cache`, `cache`, `bare`) croaks in void context,
  since the clone would be lost. One that takes a value returns its setting
  when called without one.
- A handle is stateless until its query is sent. Then the results are cached
  on it until `clear`. The first read (`first`, `last`, `all`, `ready`,
  `next`, `reset`, or `iter`) sends the query once, into a query hashref the
  handle's iterators share (section 10.6). `first`, `last`, `all`, `ready`,
  `next`, and `reset` delegate to the handle's own iterator over it. `iter`
  returns a new iterator over it every call, with its own position, and never
  sends a second query.
- `one` and `only` read the handle's own iterator when it exists. Otherwise
  they send the query capped at `LIMIT 1` or `LIMIT 2` (a smaller `limit`
  stays, `offset` is kept, `limit(0)` returns undef with no query) through the
  same send path, so modes, row classes, and computed rows behave as for the
  full read. Each keeps its capped iterator in its own slot, so repeat calls
  send nothing and one never answers for the other: "a row" and "the only row"
  are different facts. `first` and `last` never add a limit (`RULINGS.md`,
  2026-12-03).
- `clear` drops the cached query, the `one` and `only` slots, and the handle's
  own position in place, so the next read sends the query again. It returns
  nothing. Iterators already returned keep the old rows. The lookup table is
  untouched (`clear_cache`).
- A table handle delegates `insert`, `insert_many`, `find`, `update_row`,
  `delete_row`, and `refresh_row` to the CRUD operations, and `find_or_insert`
  to the ORM's, filling in the table.
  These croak when the handle has a `where`, order, limit, offset,
  `group_by`, or `having`.
- `$orm->find($table, $pk, %opts)` is a CRUD operation: `refresh_row` on a key
  in any primary-key form (section 6.5). A table handle's `find` delegates to
  it.
- Bulk `update` and `delete` clear that table's entries from the top lookup
  level and, inside a transaction, from the outside level (`RULINGS.md`).
- `delete(mark_deleted => 1)` (its only argument, off by default) also learns
  the deleted rows' primary keys and passes each to the lookup table's `gone`
  before the table is cleared, so held rows for them read `was_deleted`,
  recorded per level so a rollback undoes it. The count is the rows the
  database reports deleted (with `RETURNING`, the keys returned). Where the
  dialect's `supports_returning_delete` is true (PostgreSQL, SQLite, DuckDB,
  MariaDB) the builder's `DELETE` gets `RETURNING <pk columns>`. MySQL runs
  `SELECT <pk columns> ... FOR UPDATE` with the same `where`, then deletes by
  the selected keys (`WHERE <pk> IN (...)`, in chunks under the bind limit),
  in its own transaction when none is open, so the rows deleted are the rows
  marked at any isolation level. Nothing is marked unless the `DELETE`s
  succeed. A table without a primary key
  croaks. Every key is held at once, so a huge delete costs memory
  (`RULINGS.md`).
- The modifiers are exactly `where`, `and`, `or`, `order_by`, `limit`,
  `offset`, `fields`, `row_class`, `data_only`, `group_by`, `having`,
  `no_cache`, `cache`, `bare`, `where_builders` (section 10.4),
  `arrays_as_in` and `arrays_as_or` (section 10.4), the joins
  (section 10.7), the background modes and `sync` (section 12), plus `count`,
  `temp_table`, and `temp_view` (section 10.9).
  `distinct` is a `PLAN.md` TODO item.
- `data_only` is `row_class(undef)`: it takes no argument, and
  `row_class($class)` undoes it. It is the handle form of `data => 1`. It
  does not imply `no_cache`: table rows are still ingested, and each hashref
  is the lookup table's own copy (`RULINGS.md`).
- `no_cache`: reads skip ingest, so nothing held changes. Its rows, objects or
  hashrefs, are not canonical. Writing with them croaks under `enforce_canon`.
  `cache` undoes it: reads are ingested again.
- `bare` is `data_only` plus `no_cache`, setting the same two settings, so
  `row_class($class)` and `cache` each undo their half.
- `count` ignores `order_by`, `limit`, and `offset`: it counts all rows
  matching the `where`.
- `where` replaces the handle's condition, including one `follow_fk` set.
  `and` and `or` combine the new condition with the current one through the
  builder's `combine_where` (section 10.4). On a handle with no `where`, or an
  empty one (`{}`, `[]`, or `''`), they croak, pointing to `where`. Each takes
  exactly what `where` takes, and value markers work inside combined
  conditions. Like a new `where`, they return a handle without the cached
  query.
- `fields(\@names)` selects a subset, and the primary key is always added.
  Rows from a subset are ingested like any other (section 6.4), so a subset
  lacking fields the canon hash holds replaces it.
- Aggregation is plain modifiers, not a separate method or source (section
  10.8).

### 10.3 Sources

`Role::Source` is the common interface. `Source::Table` and `Source::Query`
implement it. A query source has no primary key, so its rows bypass the lookup
table, cannot be updated, refreshed, or deleted through the row, and `insert`
and the primary-key delegations croak on it. It uses the ORM's default row
class unless the handle overrides it. `Source::Join` (section 10.7) is the
third source.

The ORM keeps one `Source::Table` per table, which `handle($table)` reuses.
Sources are immutable. `field_records` is built once per source and returned
as a shared, read-only map.

### 10.4 SQL builder

`Role::SQLBuilder` is the Handle's interface to SQL generation. The CRUD
operations do not use it. `SQLBuilder::SQLAbstract` (SQL::Abstract 2.x) is the
default. Any class composing the role can replace it without changes to other
modules. Nothing outside it may load SQL::Abstract or depend on its `where`
syntax.

- It turns a request (source, fields, `where`, order, limit, and also bulk
  update and delete) into SQL and binds, quoting identifiers through the
  dialect.
- `where` is opaque to everything but the builder, which documents the syntax
  it accepts. Builders must accept value markers in `where` values.
- `combine_where(op => 'and'|'or', left => $where, right => $where)` (a
  required method) returns one condition for a handle's `and` and `or`. The
  default renders `{-and => [$left, $right]}` or `{-or => [...]}`, an empty
  side dropping out of `and` and making `or` match every row. A side that is
  wholly literal SQL (a string, an `sql()` marker, or `\[...]`) is put in
  parentheses. Nothing inside a side is touched. A handle never passes an
  empty `left`: its `and` and `or` croak without a `where` (section 10.2).
- Each call returns new SQL and a new bind list. It executes nothing.
- The default builder quotes a plain field list once per dialect and keeps
  the result. The cache grows with each distinct field list and has no cap,
  since handles send only the few lists that come from the schema and from
  calls to `fields()`.
- The default builder renders `WHERE` through the request's `where_builders`:
  the first whose `can_build_where($where)` is true builds it with
  `build_where($where, $source, $dialect)`. If none can, it croaks. `HAVING`
  and `ORDER BY` stay with the builder. The chain comes from the ORM's
  `where_builders` argument (default `[RawSQL, Simple, SQLAbstract]`) or the
  handle modifier. A plain-string `where` is raw SQL.
  `WhereBuilder::SQLAbstract` delegates to the builder's public `sqla` and
  `convert_where`.
- SQL::Abstract objects are built with `array_as_in`, so `{id => \@ids}`
  renders `id IN (...)` (`RULINGS.md`, 2026-12-03). The request key
  `arrays_as` (`'in'` or `'or'`) chooses, from the handle's `arrays_as_in()` /
  `arrays_as_or()` (last call wins) or the ORM's `new(arrays_as => ...)`
  (default `in`). The builder passes it to `build_where` as a named argument
  and uses it for `having`. `sqla($dialect, arrays_as => $as)` caches one
  object per quote character and setting. The default `injection_guard` stays
  on, and nothing may turn it off. It is the only guard against untrusted
  hashes in `where`, and the docs say so.
- A Handle given as a `where` value is a subquery (`convert_where`): directly
  under a field `IN (SELECT ...)`, under `-in`/`-not_in` that operator, under
  any other operator in parentheses. The inner handle's private `_subquery`
  builds its SELECT (listed `fields` without the added primary key) and
  deflates its binds through its own source's fields, handing them on tied to
  no field (binary values as `binary()` markers). Nothing checks the
  subquery's shape: the database complains.

### 10.5 Value markers

`DBIx::QuickORM::Value` is one small class, exporting `raw($v)`,
`inflated($v)`, `binary($v)` (raw, bound as binary), and `sql($sql, @binds)`
(literal SQL in place of a value).

- A marker beats the call's `raw` flag: `inflated()` is deflated even under
  `raw => 1`, `raw()` is never deflated, `sql()` is always inlined.
- In insert and update values, `sql()` is inlined with its binds. The field's
  new value comes back through `RETURNING` or is "not fetched". In
  compare-and-swap values and primary key lookups it croaks.
- The default builder converts markers anywhere in `where`, without regard to
  position: `sql()` to SQL::Abstract's `\[...]`, `raw()`, `binary()`, and
  `inflated()` to binds with attributes. As in SQL::Abstract, a literal
  directly under a column supplies its own operator:
  `where({hits => sql('= 2 + ?', 5)})`.
- Literal SQL is used as written: no quoting, untyped binds. Documented.

### 10.6 Iterators

- On execute, every row is fetched and ingested at once, under the state the
  query ran in. An iterator is a shared query hashref (rows, build, pending,
  error) and its own index. Row objects are built as handed out. A handle's
  iterators share its one query hashref. A streaming mode without `reset` or
  `last` is a `PLAN.md` TODO item.
- The source's results step gives the iterator one builder for the whole
  result set (the row class is resolved once), or an undef build: the rows
  are handed out as they are.
- Methods: `first`, `last`, `reset`, `next`, `all`, `only`, `ready`.
- State: `single`, `multi`, or undef. `only` croaks when more than one row is
  available. Under `multi` it always croaks. Under `single`, asking for a
  second row when more than one came back croaks as misuse. Single links
  (`follow_fk` to a primary or unique key) set `single`.

---

### 10.7 Joins

```perl
my $h = $orm->handle('orders')
    ->join('customers')                                   # inner (SQL's default)
    ->left_join('employees', as => 'rep', link => {rep_id => 'id'})
    ->inner_join('employees', as => 'manager', from => 'rep', link => {manager_id => 'id'});

my $jrow     = $h->first;
my $order    = $jrow->row('orders');
my $rep      = $jrow->row('rep');        # undef when the left join matched nothing
my @aliases  = $jrow->aliases;           # join order
my $raw      = $jrow->data;              # {'orders.id' => ..., 'rep.name' => ...}
```

- `join` and `inner_join` are inner joins, `left_join` a left join. There are
  no right, full, or cross joins. The table is required, and `as`, `from`, and
  `link` are named options.
- `as` names the component and defaults to the table name, so the same table
  can appear twice and self-joins work. Duplicate names croak. These are table
  aliases for join components only. There are no column aliases.
- `from` names the component the link starts at. The default is the base
  table. `link` uses the map's foreign keys with `follow_fk`'s format and
  ambiguity rules (section 8.5).
- Joins start from table sources. `where`, `order_by`, `fields`, `group_by`,
  and `having` name fields as `alias.field`. A plain field name in `fields` on
  a join handle croaks.
- `Source::Join` owns its select list: each component selects its
  `default_fields` plus its primary key, under internal column labels that
  map back to (component, field) for ingest and types.
- Each result row is a `DBIx::QuickORM::JoinRow`: a plain object with no write
  methods. Its components are ordinary rows of their tables, built with each
  table's resolved row class and ingested through the lookup table, so a
  component repeated across result rows is one canon hash, and within one
  result one row object. Writes go through the component rows. A handle
  `row_class` of undef gives the raw `data` hashref per result row instead.
- Results are flat, one join row per database row. The lookup table is the
  de-duplication. Collapsing into nested parent/children structures is
  a `PLAN.md` TODO item.

### 10.8 Aggregation

```perl
$orm->handle('orders')
    ->where({status => {'!=' => 'void'}})
    ->group_by('customer_id')
    ->fields({customer_id => 'customer_id', n => sql('COUNT(*)'), total => sql('SUM(amount)')})
    ->having(sql('COUNT(*) > ?', 2))
    ->order_by({-desc => 'total'})->limit(10)
    ->all;
```

- `group_by` and `having` are ordinary modifiers that clone and extend. The
  builder renders them as clauses of one flat `SELECT`. `where` is always
  `WHERE`, `having` always `HAVING`.
- `fields({name => spec, ...})` gives computed rows: no primary key is added,
  and rows are keyed by the names and bypass the lookup table. A handle with
  `group_by` or `having` also yields computed rows. Without named fields it
  selects the grouped fields, each a plain-field column.
- Computed rows are `DBIx::QuickORM::AggregateRow` objects when the row class
  resolved for the source (section 11.1, without the handle level) is
  defined, and hashrefs when it is undef. A handle `row_class` replaces
  either, as for query rows. An aggregate row holds the ORM, the source, the
  column records, and the row data. A handle blesses the rows it builds
  directly while AggregateRow's `new`, `init`, and HashBase init hooks are as
  shipped, otherwise it calls `new`. `field` reads a column straight from its record and the row data
  while the class keeps AggregateRow's read methods. `field(s)`, `raw_field(s)`, and
  `inflated_field(s)` read as for other rows, inflating through each column's
  record, through the row role's inflation cache and its immutable, inflate,
  or clone rule. No primary key: `update`, `delete`, `refresh`, and `is_canon` croak,
  and it is never ingested or cached.
- `$agg_row->follow_fk($other_table, link => {column => 'target_field'})`:
  without `link`, the one column whose foreign key points at `$other_table`
  (none or several croak). The handle is single when the target is a primary
  or unique key, else multi. A NULL value matches nothing. It shares the ORM's
  private handle construction with `follow_fk`. There is no `from`: each
  column carries its own keys.
- The column spec (`RULINGS.md`, 2026-11-23):
  - `name => 'field'` (`'alias.field'` on joins): the field, shorthand for
    `like => 'field'`.
  - `name => sql(...)`: a raw expression, with no type and no foreign key.
    `name => \"SQL"` is shorthand for `name => sql("SQL")`, in `fields` only:
    insert and update values do not take it (`\1` and `\0` are JSON).
  - `name => [func, field]`: `FUNC(field)`, the field quoted through the
    dialect. `func` must match `/^\w+$/` (it is written into the SQL) and the
    field must exist, or be `*` (unquoted, no type or foreign key). An implicit `like => field` only when `func` is in the
    like-preserving set (case-insensitive).
  - `name => {sql => sql(...) | agg => [func, field], type => 'Name'|'+Class',
    db_type => '...', fk => 'table' | [table, field] | {table => field},
    like => 'field'}`: exactly one of `sql`/`agg`. `like` copies the field's
    facts: its whole map record (`orm_type`, `db_type`, `type`, `size`,
    `affinity`, because types read `type` and `size` too) and its single-field
    foreign keys. With `like`, nothing comes from the `agg` field. Explicit
    `type`/`db_type`/`fk` replace what `like` or `agg` implied. An explicit
    `db_type` brings the `type`, `size`, and `affinity` the dialect derives
    from it, and keeps the implied `orm_type`. `fk` is single-field: a table
    name means its single-field primary key (croaks if it is not one field).
    The target table and field must exist.
- The like-preserving set starts as `min` and `max`, a starting set the owner
  may extend, not a ruling that only these qualify. The ORM argument
  `like_aggregates => [...]` adds to it (also through the DSL's `override`).
- The Handle normalizes the spec once into one synthetic field record per
  column (`expr`, the field facts, `fk => {table => [{column => field}]}`).
  The builder, the results step, and the rows read only that record. On a
  query source no field is known, so names pass unchecked and carry no facts.
- `having` names grouped fields or computed fields, or takes a `sql()`
  expression. A computed field's name is sent as written where the dialect's
  `having_uses_alias` is true (MySQL, MariaDB: the server then computes the
  aggregate once). Elsewhere the SQL builder writes the field's SQL and binds
  in its place, an `sql()` column in parentheses: PostgreSQL rejects output
  names in `HAVING`, and SQLite lets a same-named table column win over one
  (`RULINGS.md`, "having names computed columns on every database").
- SQLite binds untyped values as text, which never equals an aggregate's
  number, so a bound number in `having` matches nothing there. Write the
  number into the SQL or cast it (documented).
- Works over table and join handles. Aggregating an aggregate needs a query
  source. Insert and primary-key delegations croak on a handle with
  `group_by` or `having`, and so does `count` (a grouped count is
  `fields({n => sql('COUNT(*)')})`).

### 10.9 Temporary tables and views

```perl
my $t = $orm->temp_table(sub { column 'id' => {db_type => 'integer', primary_key => 1} }, name => $n);   # :temp, or $_[0]->add_column(...)
my $c = $orm->temp_table($handle_or_bound_select, pk => ['id']);   # CREATE ... AS SELECT
my $v = $orm->temp_view($handle_or_sql, pk => ['id']);
my $k = $handle->temp_table(pk => ['id']);   # kept on the handle; also temp_view
my @names = $orm->temp_tables;  $orm->temp($name)->drop;
```

- The source is positional, `name` and `pk` named options (`RULINGS.md`,
  "Required arguments are positional, optional ones are named").
  `temp_table` takes a block (a `SchemaBuilder::Table::Temp`, built when it
  returns, run through `DSL->_temp_building` so the `:temp` keywords find the
  builder in `$BUILDING`, and a returned handle or bound `SELECT` is its
  `fill`),
  nothing (the builder is returned), `\$create_sql` (a whole `CREATE`,
  `name` then required), or a handle or `\[$select_sql, @binds]`
  (`CREATE TEMPORARY TABLE ... AS` the query, with real binds, `pk`
  declaring the key the database does not copy). The builder's `fill`
  (a handle or bound `SELECT`) adds an `INSERT ... SELECT` after the
  `CREATE`: from a handle into its selected fields by name (a join, or a
  query handle without fields, croaks), from bound SQL by position.
  `temp_view` takes `\$sql`,
  `\[$sql, @binds]`, or any handle. The default name is
  `qorm_tmp_<counter>_<hex>`, the counter never repeating in the process. A
  name already in the map croaks, and nothing beyond the map is checked.
- From a handle, a row class it set (`row_class`, `data_only`, `bare`)
  becomes the new table's or view's, and a background mode croaks, pointing
  to `sync` (a modifier that clears the mode). `no_cache` does not matter.
- A handle's `temp_table` and `temp_view` keep what they make, in a slot a
  clone never copies and `clear` leaves alone. A call without arguments
  returns the kept object, live or not, so code never silently works on a
  different table. Arguments croak while the kept one is live and replace it
  once it is not. `rebuild => 1` makes it again with the first call's
  options, croaking while it is live, with nothing kept, or with other
  options. A temp source made this way says in its errors how to get a new one.
- The dialect writes the DDL: `CREATE TEMPORARY TABLE` / `VIEW` in the base,
  with hooks only where SQL differs (identity, generated columns, MySQL's
  indexes inside the `CREATE`, `DROP TEMPORARY TABLE`, DuckDB's temporary
  sequences, SQLite's identity triggers). On SQLite an identity column that is
  not the rowid alias gets an `AUTOINCREMENT` helper table
  (`<table>_<column>_seq_<h>`) and an `AFTER INSERT` trigger that sets the column
  from the helper's next rowid when it is NULL, so numbers are never reused.
  `<h>` is the first 8 hex digits of the SHA-1 of the table and column names
  joined by a NUL byte, so `run.x_ord` and `run_x.ord` get different names.
  DuckDB's identity sequences are named `<table>_<column>_seq_<h>` the same way.
  SQLite's `RETURNING` reports the row before that trigger runs, so the
  column's field has `db_fills_after_insert`, inserts leave it out of
  `RETURNING`, and the row fetches it on first read. The created object
  is read back with the dialect's `scan_temp` (the scan queries narrowed to
  one temporary name, MySQL's `SHOW COLUMNS` / `SHOW INDEX`), then adjusted
  with only what concerns it: autotyping, the builder's column `type`,
  `row_class`, and `references` and `foreign_keys` (map-only links, so actions
  croak in the builder), a view's `pk`, then key types and passthrough.
  ORM-wide `types`, `omit`, `row_namespace` and the like do not apply.
- A column's type: a `db_type` string, else a hash keyed by dialect
  (the dialect's `db_type_keys`: its own name, then `any_mysql` for the MySQL
  family, then `any`. `mysql` is MySQL's alone), else the type's
  `db_type_for($dialect)`, else croak. An enum column is `text` with a check
  (the dialect's `enum_column` with `temp => 1`), except the MySQL family's
  inline `ENUM`: a named type would outlive the table.
- `references` are links in the map only. No SQL foreign key is written.
- A view holds no placeholders, so `temp_view` writes each bind in as a
  literal: the dialect's `quote_literal`, or its `quote_binary` for binary values
  (the MySQL family, without temporary views, croaks there).
- The Connection records each one's kind, its drop statements, the level
  that created it, and the level that dropped it while that level is open.
  The behavior is the same everywhere: a rollback ends what its levels created
  and restores what they dropped, a savepoint commit hands both to its
  parent, and the outermost commit makes drops final. Where the dialect's
  `temp_ddl_transactional` is false (the MySQL family) the Connection drops
  a rolled-back creation itself and holds drops back until the outermost
  commit. An unknown outcome ends everything the lost levels touched, with a
  best-effort drop. A name dropped in an open transaction cannot be reused
  until it ends, on every backend.
- When one ends: its map entry, its lookup table rows, and the Connection's
  statements, find keys, and default fields for it go, and its name is kept
  with the reason (`temp_gone`) for the "not in the database map" errors. The
  ORM caches no table source or field record for a temporary name.
- What the ORM hands out is a `Source::Table::Temp`: a table source over
  the temporary object, so `$orm->handle($temp)` works. It holds the ORM,
  the name, the map record it was made for, and its Connection weakly. Its
  identity is that record: a newer table with the same name has a new one,
  and a rollback restoring a drop puts the same one back. It croaks before
  use (`pk`, `select_fields`, `from_sql`, `handle`, `drop`) once the record
  is gone or the name points at a newer one, so a stale handle never reads
  another table. The ORM builds one, uncached, for every handle over a
  temporary name. `Source::Join` checks its temporary components the same
  way. Plain tables pay nothing.
- No drop in `DESTROY`. The Connection's record keeps the object reachable
  through `temp_tables` and `temp`, until a drop, a rollback, or the
  Connection ending (a forked child's new Connection has none).
- The builders live under `SchemaBuilder::`, and the dialect methods have
  general names (`create_table_sql`, `create_table_as_sql`,
  `create_view_sql`, `drop_sql`, `insert_select_sql`). `create_table_sql`
  writes ordinary tables too (section 10.10). The others take `temp => 1`,
  croaking without it.
- `aside` and `forked` croak on a handle reading a temporary table or view:
  their second connection cannot see it. A query source's SQL is not looked
  into.
- MySQL and MariaDB have no temporary views: `temp_view` croaks. Dropping a
  temporary table a temporary view reads passes the database's behavior
  through (PostgreSQL refuses, SQLite and DuckDB leave a broken view).

### 10.10 Schema building

Writing a database's tables in code, and creating them or getting their SQL.
`RULINGS.md` ("Schema building" and the 2026-11-30 entries after it) and
`AI_DOCS/2026-11-29-schema-building.md` hold the rulings. Where they
differ, `RULINGS.md` wins.

- A table or view (in a table class, or in the `orm` block) gives a `schema`
  block (`column` with column keywords in a block or as a hashref,
  table-level constraint keywords taking a target then options, the builder
  also as the block's argument) or `schema_sql` calls (`dialect => $sql`
  pairs with `depends`, each call's `depends` for its own dialects), inside
  its sub or, for a `schema` block, as its value: `table NAME => schema {
  ... }`. `schema` decides by calling context: used as a value it returns a
  `DBIx::QuickORM::DSL::Schema` holding the block, and in void context it
  attaches to the block running (the `orm` block, or a table's or view's
  sub). The DSL calls every block and sub in void context. A `schema`
  block's code is stashed when it is declared, and its keywords removed
  with the table's: the block's calls stay bound to them. It runs
  only when `DSL->table_schema` needs it, with `$BUILDING` set to a `schema`
  block, once, and its spec is kept. Startup never runs it.
- The ORM class's `build_sql(dialect => $name, version => $v, tables => [...])`
  writes the SQL with no database, through `Dialect->for_name` (no version:
  the newest server). `build_schema(%connection)` runs it on a handle.
  `new(build_schema => 1)` (alias `deploy`) hands `DBIx::QuickORM`'s `init` a
  private code ref that runs it on the connector's first handle, then connects
  on that handle with a rescan. Each assumes nothing exists, croaks on the
  first failure, and uses no transaction. Running the statements empties the
  scan cache.
- `Process::BuildSchema` (the first Process module) orders the tables: a
  table after the tables its foreign keys name, raw SQL after its `depends`.
  When none is ready, one stuck builder table takes its keys to the stuck
  tables later, as `ALTER TABLE ... ADD` statements after every table.
  SQLite and DuckDB cannot add a key later, and a cycle of raw SQL tables
  alone cannot, so both croak.
- Schema building's word is column, the ORM's field. The builder
  (`add_column`, alias `add_field`, then `add_index`, `add_unique`,
  `add_check`, `add_foreign_key`, `primary_key`, each target then one options
  hashref) keeps a spec of `columns`, `indexes`, `uniques`, `checks`,
  `foreign_keys` (`columns`, `table`, `their_columns`), and `pk`. Column
  options are the DSL's column keywords: `db_type` the SQL type, `type` the
  ORM type. A column given as SQL keeps its name, the SQL being the rest of
  its definition, so the offline map has it (typed by its first word).
- In the DSL, `column` sets `$BUILDING->{column}` while its block runs, the
  column keywords fill it, and `primary_key`, `unique`, `check` (and `type`,
  `row_class`, `enum`) dispatch on the context they run in.
- On an ordinary table `references` (with `on_delete` / `on_update`) and
  `add_foreign_key` write real `FOREIGN KEY`s. DuckDB croaks for foreign key
  actions.
- Per-dialect SQL (`schema_sql`, `view_sql`, and the orm block's
  `schema_header` and `schema_footer`) is `dialect => $sql` pairs, keyed by `Dialect->dialect_keys`
  and parsed by `Dialect->dialect_pairs`. `Process::BuildSchema` picks each
  table's or view's entry across its calls (`_pick_entry`: the exact
  dialect, then `any_mysql`, then `any`). A missing entry croaks for a table
  or view, and an undef one leaves it out, which needs the class to be
  elective (checked when the schema is built, in `ORM->_schema_process`).
- `table_options` (builder method and schema keyword) adds `dialect => $sql`
  entries to the spec's `table_options` list, kept only once called.
  `create_table_sql` on the dialect takes the SQL for its own dialect from
  each entry and appends it after the closing parenthesis, so temporary
  tables share it. As for `schema_footer`, if a dialect has no entry or an
  undef one, nothing is added. A table given by `schema_sql` cannot use
  `table_options`, and the keyword croaks in a table sub.
- `table NAME => sub { elective }` (and `new`'s `elective => \@tables`, unioned across
  table classes, `override`, and `new`) lets a table be absent: `init`'s
  `_drop_absent_elective` drops the per-table arguments naming it, the ORM
  class skips its claim, and a handle on it gets a note from `_absent_note`.
- A view (`view NAME => ...`, in a view class (`:view`) or the `orm` block:
  a table's keywords, and `kind => 'view'` in its spec) gives `view_sql` in
  its `schema` block
  (`SchemaBuilder::View`: entries per call, each with `depends` and
  `columns`), which describes no table. `view_sql` needs a view, and a view's
  schema is `view_sql` only. `ORM->new` croaks when a `view` names a table or
  a `table` a view. Views are created after
  every table, each after the views it reads. What a scan cannot tell about
  a view (its `pk` and the like) stays in its `view` sub.
- Indexes: a column's `indexed` (1, or per-dialect entries) and `add_index`'s
  `dialect` resolve in the dialect's `_dialect_indexes`, inside
  `create_table_sql`, so temporary tables and schema building share it. An
  entry is options merged over the base, undef (skip), or a reference to a
  whole statement (written after the table, even on MySQL, whose generated
  indexes go inside the table, and refused on temporary tables). `using` may
  be a reference to everything after `USING`, unchecked. A failed schema
  build names its statement (`ORM->_run_statements`), so the database
  validates SQL, not the ORM.
- `qorm-generate-sql` (`scripts/`, with Getopt::Yath, its work in
  `Command::GenerateSQL`) prints an ORM class's `build_sql` for a dialect.
  `pretty` lays tables out a line per column (`create_table_sql`), and in the
  string separates `Process::BuildSchema->groups` with blank lines, and puts
  one before each statement that spans lines. Leading key columns get their
  own block (`_pretty_table_body`). Other identity columns stay with the
  rest, in declared order.
- A `schema` block inside the `orm` block (its keywords `setting`,
  `extension`, `schema_header`, and `schema_footer` are in the `:orm` tag,
  and `schema_sql` croaks there: it is a table's or view's raw SQL only) is
  stashed the same way and run by `DSL->orm_schema` into a
  `SchemaBuilder::ORM` spec. Its parts go around the tables: settings,
  extensions, the named enums the tables use, the header, the tables and
  views, then the footer. The header and footer are per dialect, and a
  dialect without an entry skips them.
- Enums: the DSL keeps a registry, namespace (an ORM class) to name to
  values, filled by `enum NAME => [...]` in an `orm` block (for that class) or outside any block. The namespace is
  given, or the nearest package in the caller's name that imported `:orm` or
  isa `DBIx::QuickORM::ORM`, each `require`d first when not in `%INC`. One
  not found waits in a pending list, placed when an ORM next resolves an
  enum, croaking then if still unplaced. No sharing between ORMs and no
  inheritance. `Process::BuildSchema` (given the ORM class as `namespace`)
  resolves a column's `enum` through `DSL->enum_values`: a named one is
  created with the statements before the tables, a one-off is named
  `<table>_enum_N` and created just before its table. The dialect's
  `enum_column` gives the column type (the named type, an inline `ENUM`, or
  `text` plus a table check on SQLite). `ORM->enum_sql` gives the named
  ones alone.
- Offline (`ORM->offline(dialect =>, version =>)`, and `db_map_from_schema`,
  its map): `Process::BuildSchema->map_tables` derives each builder table's
  record (the dialect's `field_facts`, `db_fills` for a default, identity,
  generated column, or the dialect's `rowid_alias`, `db_refuses_value` for a
  generated column, `pk`, sorted `unique` without the key, `fk`). The ORM is
  built with the private `_offline` argument: `init` connects through
  `Connection::Offline` (dialect and map, no scan, no session, settings from
  the shared `_init_settings`), whose `dbh` is a stand-in croaking for any
  method with a stack trace, then runs the usual map setup. Tables and views
  given as SQL are left out, as are tables whose class has no schema: the
  ORM class treats them as elective, and a handle on one gets the offline
  connection's `_gone_note`.
- `view_sql` also takes code returning a handle: it gets an offline ORM of
  the ORM's class (the `types` input) over the map so far, the handle gives
  the `SELECT` (one table, a join, or computed fields, not a query source),
  its binds written in by `inline_binds`, and the view's record joins the
  map, so later views can read it. A column that is one source field keeps
  that field's facts, a column in the entry's `columns` gets its type's, and
  any other croaks.
- Every literal written into SQL, online and offline, goes through the
  dialect's `quote_literal`: DDL defaults, `sql()` binds, settings, enum
  values, and view binds (`inline_binds`). The MySQL family's mirrors
  `mysql_real_escape_string` in Perl (`RULINGS.md`, 2026-11-30).

---

## 11. Rows

### 11.1 Row class resolution

The most specific setting wins, and each level tells "not set" from "set to
undef" with `exists`:

1. The handle: `$h->row_class($class_or_undef)`.
2. The table: `row_class` in the map (from `row_classes`, `row_namespace`,
   a table class, or the DSL).
3. The ORM: `row_class`, default `DBIx::QuickORM::Row`. Undef means hashrefs.

A row is built with
`$class->new(row_data => \%data, orm => $orm, table => $table)`, or blessed
directly when the class's `fast_bless` is true (section 11.2). Nothing
requires the role or the base class. Duck typing is fine, and the ORM does not
check what the constructor does. A row object given to `update_row` or
`refresh_row` must have `set_row_data`: it takes the new row data and is
returned. Every row class named at construction (`row_class`, `row_classes`,
table classes, a `db_map`) is loaded then by the ORM's public
`load_row_class`, unless it already has a `new`. One that cannot be loaded
croaks. A handle's `row_class` loads its class the same way when it is set.

### 11.2 The row role and class

`DBIx::QuickORM::Role::Row` requires `orm`, `table`, `row_data`, and
`set_row_data` (`update`, `refresh`, and a missing-field fetch replace the
row's data), and holds most row logic. `DBIx::QuickORM::Row` is the role
applied to a class.

```perl
my $v  = $row->field($name);                # inflated_field
my @vs = $row->fields(\@names);             # inflated_fields
my $r  = $row->raw_field($name);
my @rs = $row->raw_fields(\@names);
my $i  = $row->inflated_field($name);
my @is = $row->inflated_fields(\@names);
my $pk = $row->pk;                  # {field => value}
$row->update(\%changes, %update_row_options);
$row->cas_update(\%changes, cas => \@fields);
$row->delete;
$row->refresh;
$row->is_canon;
$row->is_in_db;                     # section 6.7
$row->was_deleted;
$row->modify(\%changes);            # rows not in the database
$row->insert;
my $h  = $row->follow_fk($other_table, link => \%link);
my $n  = $row->insert_fk($other_table, %opts, \%fields);        # section 8.5
my $ns = $row->insert_many_fk($other_table, %opts, @fields);
```

- `fast_bless`: false in the role. `DBIx::QuickORM::Row` answers true when the
  class has no `init` and no HashBase init hooks, and its `new` is HashBase's.
  Its rows are then blessed directly, skipping `new`. The ORM takes the answer
  once per row class per ORM.
- Rows in the database change only through `update`, `cas_update`, and
  `delete`. Rows not in it change only through `modify` and `insert` (section
  6.7). No setters and no `save` yet, though a row class written in
  that style is possible.
- `update` stays simple: it follows `enforce_canon`, so a row that is not
  canon (say, one read before the transaction) croaks, and the message points
  at refreshing or `cas_update`. `cas_update` is the explicit compare-and-swap
  write: `update_row` with `cas` on the changed fields (or the given ones) and
  `enforce_canon => 0`. On a match the row takes the new data, on a conflict
  it returns undef and the row is unchanged. It never refreshes
  (`RULINGS.md`). It calls the ORM's `cas_update`, which does the same for any
  row data, a `bare` hashref included: the row data's values (its primary key
  too) are used as stored, as fetched, and only the changes are deflated, so a
  hand-built hashref wraps an inflated value in `inflated()`.
- `update` and `refresh` call the ORM's `update_row` (with `raw => 1`,
  deflating through the field's type first) and `refresh_row` with the row
  itself, which hand it the new row data (section 8).
- Each field reads in two forms (`RULINGS.md`): `raw_field(s)` gives the raw
  value, never inflated, and `inflated_field(s)` inflates through the field's
  `orm_type`, giving the raw value for an untyped field (raw is both forms).
  `field(s)` delegate to `inflated_field(s)` (`field` reads a held field
  directly for a class that keeps the role's `inflated_field` and
  `_inflated_value`, with the same value). No fallback: an undef inflated
  value (a JSON null) stays undef. The plural forms fetch all missing fields
  at once.
- Inflated values are cached per field. A read hands out the cached value
  itself when the type's `inflated_is_immutable_for_cache` is true. Otherwise
  a type whose `inflate_on_each_read` is true is inflated again from the raw
  value for each read, with nothing cached, and any other hands out
  `$type->clone_inflated($cached)`. When the row data is replaced
  by a new hash, cached values are kept for fields whose raw value is
  unchanged (present in both and equal by the lookup table's ingest rule:
  string equality, NULL equal only to NULL) and dropped for the rest.
- Extension is by method override, with no options: a row class changes the
  default form by overriding `field`/`fields`, and the cache policy by
  overriding the private `_inflation_cache` (the cache for the current row
  data, doing the carry-over) and `_inflated_value` (the value handed out:
  the cached original, a fresh inflation, or a clone), the documented override
  points.
- A field missing from the row data is fetched (one `refresh_row` for the
  fields asked for), in either form. If that shows the row changed, the row
  adopts the new canon hash, like `refresh`. A field not in the table, a row
  without a usable primary key, or a row not in the database (vivified,
  deleted, or inserted in a rolled-back transaction) croaks. Reading an omitted field in a loop queries once per row.
  Documented.
- `update`, `cas_update`, `delete`, and `refresh` croak on a row without a
  primary key, and so does `is_canon` on a row in the database.
- `TO_JSON` returns a hashref of the fields in the row data (never fetching).
  NULL stays undef. A typed field's value is what
  `TO_JSON($field, $conn, $raw)` on its type returns for the raw value
  (section 7.1), with the connection looked up once, lazily. An untyped
  field's value is its raw value. The field records come from the private
  `_field_records` (the table's, or an aggregate row's columns, undef with no
  table, so values pass as they are). It never inflates, and `passthrough`
  fields call their type like any other. Apps override `TO_JSON` for another
  form.
- A row with no table (a query-source row, or a computed row given a row
  class) returns its row data's values as they are, in every form: no field
  check, no inflation, and no fetch. Its `pk` is undef, and its `follow_fk`,
  `insert_fk`, and `insert_many_fk` croak.

---

## 12. Async, aside, and forked

A Handle modifier (`->async`, `->aside`, `->forked`)
makes the handle's query pending: `ready` checks it, and `next` or `all` wait
for it. There is one background query per handle, however many iterators
`iter` returns. Collecting through any of them collects for all. When the
result arrives it is ingested like any other (section 10.6).

- **Async** runs on the same handle, PostgreSQL and the MySQL family only.
  While it is pending the Connection is busy: any other use of it, including
  explicit transaction control, croaks until it is collected. Its rows are
  therefore as valid as a synchronous fetch, inside or outside a transaction.
  The one exception is unwinding: when a transaction block throws or a
  transaction object goes out of scope, the pending query is cancelled first
  so the rollback can run (on PostgreSQL the cancel aborts the transaction,
  which the rollback then ends). Two DBD::Pg
  async bugs need workarounds (bucardo/dbdpg#217, #218).
- **Aside** runs an async query on a second handle from the connector, so it
  needs async support (PostgreSQL and the MySQL family only) as well as a
  second connection. **Forked** runs in a child process on its own handle and
  returns rows over `Atomic::Pipe`, so it needs only a second connection. Zstd
  compression is added only if large results show a need.
- Starting an aside or forked query, or collecting one (any read, `ready`
  included), croaks while a transaction is open (`RULINGS.md`), and the query
  stays pending. One started before a transaction may run during it and is
  collected after, ingested like any other. Its rows can be stale if the
  transaction changed the same rows, as any concurrent reader can be. This is
  documented, not prevented.
- Aside and forked need a second connection the backend can share: SQLite
  `:memory:` and DuckDB (exclusive file lock) croak. A dialect fact decides.
  Aside also croaks on any backend without async support (SQLite, DuckDB),
  where forked still runs on a SQLite file.
- With the `dbh` form, `aside` and `forked` croak when requested: the ORM
  cannot open the second connection they need. So do they on a temporary
  table or view (section 10.9).
- `can_async`, `can_aside`, and `can_forked` say whether the mode can run
  here. `maybe_async`, `maybe_aside`, and `maybe_forked` apply it when it can
  and otherwise leave the mode as it was. All six use the same checks as the
  modes themselves. A `maybe_` call always returns a new handle, like any
  modifier, so it croaks in void context and never carries the cached query.
- A pending query is cancelled (async), disconnected (aside), or killed and
  reaped (forked) when the last iterator over it is freed before collection
  (the handle holds one until it is freed or cleared).
- When collection fails (the query failed, or was cancelled by an unwinding
  transaction), the error is stored in the shared query and every iterator
  over it rethrows it on every later read.
- Ported from the first MVP, then reviewed by a complexity auditor for code
  that the lookup table and simpler transactions make unnecessary.

---

## 13. Class-based definition

For larger applications, an ORM can be defined as classes. Tables that need no
customization need nothing. Others go in the `orm` block, or in table classes
of their own, typically those with their own row class.

```perl
package My::ORM;
use DBIx::QuickORM::DSL ':orm';

orm {
    row_class 'My::ORM::Row';
    table audit_log => sub { omit 'payload' };
    table sessions  => sub { type data => 'JSON' };
};

package My::ORM::Users;
use DBIx::QuickORM::DSL qw/:table :row/;   # a table spec and its row class

table users => sub {
    omit qw/bio/;
    type prefs  => 'JSON';
    type legacy => '+My::Type::Legacy';
    fk orgs => {org_ref => 'id'};            # virtual foreign key
};

row {
    parent;                                  # use parent 'DBIx::QuickORM::Row'
};

sub display_name { ... }

my $orm = My::ORM->new(dbh => $dbh);
```

- The DSL exports through `Importer`. `use DBIx::QuickORM::DSL @tags` takes
  the tags `:orm` (the `orm` block's keywords, plus `table`, `view`, and
  their keywords and the schema keywords, for tables and views defined in
  the `orm` block), `:table` and `:view` (`table` or `view`, its keywords,
  and the schema keywords of section 10.10), `:row`, and `:temp` (section
  10.9), which holds no block. Any keyword may also be imported by name. The
  tags and block keywords named decide what the package may give, and what
  it gives decides its role: a table spec, a row class, or both. A package
  registers nothing at import: a combined package becomes its table's row
  class only once its `row` block has run, so one importing `:row` with no
  `row` block leaves the table the default row class. Table and row may also
  live in separate packages. `:orm` with `:table`, `:view`, or `:row`
  croaks.
- `:temp` goes in a `use` of its own, croaking with anything else. It first
  removes every DSL name in the package, so blocks imported and compiled
  before it keep working, and its keywords stay until `no
  DBIx::QuickORM::DSL`, since temp_table callbacks call them at any time.
- Importer's renaming works (`':table', type => {-as => 'col_type'}`). A
  keyword renamed explicitly is installed only under its new name.
- Keywords work only inside their block. Anywhere else they croak.
- `table` and `view` take a name, then optionally a sub (run at once, for
  the table's keywords) or a `schema` block's value. A table class gives
  one. In the `orm` block any number go, recorded under `$orm/$name`
  (`DSL->orm_tables`), and `ORM->_table_ids` puts them before the table
  classes. A name given twice there, or by both the `orm` block and a table
  class, croaks.
- Each block, and a table class's `table` or `view`, unimports its tag's
  keywords when it completes. `no DBIx::QuickORM::DSL`
  (or `no DBIx::QuickORM::DSL @tags`) unimports manually, as cleanup only,
  and may come after the blocks. Removal deletes only names that still hold
  one of the DSL's subs, whatever name they were imported as.
- A block calls its keywords through the globs they were installed in, so a
  trailing `no` does not affect it. The DSL records those globs at import.
  Before running a block, each must still hold the DSL's own sub, or the block
  croaks naming the keyword. A same-named sub compiled before the `no` (Perl
  compiles named subs before any block runs) replaces it there. One compiled
  after the `no` lands in a new glob and is harmless. A row needing such a
  method renames the keyword, lives in its own package, or follows the `no`.
  The import croaks when the package already has a sub where a keyword would
  land.
- **`orm` keywords:** `row_class`, `autotype`, `append_autotype`,
  `auto_omit` (a list of `types => [...]`, `db_types => [...]`),
  `retain_cache`, `tables` (namespace or list of table classes), and
  `override(...)`, which takes any `new` argument except the connection forms.
- **`table` and `view` keywords:** `omit` or `default_fields`, `type`, `fk`,
  `pk` (a view, or a table with no primary key), `elective`, `row_class`
  (redundant in a combined package, and croaks there if it names another
  class), plus `schema` and `schema_sql`. Package names never decide
  behavior: the table's name is `table`'s first argument.
- **`row` keywords:** `with_role` (`DBIx::QuickORM::Role::Row` or a given
  role) and `parent` (`DBIx::QuickORM::Row` or a given class). More only as
  needs appear.
- Table classes are found by a one-level scan of the ORM class's own namespace
  (`My::ORM::*`): each module is loaded and kept when it registered a table
  spec, so other modules there get loaded too (documented). `tables` replaces
  the scan. Row classes are never discovered by the DSL. `row_namespace`
  derives them by name (section 5.3).
- Specs live in a registry inside the DSL module, keyed by package (or
  `$orm/$name` for the `orm` block's tables), not in methods on the
  classes.
- `DBIx::QuickORM::ORM` is the base class `orm` sets up. Its `new` turns the
  specs into `new` arguments. Precedence, low to high: the `orm` block
  (including `override`), its tables and the table classes, arguments to
  `new`.
- Specs are not inherited: `new` croaks, naming the class, when the class
  has no `orm` block of its own (a subclass of an ORM class needs one).

---

## 14. Testing

- Test databases come from `DBIx::QuickDB` through a project helper,
  `DBIx::QuickORM::Test` under `t/lib` (declared in `AGENTS_OVERRIDE.md`).
- The helper runs a test body once per available database: the system servers
  QuickDB can find, SQLite, DuckDB, and every install discovered under
  `~/dbs/<engine>-<version>/bin` (`postgresql`, `mysql`, `mariadb`,
  `percona`). Discovery is live, and unavailable sets skip.
- `~/dbs` is a developer convention only. Nothing under `lib/` may assume it.
- Each set runs in its own child process. `$PATH` is set before loading
  `DBIx::QuickDB`, its drivers, or `Test2::Tools::QuickDB`, which cache
  executable discovery at load time.
- Tests branch on capabilities the dialect reports (savepoints, RETURNING),
  not on backend names.
- DuckDB tests use temporary database files, not `:memory:`.
- Fan-out, memory, and crash cleanup follow `~/projects/Agents/DATABASES.md`.
