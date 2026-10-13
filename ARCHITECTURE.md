# ARCHITECTURE.md

Authoritative design for the `DBIx::QuickORM` rewrite, MVP stage. Where this
file and any other project document disagree, this file wins; flag the
conflict instead of silently picking one.

Status: decisions the owner has made are stated as rules. Questions that come
up are listed in `PLAN.md` under "Open decisions". Work that is out of the MVP
lives in `PLAN.md` under "Possible post-MVP". Recorded rulings live in
`RULINGS.md`.

The `old*/` trees are prior art only. They define no behavior here.

---

## 1. MVP scope

In:

- `DBIx::QuickORM->new(%args)` or `->new(\%args)` connects and scans the live
  database into an internal map. The database is the source of truth.
- Handles over a source, `find`, `where`, `one`, `iter`, `data_only`.
- Rows with get/set of fields, staged versus stored state, raw versus
  inflated form, dirty tracking, and writes back to the database: insert,
  update, delete.
- Inflation and deflation through types, with JSON, UUID, and DateTime built
  in.
- Transactions, nested through savepoints.
- Optional row identity: dedup and cache.
- Backends: PostgreSQL, MySQL, MariaDB, SQLite, DuckDB.

Not in, but designed for: async, aside, and forked queries. Row management and
transaction management must not need a rewrite to add them (section 11).

---

## 2. Toolchain and dependencies

- Build: Dist::Zilla, following `~/projects/Agents/DZIL_GUIDE.md`.
- Objects: `Object::HashBase`.
- Roles: `Role::Tiny`. Classes compose roles with `with` after their
  `Object::HashBase` import; the two coexist without conflict.
- Database access: `DBI`.
- SQL building: a standard builder interface (section 6.2). The default
  implementation uses `SQL::Abstract` 2.x; alternates plug in without
  changes to the rest of the ORM.
- Drivers: `DBD::Pg`, `DBD::MariaDB` (the only MySQL-family driver; see
  `RULINGS.md`), `DBD::SQLite`, `DBD::DuckDB`.
- Tests: `Test2::V0`, `DBIx::QuickDB` and `Test2::Tools::QuickDB` for
  throwaway databases (section 12).

Prerequisite tiers, following the old3 distribution:

- Runtime requires: `DBI`, `Object::HashBase`, `Role::Tiny`, `SQL::Abstract`
  2.000001+, `DBD::SQLite` 1.70+ (RETURNING), so one backend always works;
  for the built-in types, `Cpanel::JSON::XS`, `UUID`, `DateTime`, and
  `DateTime::Format::SQLite`.
- Runtime suggests and develop requires: `DBD::Pg`, `DBD::MariaDB`,
  `DBD::DuckDB`, `DateTime::Format::Pg`, `DateTime::Format::MySQL`.
- Test requires: `Test2::V0`, `Test2::Tools::QuickDB`.

Perl floor, signatures, POD layout, and test layout are declared in
`AGENTS_OVERRIDE.md`.

---

## 3. Modules

Initial layout. It may change once code exists; keep it small.

| Module | Job |
|---|---|
| `DBIx::QuickORM` | The ORM object: connection, map, transaction state, row identity, handle factory. |
| `DBIx::QuickORM::Dialect` | Base for per-backend facts and SQL: scan queries, transaction and savepoint SQL, RETURNING support, bind attributes. |
| `DBIx::QuickORM::Dialect::{PostgreSQL,MySQL,MariaDB,SQLite,DuckDB}` | One per backend. MySQL and MariaDB share code where they behave the same. |
| `DBIx::QuickORM::Map` | The database map: one object, plain data. |
| `DBIx::QuickORM::Role::Source` | What a handle reads from: SQL for `FROM`, primary key, columns. |
| `DBIx::QuickORM::Source::Table` | A table: its name and the map, answering from the map. |
| `DBIx::QuickORM::Source::Query` | A subquery: its SQL; no primary key. |
| `DBIx::QuickORM::Handle` | Query construction and execution. |
| `DBIx::QuickORM::Iterator` | Row iteration for `iter`. |
| `DBIx::QuickORM::Row` | Default row class. |
| `DBIx::QuickORM::Txn` | Transaction and savepoint object. |
| `DBIx::QuickORM::Role::SQLBuilder` | The standard SQL builder interface. |
| `DBIx::QuickORM::SQLBuilder::SQLAbstract` | The default builder, over `SQL::Abstract` 2.x. |
| `DBIx::QuickORM::Role::Type` | Type interface. |
| `DBIx::QuickORM::Type::{JSON,UUID,DateTime}` | Built-in types. |
| `DBIx::QuickORM::Role::RowIdentity` | Row identity interface. |
| `DBIx::QuickORM::RowIdentity` | The built-in identity implementation (all modes). |


