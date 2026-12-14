# Reading rows back after writes

Spec for an agent to implement. Agent-facing. The owner settled it in a
decision walk on 2026-12-10 and 2026-12-11. `RULINGS.md` records the rulings:

- "2026-12-11 — read_back is an ordered list of entries" (the model), which
  replaces the call options and fallback of the 2026-12-10 ruling and its
  earlier amendments
- "2026-12-11 — MySQL-family writes read back through one multi-statement
  batch" (the MySQL transport)

Build it on the `update-defaults` branch. It replaces part of what that
branch holds. The owner rewrites the branch history before review, so
intermediate commits need not pass, but the branch head must.

## Background

A write on a database with `RETURNING` for it gets the row back in the same
statement. MySQL and Percona have no `RETURNING`. MariaDB has it for `INSERT`
and `DELETE`, and QuickORM keeps it off for `UPDATE` until MDEV-41113 is
fixed. On those databases the row used to hold only the key after a write.

The write and a `SELECT ... FOR UPDATE` by key, sent as one multi-statement
execute, return the exact stored row in one round trip on MySQL 8.4 and
26.10, Percona 8.4, and MariaDB 11.8, 12.3 and 13.1.

## What the branch has now, and what changes

Keep:

- `as_given` rows are canonical when the key is known (`lookup->store`), and
  a no-key insert returns a copy.
- `_load_written()` reuses `refresh_row()`.
- The MySQL DECIMAL "stored differently" test and its NOTES sentence.
- ARCHITECTURE.md §8.2, rewritten again for the final behavior.

Replace:

- The `as_given` and `load_after_write` constructor settings, their DSL
  keywords, `_write_options()` and its levels, and the precedence docs and
  tests. One setting, `read_back`, takes their place.
- The call-level `as_given` and `load` options. They are removed, and
  `read_back` is the only write option for reading back.
- The croak for an update that sets a key with `sql()` without `RETURNING`.
- `t/unit/QuickORM_write_options.t` and the precedence parts of
  `t/acceptance/AsGivenAndLoad.t`.

## Part 1: the model

### read_back is an ordered list of entries

One option, `read_back => \@entries`, default
`[qw/returning batch as_given/]`. The write uses the first entry that
applies:

- `returning`: applies when the dialect has `RETURNING` for this kind of
  write. The row holds what the database stored, read by the same
  statement.
- `batch`: applies when the connection has the MySQL-family batch and the
  write can use it: not an insert whose key is set with `sql()`, and not an
  update that sets a key with `sql()`. The row holds what the database
  stored, read in one round trip.
- `as_given`: always applies. The key and the plain values given. `sql()`
  values stay absent and load on demand. A SQLite trigger-numbered column
  never takes a given value.
- `load`: applies when there is a key to read by. The whole row by a second
  query by key (`_load_written()`). There is none on a table with no
  primary key, or for an update that sets the key with `sql()` without
  `UPDATE RETURNING`.
- `key_only`: applies when the table has a primary key. The key only, with
  no given values and no read.

When `load` or `key_only` cannot apply: a list given to the write croaks
before the write, at the caller's line, and nothing is written. A table
list that asks for either on a table with no primary key croaks in
`new()`. The default list, and a table list for the `sql()` key update,
fall back to `as_given` quietly, and that update marks the row `key_lost`.

A list given to an insert in void context croaks before the write, since
that insert returns no row. A configured list is skipped there quietly.

`as_given`, `load` and `key_only` are final: nothing after them is ever
reached. Entries that cannot apply are skipped. `as_given` is the implicit
last resort when none applies. Unknown entries, a value that is not an
arrayref, an empty list, or an entry after a final one croak at the
caller's line, through one shared validator.

Reading the key back is a separate, always-on step, not an entry. When the
chosen entry does not bring the key back, the key is read first: by
`RETURNING` its columns where the dialect has it (even under `[as_given]`,
`[load]` or `[key_only]`), else the driver's insert id (MySQL
`AUTO_INCREMENT`, with the batch's `LAST_INSERT_ID()` cross-check). Neither
`as_given` nor `load` can provide a generated key, since `load` selects by
it. An update that sets a key with `sql()` reads its new key with
`RETURNING` where it exists. Otherwise the row is `key_lost` (below).
Nothing turns the step off except writes that
return no row: a void `insert()`, and `insert_many()` in void context or
with `count`.

An insert in void context reads nothing. An update in void context still
reads back, so `$row->update()` keeps the row current.

`_read_back()` resolves the entry on each write by walking the list, with no
cache. The statement-shape cache keys include the resolved entry.

### Where read_back is set

- `new(..., read_back => \@entries)` or
  `{-default => \@entries, $table => \@entries, ...}`. A plain list is
  `-default`. An unknown table croaks unless elective. DSL keyword
  `read_back @entries`: in an `orm` block it sets `-default`, in a table
  block that table. Merged per key in the existing order (`ORM.pm` NOTES).