---

## 4. Construction and connection

### 4.1 Arguments

`new` accepts a flat list or one hashref. Exactly one connection form:

- `connect => sub { ... }`: returns a new handle on every call and must never
  return a cached one (documented, not detectable).
- `dbh => $dbh`: a ready handle. The ORM cannot make another, so reconnect,
  aside, and forked are unavailable and croak when requested.
- `dsn`, `user`, `pass`, optional `attrs`.

Mixing forms croaks. Unknown arguments croak.

Other MVP arguments: `row_identity` (section 10), `types` (section 9), and
`sql_builder` (section 6.2).

### 4.2 One connector

All three forms reduce to one internal connector the ORM calls when it needs a
handle. `dsn` credentials become a connector over `DBI->connect`; `connect` is
used as given; `dbh` becomes a connector that returns that handle once and
croaks on any later call. Nothing else in the code branches on which form was
used.

### 4.3 Handle checks

Run once on every new handle, whatever form produced it:

- `RaiseError` must be on. Credentials force it on; a handle from `dbh` or
  `connect` with it off croaks. `PrintError` is turned off and
  `AutoInactiveDestroy` on.
- The handle's driver name is looked up in one table of supported drivers.
  Anything absent croaks naming the supported drivers. No DSN parsing.
- The dialect is chosen in the same step. For the MySQL family it comes from
  the server version, never the driver: MySQL versus MariaDB is a server
  fact. Percona and MySQL Community are not split.

### 4.4 Current namespace

The map describes one namespace, taken from the live connection:

- PostgreSQL and DuckDB: `current_schema()`.
- MySQL and MariaDB: `DATABASE()`. When it is NULL, croak: no database is
  selected. Pick the database in the DSN.
- SQLite: `main`. Attached databases and `temp` are excluded.

Catalog queries always use the live selection, never a configured name.

### 4.5 Fork safety

The ORM records the pid that opened its handle. Any database use from another
pid croaks; a child must build its own ORM. `AutoInactiveDestroy` (section
4.3) keeps a child from closing the parent's session when the inherited handle
is destroyed. A transaction object destroyed in another pid issues no SQL.

### 4.6 Ownership

Every object can say which ORM it belongs to, so objects from two ORMs are
never mixed by accident.

| Object | Links to |
|---|---|
| Source | `orm` |
| Handle | `orm`, `source` |
| Row | `orm`, `source`, `handle` (the handle that built it) |
| Transaction | `orm` |

- The database handle is reached only through the ORM: `$h->dbh` and
  `$row->dbh` ask `$orm->dbh`. Handles and rows never keep their own copy,
  since the ORM may replace its handle (reconnect, fork).
- Links are strong, so a row keeps its ORM alive. In `retain` mode the ORM
  holds rows that hold the ORM, so both live until `clear`; that is what
  `retain` means. An ORM dropped in `retain` mode without `clear` is never
  freed and keeps its connection open; this is documented, and callers clear
  first. The weak modes form no cycle.
- Any method that receives an object belonging to an ORM checks that it is
  the same ORM (by reference identity) and croaks naming both otherwise. Two
  ORMs on the same database are still different ORMs. In the MVP that covers
  `handle($source)`.
- A row identity object serves one ORM. Passing `row_identity => $obj` that
  already serves another ORM croaks in `new`.
- Under dedup, a row keeps the handle that first built it; a later fetch
  through another handle does not change it.
- Copying a row into another ORM is post-MVP and will be an explicit method;
  the ownership check is what keeps it explicit.

---

## 5. The map

Built once in `new` by the dialect's scan. One object holding plain data (see
`RULINGS.md`, "The database map is one object"). No table, column, or link
objects.

Map data:

```perl
{
    tables => {
        orders => {
            columns => [    # defined column order
                {name => 'id',   db_type => 'uuid'},
                {name => 'note', db_type => 'text'},
            ],
            primary_key => ['id'],    # ordered; [] when none
        },
    },
}
```

The constructor derives a per-table column-name index. Nothing else is stored.

`db_type` is the full declared form: PostgreSQL `format_type()`
(`character varying(255)`, `integer[]`), MySQL-family `COLUMN_TYPE`
(`int(11) unsigned`), SQLite as declared, DuckDB `data_type`
(`DECIMAL(18,3)`). Length, precision, unsigned, and array markers cannot be
recovered later from a bare name. It describes only the backend scanned.

Rules:

- Tables only. Views are post-MVP.
- Names are kept exactly as the database reports them. Lookups are exact and
  case-sensitive.
- Every name check tests definedness and length, never truth: a table or
  column named `0` works.
- System objects are excluded: `sqlite_*`, PostgreSQL `pg_catalog` and
  `information_schema`, MySQL-family system databases, DuckDB internal
  schemas.
- Scans sweep the whole namespace in a fixed number of queries per kind of
  metadata and group rows in Perl, not one query per table. Slurp each result
  before the next query.
- SQLite columns come from `pragma_table_xinfo`; `pragma_table_info` omits
  generated columns.
- DuckDB columns and keys come from `duckdb_columns()` and
  `duckdb_constraints()`, scoped to `current_schema()`. Lateral pragma joins
  do not parse on DuckDB.

---

## 6. Handles

### 6.1 Interface

```perl
my $h   = $orm->handle($table_name);
my $h   = $orm->handle(\$subquery);
my $h   = $orm->handle($source);
my $src = $orm->source($table_name);
my $row = $h->find($pk_value);
my $row = $h->insert(\%fields);
my $h2  = $h->where(%params);
my $row = $h->one;
my $it  = $h->iter;
my $hr  = $h->one(data_only => 1);
my $dh  = $h->data_only;             # or ->data_only($bool)
```

- A handle is immutable. `where` returns a new handle; the original is
  unchanged.
- `one` croaks when the query yields more than one row and returns undef for
  none.
- `find` uses the row identity cache when one is active and its entry is
  valid, otherwise it queries by primary key. It takes a scalar for a
  single-column key, or a hashref of column to value for any key; columns that
  do not match the primary key exactly croak.
- `data_only` returns plain hashrefs instead of rows. They bypass row
  construction and row identity. `$h->data_only` returns a new handle whose
  every row-returning method (`find`, `one`, `iter`, `insert`) gives data
  only; `->data_only(0)` turns it back off. A per-call `data_only` argument
  overrides the handle's setting for that call.
- `handle` turns a table name or subquery reference into a source object
  once; everything after that works on the source. Source objects are thin:
  a table source holds its name and the map and stores no schema facts
  (`RULINGS.md`, "The database map is one object").
- A subquery source has no primary key, so its rows cannot be saved,
  refreshed, deleted, or identity-mapped, and `insert` on it croaks.

### 6.2 SQL builder interface

`DBIx::QuickORM::Role::SQLBuilder` is a standard, public interface and the
only path to SQL generation. `DBIx::QuickORM::SQLBuilder::SQLAbstract`, over
`SQL::Abstract` 2.x, is the default and the only implementation the MVP ships.
Any class composing the role can replace it, and replacing it requires no
change to any other `DBIx::QuickORM` module. Nothing outside the
`SQLAbstract` builder may load `SQL::Abstract`, depend on its `where` syntax,
or assume anything about the SQL it produces.

Selection:

```perl
sql_builder => $class_or_obj,    # constructor; default DBIx::QuickORM::SQLBuilder::SQLAbstract
```

A handle takes its builder from the ORM when created and always uses its own
copy, so internals never reach past the handle for it. A public way to set a
different builder on one handle is post-MVP; it needs no internal change.

What the builder does:

- Turns a statement request into SQL and binds: select, insert, update, and
  delete, each against a source, with optional RETURNING columns.