- The table lists go into the map's table records in `_setup_map()`, as
  `omit` does, and the map holds only those (no prefilled default).
  `-default` is the ORM attribute, and the accessor returns it (the default
  list when not given). The ORM passes it to each Connection in
  `_connect()`, as the Connection's read-only `read_back` attribute.
- Every write takes `read_back` per call: the ORM's `insert()`,
  `insert_fk()`, `update_row()`, `cas_update()` and `find_or_insert()`, the
  row's `insert()`, `update()` and `cas_update()`, and the Connection's
  `insert()` and `update_row()`. `find_or_insert()` applies it only to its
  insert.
- `_read_back()` takes the call's list, else the table record's, else the
  Connection's.
- `$row->load(...)` and `refresh()` are the way to fetch fields after a
  write.

### A key set with sql() that cannot be read back

An update that sets a key field with `sql()`, where neither `RETURNING` nor
the batch can return the new key (the batch selects by key, so it cannot):

- Run the write.
- Remove the row from the lookup table, clear its key fields, and mark it
  non-canonical with the reason. With `debug` on, the mark records the
  location of the user's call, the frame that debug's `caller` slot already
  holds. No call stack is walked for it (owner, 2026-12-11).
- A later fetch, update or delete of that row croaks, naming the reason and,
  with `debug` on, that location. Without `debug` the text says to construct
  the ORM with `debug => 1` to record it, as for the other canon causes.
  Append the location, never rewrite the message.
- Build it on the existing row-state machinery, not beside it: one new
  RowState state next to `deleted` (for example `key_lost`), one
  `canon_reason` text, and the same refusal checks the deleted state uses.
- Where `RETURNING` exists, read the new key back whatever entry applies.
- A `load` given to the call is refused before the write. A configured
  `load` falls back to `as_given`, and the row is marked.
- The plainly written fields may stay in the row data.

On MySQL, an insert that sets a single key field with `sql()` learns the key
from the insert id, which is right for an `AUTO_INCREMENT` field (owner,
review cycle 8):

- The MySQL-family scan records whether each field is `AUTO_INCREMENT`. When
  the map says the key field is not, the insert croaks before writing, at
  the caller's line, whatever the list.
- When the map does not say, the insert is written and the row is marked
  `key_lost` as above, kept out of the lookup table, even when an insert id
  comes back (owner, option 2). A declared schema says it with `identity` on
  the key field.

### Inserts into a table with no primary key

Unchanged: without `RETURNING` the copy holds the values given, `sql()`
fields left out. Reading one croaks with the existing no-key error.

## Part 2: the MySQL-family batch

### When it is used

A dialect capability, for example `supports_write_read_batch()`: false in
`Dialect.pm`, true in `Dialect/MySQL.pm` (MariaDB inherits). `RETURNING`
wins wherever a dialect has it, so MariaDB inserts keep `INSERT ...
RETURNING`, and MariaDB updates use the batch until UPDATE RETURNING is
enabled for it.

### The batch

One helper in `Connection.pm`, used by `insert()` and `update_row()`:

- Autocommit: `BEGIN; <write>; SELECT <fields> FROM t WHERE <key> FOR UPDATE;
  COMMIT`. In a transaction or savepoint: `<write>; SELECT ... FOR UPDATE`.
  The statement cache key includes which form.
- Insert selects by the given key when the caller gave the whole key, else by
  `LAST_INSERT_ID()` for a single AUTO_INCREMENT key. Any other case keeps the
  existing croaks. Croak if the read returns no row.
- Update selects by the new key (the given values, or the old key).
- Prepared with `{mariadb_server_prepare => 0}`, silently.
- Results walked by position (`more_results`). Do not trust `NUM_OF_FIELDS`
  on a reused handle.
- The write's row count detects a miss (cas) and returns undef. The `SELECT`
  still returns the row on a miss, so do not use it for that.
- On any error in the autocommit form: `eval { ROLLBACK }`, then rethrow the
  original error unchanged. Errors stay classified (1062, 1205, 1213).
- The row read goes into the lookup table as a `RETURNING` row does.

### multi_statements

- `new(..., multi_statements => 1 | 0 | 'auto')`, DSL keyword in the `orm`
  block only. Not given means `'auto'` plus a warning.
- Only where the dialect will send a batch: at session start, set
  `$dbh->{mariadb_multi_statements} = 1` and run `SELECT 1; SELECT 2`,
  reading both results. Every new connection (fork, reconnect).
- `1`: either failing croaks: "Multi-statements could not be enabled on this
  connection. DBD::MariaDB 1.23 or later is needed, and some hosts and
  proxies (such as Vitess and PlanetScale) refuse them. Pass
  multi_statements => 0 to DBIx::QuickORM->new() to write without them,
  skipping the 'batch' entry of read_back." with the driver error appended.
- `0`: never set or probed. The `batch` entry never applies.
- `'auto'`: multi-statements are used when the probe passes. When it fails,
  the `batch` entry quietly does not apply. Not given: the same as
  `'auto'`, but a failed probe warns once per ORM object, naming the reason
  and both ways to silence it (`0`, or `'auto'`).