- Quotes identifiers through the dialect, so names like `0` or reserved
  words work.

What it does not do: execute anything, touch `DBI`, build rows, or know about
transactions. The ORM executes the result.

Rules for the interface:

- `where` is opaque. The ORM passes it through untouched; only the builder
  interprets it. A builder documents the `where` syntax it accepts.
- Primary-key criteria travel separately, as column-to-value pairs, and the
  builder ANDs them outermost.
- Each call returns new SQL and a new bind list; no container is reused.
- Each bind carries its column, so the dialect can attach bind attributes per
  column (PostgreSQL `bytea`, for example).
- The builder receives the dialect for quoting and syntax differences.

---

## 7. Rows

### 7.1 Structure

```perl
{
    stored => {                 # as fetched from the database
        raw         => {...},
        inflated    => {...},   # cache, filled on demand
        transaction => [$txn_id, $sp_id, $sp_bits, $ref_to_id, $ref_to_bits],  # stamp, section 8
    },
    staged => {                 # set but not yet written
        raw      => {...},
        inflated => {...},
    },
    ...                         # other keys free for subclasses
}
```

The public `state` parameter names these same two parts. A row also holds its
ORM, source, and handle (section 4.6).

### 7.2 Interface

```perl
my $v  = $row->field($name, %params);
my @vs = $row->fields(\@names, %params);
$row->set_field($name => $value, %params);
$row->set_fields(\%pairs, %params);
$row->save;
$row->update(\%pairs, \%params);    # set_fields then save
$row->delete;
$row->refresh;
```

Getter `state`: `['staged', 'stored']` (default: staged when present,
otherwise stored), `'stored'`, or `'staged'`.

`form`: `'raw'` or `'inflated'`. On a getter, `'inflated'` (the default)
returns the inflated value when the column has a type and the raw value
otherwise; `'raw'` always returns the raw value. On a setter it states which
form the value is, skipping inspection.

### 7.3 Values

- `raw` is authoritative. Writes send `raw`; `inflated` is only a cache.
- New data from the database replaces `stored.raw` and clears
  `stored.inflated`.
- Setting a staged value clears that field's staged `inflated` entry.
- A setter without `form` deflates the value. If the result equals the input
  (a defined-aware string compare; references never match), only `raw` is
  set. Otherwise `raw` gets the deflated value and `inflated` gets the input.
- A type whose deflation is not idempotent (cannot tell whether a value is
  already deflated) declares so. For it, a setter without `form` treats a
  reference as inflated and a plain scalar as raw.
- Deflation runs once, at staging. Its output is the value written.
- Inflation runs on demand from `raw` and fills the cache.

### 7.4 Dirty tracking and writes

- Dirty fields are the keys of `staged.raw`.
- `save` writes the dirty fields of a row that exists in the database, by
  primary key, and moves them out of `staged` on success. A row without a
  complete primary key cannot be saved.
- `$h->insert(\%fields)` stages the fields (deflating them as a setter
  would), writes them, and returns a stored row built through the single
  row-build point. There is no unsaved-row state.
- `$row->delete` deletes by primary key and sets a deleted flag inside
  `stored`, under the stamp, so a rollback revives the row. The row stays in
  row identity, so a revived row is still the one object for its key. Field
  access, `save`, `update`, and `delete` on a deleted row croak.
- Sent values are never copied into `stored`: defaults, generated columns,
  triggers, and `ON UPDATE` can change them. Written fields come back through
  RETURNING where the backend has it for that statement (SQLite, PostgreSQL,
  and DuckDB for all DML; MariaDB for INSERT and DELETE; MySQL never).
  Otherwise they are dropped from `stored`, and the next read or `refresh`
  loads them. No eager refetch, and RETURNING is not widened to observe
  fields that were not written. RETURNING runs before AFTER triggers; that is
  accepted.
- An insert needs its new key to find the row later: from the given fields
  when they hold the whole primary key, otherwise from RETURNING, otherwise
  (MySQL) from `last_insert_id`, which serves only a single auto-increment
  key column. Any other key the database fills in without RETURNING croaks.
- A row whose stamp is stale is handled per section 8.4 before it is written.

---

## 8. Transactions

### 8.1 Interface

```perl
my $txn = $orm->txn;
...;
$txn->commit;      # or $txn->rollback

$orm->txn(sub {
    my $txn = shift;
    ...;
    $txn->commit;  # or $txn->rollback
});
```

- Object form: a transaction that goes out of scope unfinished rolls back and
  warns, naming where it was opened. Perl cannot propagate an exception out of
  `DESTROY`; it would only become an `(in cleanup)` warning anyway.
- Coderef form: a block that returns without commit or rollback rolls back and
  throws. A block that throws rolls back, warns, and rethrows its exception.
- Nested `txn` calls use savepoints. DuckDB has none, so a nested `txn` there
  croaks.
- Savepoint names are unique per ORM (PostgreSQL shadows duplicates and the
  MySQL family errors on them).
- The ORM issues `BEGIN`, `COMMIT`, and `ROLLBACK` as SQL on every backend,
  never `begin_work`. On SQLite `begin_work` defers `BEGIN`, so a savepoint
  becomes the outer transaction and its release commits; DBD::DuckDB breaks
  `begin_work` after a rollback.
- A transaction is marked finished only after the database confirms the
  `COMMIT` or `ROLLBACK`. A failed commit attempts a rollback; if that fails
  too, the outcome is unknown and reported as such.
- Rows never hold a transaction object. They hold the stamp only.
- Transaction control through raw DBI on the ORM's handle is unsupported.

### 8.2 Transaction state

```perl
txn_state => {
    id      => $integer,   # bumped on BEGIN and on rollback
    sp_id   => 0,          # highest savepoint id in this transaction
    sp_bits => \$bits,     # vec string, bit n set when savepoint n rolled back
}
```

```perl
sub increment_txn {
    my $self  = shift;
    my $state = $self->{txn_state} //= {id => 0};

    $state->{id}++;
    $state->{sp_id}   = 0;
    $state->{sp_bits} = \(my $bits = '');    # fresh lexical; \'' would be read-only
}
```

- `increment_txn` runs on `BEGIN` and on rollback, not on commit.
- A new savepoint increments `sp_id` (the first is 1).
- Releasing a savepoint changes nothing.
- Rolling back savepoint `n` sets `vec($$bits, n, 1) = 1`.
- Reconnect, when it exists, is an `increment_txn`.
- The ORM also tracks whether a transaction is open.

### 8.3 Row stamps

A row's `stored.transaction` is captured when the statement that fetched it
executed, not when the row object is built, so an iterator drained after a
rollback yields stale rows.

- Fetched outside a transaction: stamp is undef.
- Fetched inside one: `[$id, $sp_id, $copy_of_bits, \$state_id, $state->{sp_bits}]`.

`stored` is valid when either:

- the stamp is undef and no transaction is open; or
- the stamp's id equals the open transaction's id, and the row's copy of the
  bits equals the live bits for bits 1 through the row's `sp_id`.

Otherwise `stored` is stale.

After commit, with no transaction open, a row whose id matches the committed
transaction and whose bits match up to its `sp_id` has its stamp set to undef.
The bit check matters: data fetched under a rolled-back savepoint must not be
blessed by the outer commit.

Every per-row status flag (deleted, invalid) lives inside `stored`, under the
stamp, so a rollback revives the row.

### 8.4 Using stale rows

A stale `stored` is never used as if current. Reading or writing a stale row
resyncs it by primary key first (one query). `$row->refresh` syncs from the
database on request.

`staged` is unstamped. Staged changes survive a rollback while `stored` is
refetched, and a later `save` writes them without a conflict check.

Rows fetched outside any transaction are never invalidated by the counter.
That is accepted: outside a transaction a row is as current as its last fetch.

The isolation level is the database's. Under READ COMMITTED a valid stamp
means "consistent with this transaction's writes", not "current".

---

## 9. Types

`DBIx::QuickORM::Role::Type` requires `inflate($raw)` and `deflate($value)`
and a flag stating whether deflation is idempotent. Inflation has no such flag;
it always runs from `raw`.