- Behavior may change between connections under `'auto'`. Document it.

### Session settings

`init_session()` in `Dialect/MySQL.pm` already sends `SET NAMES utf8mb4,
time_zone = ...`. Append to the same statement:
`sql_mode = CONCAT_WS(',', NULLIF(@@session.sql_mode, ''),
'NO_AUTO_VALUE_ON_ZERO')`. Check it with an empty `sql_mode` on all six
servers. Document that 0 is an ordinary key value on every dialect.

### Other changes in this part

- `dist.ini`: DBD::MariaDB 1.23 under RuntimeSuggests and DevelopRequires.
- `$h->delete(mark_deleted => 1)`: delete by the selected keys, in chunks
  under the bind limit, instead of repeating the `WHERE`.
- `Dialect/MariaDB.pm`: 1020 maps to `serialization_failure`, with a row in
  its codes table.
- Raw-SQL docs (`sql()`, `where` text, raw `select()`/`bulk_write()`): text
  interpolated there can stack statements on MySQL-family databases. Bound
  values cannot.

## Out of scope

- `insert_many()` reading rows back (MySQL does not promise consecutive ids).
- Per-operation lists such as `{insert => ..., update => ...}`.
- Handle-level `$h->update`, which returns no rows.

## Documentation

- DBIx::QuickORM::Manual::ReadBack holds the whole `read_back` explanation,
  moved from the CONSTRUCTION entry and the write methods (owner, review
  cycle 8). Every place `read_back` can be set has one short description
  and a link to it. The CONSTRUCTION entry is the owner's own paragraphs.
- CONSTRUCTION `=head2` entries for `read_back` and
  `multi_statements` (2026-12-10 CONSTRUCTION ruling), with examples. The
  `multi_statements` entry lists the reasons to turn it off: hosts and
  proxies that refuse multi-statements, DBD::MariaDB before 1.23, frequent
  writes whose rows are never read, large rows, and site policy.
- `read_back` on every write, and the CONSTRUCTION entry: the entries, the
  order, the skip rule, `as_given` as the last resort, and `load` croaking
  on a keyless table, the final entries, and the key read as a separate step
  that only a write returning no row skips. Show the `sql()` key case.
- `Manual/Dialects.pm`: `cas_update()` with `read_back => ['load']` skips
  the batch, so a miss takes no lock and a hit reads by a second query.
- The trigger caveat: tables with `AFTER` triggers on PostgreSQL or SQLite
  can use `read_back => ['load']` for the row as stored.
- DSL keywords, `Manual/Dialects.pm` (the batch, `NO_AUTO_VALUE_ON_ZERO`,
  1020), ARCHITECTURE.md §8.2, `Changes` (final behavior only, one sentence
  per bullet). Every new code block gets a copy in `t/acceptance/examples/`.

## Testing

- Unit, no database: `read_back` validation, merge and per-table
  lookup.
- Every dialect through `do_for_all_dbs`, with query counts
  (`DBIx::QuickORM::Test::on_execute`), one test per rule: the default list
  per database family, each entry's result, order (an earlier applicable
  entry wins), skipping (`returning` on MySQL, `batch` with
  `multi_statements => 0`), `as_given` as the last resort, `load` croaking
  with no key (keyless table, key lost), the key always read for generated
  keys under every entry (`key_only` included, without a best path), a list
  with an entry after a final one croaking at the caller's line, call over table over default, the pass-through
  from the row, `find_or_insert()` and `insert_fk()` to the ORM to the
  Connection, bad values croaking at the caller's line, the removed options
  croaking as unknown, and void context.
- MySQL family: `cas_update()` with `['load']` inside a transaction takes no
  lock on a miss (checked by the SQL sent).
- MySQL family:
  - one execute per write with the batch, and its SQL shape checked with
    `on_execute`: `BEGIN`, the write, `SELECT ... FOR UPDATE`, `COMMIT` in
    autocommit, and the write plus `SELECT ... FOR UPDATE` in a transaction
  - one deterministic lock test with two sessions and no hook in QuickORM:
    session A sends the batch form inside a transaction, and session B's
    update of that row times out on the lock
  - no open transaction after an error
  - a given key on an AUTO_INCREMENT column (never `LAST_INSERT_ID()`)
  - a given 0 stored as 0
  - UUID and compound keys
  - a cas miss, and a cas hit that changes the key
  - a handle with server-side prepare on
  - `multi_statements` 1, 0, `'auto'` and not given (use a handle with the
    attribute unsupported or the probe failing, by mocking where a real
    server cannot)
  - `mark_deleted`: the DELETE's `WHERE` lists the selected keys, not the
    original condition (checked with `on_execute`)
  - MariaDB 1020 retried by `txn(retry => ...)`
- The `sql()` key case: the row's key is cleared, and a later fetch croaks
  with the reason and the location.
- No test-only hooks in production code. Races inside one QuickORM call are
  covered by the SQL QuickORM sends, and the research scripts cover the
  database's locking.