Built in: `DBIx::QuickORM::Type::JSON`, `::UUID`, and `::DateTime`
(`RULINGS.md`). UUID chooses text or 16-byte storage from the column's
declared type. DateTime formats per backend; MySQL `TIME` is a duration, not a
time of day, and time zone offsets must survive a round trip.

Types are attached explicitly in the constructor, never chosen from
`db_type`:

```perl
types => {orders => {data => 'DBIx::QuickORM::Type::JSON', at => $type_obj}},
```

A type is a class name or an object. A table or column absent from the map
croaks. A type is given the column's map record and the dialect, so a
built-in can adapt to the backend.

---

## 10. Row identity

Off by default. One setting:

```perl
row_identity => undef,           # off
row_identity => 'dedup',
row_identity => 'weak',
row_identity => 'retain',
row_identity => $class_or_obj,   # implements DBIx::QuickORM::Role::RowIdentity
```

| Mode | One object per row | `find` trusts memory | References |
|---|---|---|---|
| off | no | no | none |
| `dedup` | yes | no | weak |
| `weak` | yes | yes | weak |
| `retain` | yes | yes | strong, until cleared |

- One built-in class covers the three modes.
- Every row object is built in one place: the step that turns fetched data
  into a row. Identity hooks in there. On a hit, the fetched data replaces the
  existing object's `stored`, its `staged` stays, and the existing object is
  returned.
- Caching implies dedup, so a cached object and a queried copy of the same row
  never diverge.
- Key: table plus the raw primary-key values, length-prefixed so composite
  and binary keys cannot collide. `find` deflates its key values first.
- Freshness comes from the stamp (section 8.3). Rollback never walks the
  store; stale entries resync on use.
- Outside a transaction a cache hit can return old data; `retain` makes that
  more likely. Documented, not prevented.
- Rows without a complete primary key, subquery rows, and `data_only`
  results bypass identity.
- A deleted row keeps its entry. A `find` that hits it with a valid stamp
  returns undef; with a stale stamp it resyncs like any other entry.
- Saving a changed primary key rekeys the entry. When a resync finds no row
  (for example a key change that was rolled back), the row is marked invalid
  and evicted; a later lookup fetches a fresh object.
- `retain` entries leave only through one `clear`, which empties the store.
- In weak modes a row removes its own entry when it is destroyed. A lookup
  that finds an emptied slot treats it as a miss.

---

## 11. Async, aside, and forked: design constraints

Not implemented in the MVP. The MVP must keep these true:

- Results returned by these modes carry an undef stamp and pass through the
  single row-build point. Used inside a transaction, they resync.
- Stamps are captured at statement execution, so a deferred result is never
  mistaken for one fetched under the current state.
- Extra handles come from the one connector (section 4.2). With `dbh`, aside
  and forked croak.
- The pid check (section 4.5) is the fork boundary.
- Each mode croaks when the backend or connection cannot support it.
- All inter-process data, such as results sent from a forked child to the
  parent, goes over `Atomic::Pipe` with zstd compression enabled
  (`Compress::Zstd`). Both become prerequisites when forked lands, not
  before.

---

## 12. Testing

- Test databases come from `DBIx::QuickDB` through a project helper,
  `DBIx::QuickORM::Test` under `t/lib` (declared in `AGENTS_OVERRIDE.md`).
- The helper runs a test body once per available database set: the system
  servers that QuickDB can find, SQLite, DuckDB, and every install discovered
  under `~/dbs/<engine>-<version>/bin` (`postgresql`, `mysql`, `mariadb`,
  `percona`). Discovery is live; adding or removing an install changes the
  next run without an edit. Unavailable sets skip.
- `~/dbs` is a developer convention only. Nothing under `lib/` may assume it.
- Each set runs in its own child process. `$PATH` is set before loading
  `DBIx::QuickDB`, its drivers, or `Test2::Tools::QuickDB`, which cache
  executable discovery at load time.
- Tests branch on backend capabilities the dialect reports (has savepoints,
  has RETURNING), not on backend names.
- DuckDB tests use temporary database files, not `:memory:`.
- Fan-out, memory, and crash cleanup follow `~/projects/Agents/DATABASES.md`.
  The concurrency knob and memory cap get recorded in `AGENTS.md` once the
  suite exists.
