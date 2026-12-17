# RULINGS.md

Decisions this project's owner has already made. A recorded ruling stands
until the owner changes it.

Read this file when a decision is in front of you, not for general context.
When new evidence — a bug report, a pull request, a user request, a changed
constraint — suggests a ruling needs revisiting, flag it for the owner rather
than acting against it. See `~/projects/Agents/AGENTS.md` under "Rulings".

Newest first. Each entry gives the date, what was ruled, and enough evidence
for the next reader to judge whether the situation has changed.

Only decisions that could be raised again belong here — contentious calls,
questions likely to recur, and rulings that may need revisiting when
circumstances change. Routine decisions nobody will ever question stay out.
See `~/projects/Agents/AGENTS.md` under "What earns a place in `RULINGS.md`".

---

## 2026-12-17 — Dialects reached through DBD::ODBC show a full connection

**Ruling: every dialect reached through DBD::ODBC documents a full connection
example with a realistic DSN.** The owner: "Exasol dialect also needs a more
complete example of connecting to it with a proper looking dsn, because of its
specific driver situation a full example is needed." Then: "All DBD::ODBC
dialects need examples of how to use it."

Evidence: SQL Server and Exasol are the only dialects reached through
DBD::ODBC, on this branch and on master. Each needs a driver that is not on
CPAN, and keywords of its own in the DSN. The keywords were checked against
the installed drivers and the docker servers: Exasol's `EXAHOST` takes the
SHA-256 fingerprint of the server's certificate in hex, and Microsoft's driver
18 refuses a self-signed certificate under `Encrypt=yes` unless
`TrustServerCertificate=yes` is given.

---

## 2026-12-17 — Upsert races measured on Oracle and SQL Server at their stricter levels

**Ruling: measure the race at Oracle `SERIALIZABLE` and at SQL Server
`SNAPSHOT` and `SERIALIZABLE`, document the results per database, and test the
measured cases where practical.** The owner chose "a".

Evidence, from docker, with another session inserting the row between the
read and the insert, and with two processes upserting the same 20 keys:

- Oracle `SERIALIZABLE`: the unique key error (ORA-00001). When the rows
  already exist, without a retry, one of 20 upserts died with ORA-08177, a
  `serialization_failure`. Inside `txn(retry => 10)`, every upsert
  succeeded.
- SQL Server `SNAPSHOT`: the unique key error.
- SQL Server `SERIALIZABLE`: the locked read takes a key-range lock, so the
  other session's insert waits for the transaction (it timed out after 3
  seconds in the probe), and the upsert succeeds.
- Two processes upserting new keys hit no error at any of these levels.

Implementer choices, not owner rulings: the shared test helper's `race_at`
option runs the staged race inside `txn()` at a level. Oracle tests
`SERIALIZABLE`, and a staged ORA-08177 with its retry. SQL Server tests
`SNAPSHOT`. SQL Server `SERIALIZABLE` is not tested, since the other session
blocks, and a test would need a lock timeout set per database.

---

## 2026-12-17 — Callers retry colliding Exasol upserts

**Ruling: users wrap concurrent upserts on Exasol in `txn(retry => $n)`
themselves. The ORM does not wrap them.** The owner chose "c".

Evidence: two processes upserted the same 20 new keys. Without a retry, they
got 4 transaction collisions (SQLSTATE 40001, `serialization_failure`). Inside
`txn(retry => 10)`, every upsert succeeded.

---

## 2026-12-17 — A txn() level under 'server' on Firebird sets it, then resets to snapshot

**Ruling: keep the current behavior. Under `isolation => 'server'`, a `txn()`
that names a level other than `repeatable read` sets that level with
`fb_set_tx_param()`, and the session returns to `snapshot` after it. This
replaces the user's other transaction parameters. The ORM does not guard
against it.** Asked about this case after the ruling below, the owner chose
"A": "A. We can document the behavior and issues, but we will not add
complicated protection logic."

Evidence: `_init_session()` records `REPEATABLE READ` as the session's level
and baseline under `'server'`, since a new handle starts at `snapshot`. A
`txn()` at another level differs from it, so `_root_begin()` sets the level and
`_after_root()` returns the session to the baseline. A `txn()` at `repeatable
read` sets nothing. The Firebird POD says this, and says the caller can set
other parameters again after such a transaction.

---

## 2026-12-17 — Under 'server', the ORM leaves Firebird's transaction parameters alone

**Ruling: keep the documented behavior. Setting a level with
`fb_set_tx_param()` replaces all of the handle's transaction parameters.
`isolation => 'server'` is the way to manage them yourself: under it, the ORM
never calls `fb_set_tx_param()`, on connecting, at the start of a transaction,
or after one, unless a `txn()` names a level other than `repeatable read`
(see "A txn() level under 'server' on Firebird sets it, then resets to
snapshot" above).** Asked whether the ORM should keep a user's other
transaction parameters when it sets a level, the owner chose "c".

Evidence: DBD::Firebird 1.68 has no way to change one transaction parameter.
`fb_set_tx_param()` replaces the whole set. A docker test sets read committed
and a 7 second lock timeout on the handle in `connect`, runs committed, rolled
back, and nested transactions under `'server'`, and reads both settings back
from `MON$TRANSACTIONS` each time. `set_driver_isolation()` is never called.

Choices of the coordinator and the implementer, not owner rulings:

- The docs say that a call to `fb_set_tx_param()` of the user's own changes
  the level without the ORM knowing, unless the ORM runs under `'server'` and
  no `txn()` gives a level.
- At `SERIALIZABLE` (`snapshot_table_stability`), measured on docker, the
  other session's insert in the race waits for the transaction, since the
  transaction reserves the tables it reads (it timed out after 3 seconds in
  the probe, failing to lock `up_codes`). The upsert succeeds. A row the
  other session commits after the transaction begins but before its first
  read of the table stays hidden, and the upsert dies with the unique key
  error, as at `REPEATABLE READ`. Two processes upserting the same 20 keys
  hit no error. Both cases are documented, not tested. The waiting session
  would block the test, and the helper stages its insert only between the
  read and the insert.
- With the server's `ReadConsistency = 0`, `READ COMMITTED` runs as
  `record_version`. The docs say the tests do not cover it.

---

## 2026-12-17 — Firebird sets isolation levels through its driver

**Ruling: the Firebird dialect honors isolation levels. It maps the ORM's
levels to DBD::Firebird's `fb_set_tx_param()`, and defaults to read committed
like the other databases.** Asked how upsert should handle its race on
Firebird, the owner chose "a".

Evidence: every Firebird transaction ran at the driver's default, snapshot.
When another session inserted the same new row while `upsert()` ran, the read
after the failed insert missed that row, and `upsert()` died with the unique
key error, even outside a transaction. Two processes upserting the same 20 new
keys got about 4 such errors. With the handles at read committed, `upsert()`
recovered from the race, and the two-process test passed.

Implementer choices, not owner rulings:

- `READ COMMITTED` maps to `read_committed` with `record_version`. Firebird 4
  and later run it as `READ CONSISTENCY` while the server's `ReadConsistency`
  setting is on, which is its default (measured on Firebird 5:
  `MON$ISOLATION_MODE` 4). DBD::Firebird 1.68 has no value for read
  consistency itself. The race and concurrent checks pass with it.
- `REPEATABLE READ` maps to `snapshot`, and `SERIALIZABLE` to
  `snapshot_table_stability`. Firebird has no `READ UNCOMMITTED`, so the
  dialect does not offer it.
- The level is set through one base hook, `set_driver_isolation($dbh,
  $level)`, which the ORM calls only when `begin_sql_before_driver()` is true.

---

## 2026-12-17 — multi-statements and the batch are opt-in

**Ruling: the default for `multi_statements` is 0. MySQL, Percona and MariaDB
connections do not turn multi-statements on, and writes skip the `'batch'`
read-back entry, unless the caller passes 1 or `'auto'`. The one-time warning
for a setting that was not given is removed. The docs say why batching is off
by default.** The owner: "I think QuickORM needs to be changed to opt-in for
batch, multi-statement is too flaky to have on by default", and "I am not sure
we will find an answer to why this is happening and we probably need docs on
batching to explain that it can be flaky on some setups with connections
apparently loosing the setting."

Evidence: two production deployments of a web app on Percona 8.0 (Starman,
Kubernetes, direct connections with no proxy) ran for about four hours, then
workers failed on every batch with a syntax error at its second statement
("near 'BEGIN'") until restarted. Their sessions had lost multi-statements
while the ORM still believed them on. No proxy, pooler, cluster, server
restart or driver auto-reconnect was found, and the cause is unknown. With
batching off, the ORM reads each written row back with `'load_txn'`, at the
cost of more round trips per write.

Rules out, for now: batching by default, re-enabling multi-statements before
each batch (one more round trip per batch, which cancels its gain), and
detecting a session that lost them.

Revisit if: the cause is found and fixed or can be detected cheaply, at which
point the owner may want batching back on by default.

## 2026-12-17 — MySQL-family handles always have driver auto-reconnect off

**Ruling: `init_session()` in the MySQL dialect sets `mariadb_auto_reconnect`
to 0 on every handle the ORM prepares, the `connect` and `dbh` forms alike,
even when the caller turned it on. No warning, and no error.** The owner chose
option A: "a".

Evidence: with auto-reconnect on, DBD::MariaDB replaced a lost session without
telling the ORM. The new session had none of `init_session()`'s setup
(`time_zone` was `SYSTEM`, not `+00:00`) and had multi-statements off, so
every later batch failed with a syntax error "near 'BEGIN'" and the ORM never
recovered (reproduced on Percona 8.0 by killing the session). With it off, the
ping fails and the ORM opens a new Connection through its own path
(section 4.5 of `ARCHITECTURE.md`). The DBD::MariaDB documentation says a
framework that reconnects for you must set it to 0. A production deployment
showed the same errors, though nothing in it was found to turn auto-reconnect
on, so this is hardening rather than that deployment's confirmed cause.

Rules out: honoring a caller's `mariadb_auto_reconnect`, croaking when it is
on, or warning that it was turned off. The ORM does not touch the C client
library's reconnect option (`MYSQL_OPT_RECONNECT`). Handling it is a separate
decision, to make only if evidence shows it in use.

Revisit if: a caller shows a real need for the driver's reconnect under the
ORM, or DBD::MariaDB changes how it reconnects.

---

## 2026-12-17 — upsert() with update => [] and a row deleted before the read-back

**Ruling: by default, `upsert()` does not resend its statement when the row
skipped by `DO NOTHING` is deleted before the read-back. It croaks, saying the
row was already stored but deleted before it could be read back, and that
nothing was written. A `retry => $count` option resends the statement up to
`$count` more times on that path only.** The owner: "C2 for default, but add a
`retry => $count` option to retry up to N times."

*Extended 2026-12-17: the same croak and `retry` apply under `read_back`
`'load'` and `'load_txn'`, where the native path sends `DO NOTHING` without
`RETURNING`. When that statement reports 0 rows affected and the read then
finds no row, `upsert()` croaks with the same message, or resends the
statement under `retry`. The owner chose "a". This covers PostgreSQL, SQLite
and DuckDB. The MySQL family writes `pk = pk` on that path, so it is not
affected.*

*Amended 2026-12-17: a trigger that skips the insert, such as a
SQLite `RAISE(IGNORE)` trigger or a PostgreSQL `BEFORE INSERT` trigger that
returns NULL, also gives an empty `RETURNING` or 0 rows affected. So the croak
names both causes: "upsert() into 'users' found no row by (email) after its
statement. Either the stored row was deleted before the read-back, or a
trigger skipped the insert." The POD says that `retry` runs such a trigger
again on each try. The owner chose "b". The owner's option text said 'trigger
or rule'. Rules cannot reach this path (PostgreSQL refuses ON CONFLICT on a
table with INSERT or UPDATE rules), so the message names only a trigger.*

Evidence: under the `'returning'` entry, `INSERT ... ON CONFLICT DO NOTHING
RETURNING` returns no row when the row is stored, so the ORM reads it in a
second statement. Under `'load'` and `'load_txn'` the statement reports 0
rows affected instead. The ORM's `DO UPDATE` has no `WHERE`, so either sign
means the table got no write and no lock: `DO NOTHING` met a stored row, or a
trigger skipped the insert.
Another session can delete the row before the read. The old croak said the
row was written, which was false. On PostgreSQL and SQLite, `BEFORE INSERT`
row triggers fire even when `DO NOTHING` skips the row, and each try may use a
sequence value, so retrying is opt-in.

Rules out: retrying any read-back after a real write (the composed insert or
update, `'load'` on MySQL, the `upsert_many()` reads), since the write already
happened, and another session may have acted on it, for example by deleting
the row.

Implementer choices, not owner rulings:

- `retry` is checked the same way as `txn(retry => $n)`. Undef means 0, and
  anything other than a whole number of 0 or more croaks.
- `$row->upsert()` takes `retry` and passes it on. ORM and handle `upsert()`
  take it through the options they already pass on.
- `upsert_many()` does not take `retry`: its reads are excluded above.
  `find_or_insert()` does not either, since it never sends an upsert
  statement.
- On the MySQL family, `retry` is accepted but never used, since the
  statement there always writes `pk = pk`.
- With an update set, `upsert()` croaks "found no row by (...) after its
  statement. A trigger may have skipped the insert" when the statement wrote
  nothing and the read then finds no row. It does not retry. This covers an
  empty `RETURNING` under `'returning'` and 0 rows affected under `'load'`
  and `'load_txn'`. Only a trigger can cause either there, since `DO UPDATE`
  has no `WHERE`. The MySQL family is left out, because it reports 0 rows
  affected for an unchanged row.

## 2026-12-17 — upsert_many() reads back in the transaction that wrote the rows

**Ruling: every upsert_many() call that returns rows runs the write and its
read-back in one txn(), even with one batch in autocommit.**

Before this ruling, the native path (RETURNING, an update set, one batch,
autocommit) ran the IN read for rows missing from RETURNING, and the U2
single-row reads, after the write had committed, so a read could see another
writer's version. Wrapping costs a BEGIN and a COMMIT per bulk call outside a
transaction, not per row. Whether a row is missing is known only after the
write, so the transaction cannot be opened only when needed. The owner chose
this over reverting and documenting the gap ("upsert: A"). It matches what
load_txn already promises.

## 2026-12-16 — Upsert

**Ruling: `upsert()` and `upsert_many()` write by a unique key. They use a
native statement where the dialect supports one and the composed path
otherwise. Rows get `upsert()` and `find_or_insert()`. Section 8.6 of
ARCHITECTURE.md is the spec.**

The owner walked seven items, starting from notes left by the
`oracle-firebird` branch's agent:

- **Native or composed:** "c, but lets also decide on the shape of our upsert
  method(s) and where they live". Upsert uses native statements on
  PostgreSQL, SQLite, DuckDB, and the MySQL family, and the composed path
  (find, then update or insert) everywhere else.
- **Shape and place:** "B, snd would it make sense to have a find_or_insert()
  method added to row objects for vivified rows or others not yet determined
  to be stored?" `upsert()` exists on the ORM, table handles, and rows, with
  one `update` option that takes a list of fields, a hashref of values, or
  `[]`. Rows also get `find_or_insert()`. The `by` option defaults to the
  primary key and must match the primary key or a unique key.
- **`find_or_insert()` stays composed:** "a, next". `upsert(update => [])` is
  the native "insert or leave as is". The MySQL family writes it as
  `ON DUPLICATE KEY UPDATE pk = pk`, never `INSERT IGNORE`.
- **MySQL's any-key conflict:** "item 4: A". On the MySQL family the native
  statement is used only when no unique key other than the `by` key can collide, and
  the composed path otherwise, since `ON DUPLICATE KEY UPDATE` fires on any
  unique key and can update the wrong row.
- **Bulk:** "a". `upsert_many()` exists on the ORM and table handles. It
  sends batched native statements where it can and goes row by row
  otherwise. Duplicate `by` values in one call croak on every dialect. Rows
  come back in input order.
- **Inserted or updated:** "a, next". Nothing reports whether the row was
  inserted or updated. No dialect-neutral signal exists without an extra
  query.
- **The oracle-firebird branch:** "a, next". The upsert branch starts from
  master. Whichever of the two merges second wires in that branch's hooks
  (`returning_sql()`, per-table RETURNING, the read-back lock, generated
  keys). Native `MERGE` for its dialects is a later follow-up.

Spec choices, not owner rulings:

- When `update` is not given, a conflict changes none of the `by` fields, the
  primary key, or any key generated by the ORM for the call.
- `upsert_many()` requires every row to give the same fields. It returns an arrayref of rows in input order and
  takes `count`, `void`, and `savepoint`.
- `as_given` and `key_only` are refused in an upsert's `read_back` list.
- DuckDB takes the composed path for a `DO UPDATE` on a table referenced by another table's foreign key, since DuckDB 2.0 raises a foreign key error
  there.
- The MySQL family reads an upsert back through `batch` or a load, never
  `RETURNING`, since MariaDB's `RETURNING` leaves out unchanged rows.
- The MySQL any-key check treats a field as able to collide unless it is
  given as undef, is an omitted `auto_increment` field, or gets an
  ORM-generated value. The map holds no nullability, so an omitted nullable
  field counts as able to collide.
- The ORM never marks an upserted row as inserted, and a single-row `upsert()` reads
  its row back in void context too, except as U3 below allows.

Follow-up rulings, after the first review (the owner answered five
items, four of them questions with public-API repros):

- **DuckDB, a referenced row (U1):** "A". On DuckDB, when the composed path
  updates a table another table references, the read-back skips `returning`
  and uses `load_txn`, since DuckDB refuses `UPDATE ... RETURNING` on that
  row. A `read_back` list given to the call is still honored.
- **Collation in the `upsert_many()` read-back (U2):** "A". Every row still
  unmatched after the bulk `IN` read gets a single-row read by its `by`
  values, so the database's comparison decides. The call croaks only if that
  read also finds nothing. Nothing extra is sent when every row matches.
- **A primary key set with `sql()` on a conflict (U3):** allowed in void
  context only: `upsert()` on the ORM or a handle in void context, the
  Connection with `void => 1`, and `upsert_many()` with `count` or in void
  context. The row is not read back, and `forget($table)` runs after the
  write. Elsewhere it croaks, and the message points at void context.
  `$row->upsert()` always croaks on it.
- **The MySQL read-back in the race (U4):** "A, with the logic in the
  dialect". A public dialect method `upsert_read_locks()`, 0 in the base and
  1 in `Dialect::MySQL` (MariaDB and Percona inherit it), makes the upsert
  read-back use `FOR UPDATE` under `load` too, and the `upsert_many()` `IN`
  read-back follows the same rule. Other dialects still read without a lock.
- **ARCHITECTURE.md (U5):** "yes". Section 8.6 now gives the
  `supports_upsert()` signature with `\@updates`, the race result for each
  database, the `count`/`void` behavior of the composed `upsert_many()`, and
  U1 to U4.

---

## 2026-12-16 — The ORM manages the session's isolation baseline

**Ruling: on every dialect with settable isolation levels, the ORM sets the
session's level, for statements outside transactions too.** The baseline is
the ORM-wide `isolation` level, or `read committed` when none is given, so
behavior outside transactions matches across databases as it already does
inside them. `isolation => 'server'` leaves the session alone, as before.

1. The dialect says which level a new session starts at
   (`session_isolation_level()`, a hook that only returns the level, which
   is `read committed` in the base class). The ORM sends the dialect's
   session-level SET at connect only when the baseline differs, so by
   default only the MySQL family (InnoDB starts at REPEATABLE READ) gets
   one, folded into its session setup. The MySQL family's
   `session_isolation_level()` returns undef, since a server may be
   configured to start elsewhere, so the baseline is always sent there.
   PostgreSQL returns undef too, since its start level is configurable as
   well (default_transaction_isolation), so the baseline is always sent there
   as well, in the same request as its session setup. These were implementer
   choices. The owner accepted them on 2026-12-17 ("a"), so the MySQL family
   and PostgreSQL both get the SET by default, at no extra round trip.
2. A transaction at the baseline sends no level on SQL Server. A transaction
   at another level sets it, and the session returns to the baseline after.
   `txn(isolation => ...)` still works per transaction.

Why: on MySQL, `REPEATABLE READ` makes locking writes outside a transaction
take gap locks that `READ COMMITTED` does not, a difference users moving
from PostgreSQL would hit. SQLAlchemy sets the level per connection the same
way.

Revisit if: users need the server's configured level outside transactions
while the ORM sets one inside them.

---

## 2026-12-16 — Follow-up rulings on the new dialects

**Ruling: seven follow-ups on the new dialects: when isolation levels are
checked, UUID case and its caching, no writes to SQL Server user CLR types,
trigger-safe row counts, a tracked SQL Server isolation level, and one key
path for SQL Server's merged key.**

1. An explicit ORM-wide `isolation` default is checked against the dialect
   when the connection opens. A level given to one `txn()` is checked then.
2. UUIDs are written in the dialect's case, so on SQL Server a lower-case
   UUID string is written upper case.
3. The connection caches the dialect's `uuid_case()` when it opens, so a
   UUID write does not look it up through two method calls.
4. User CLR types on SQL Server stay unsupported for writes, as in
   SQLAlchemy and DBIx::Class, which do not support them at all. Testing
   them needs a .NET build in the docker test.
5. On SQL Server tables with an enabled trigger, the ORM reads the write's
   own row count with `@@ROWCOUNT` in the same statement, since a trigger
   without `SET NOCOUNT ON` sends its own counts first and DBD::ODBC reports
   those. Confirmed in docker. Only trigger tables pay for it.
6. The connection tracks SQL Server's session isolation level and sends a
   `SET TRANSACTION ISOLATION LEVEL` only when the wanted level differs, as
   SQLAlchemy sets the level per connection. The skipped SET cost about
   136 µs (10%) per transaction. A level changed through the raw handle is
   not seen.
7. The key from SQL Server's merged `SELECT @@ROWCOUNT, <key>` reaches
   `last_insert_id()` on the statement handle, so `Connection.pm` keeps one
   key path.

Revisit if: users need user CLR types, or set the isolation level outside
the ORM.

---

## 2026-12-16 — Dialects own their special cases

**Ruling: behavior that only one dialect or family has lives in that dialect,
behind a hook, not as dialect-specific code in the rest of the ORM.** The
owner: "If possible I would like things that are truly only supported by one
dialect to live in the dialect with hooks or similar that allow generic
behaviors to be implemented in the dialect."

1. UUID case comes from the dialect: `uuid_case()` returns `lower` (base) or
   `upper` (SQL Server). The UUID type follows it for generated keys and
   binary-to-text, and returns a column's text as the server sends it. The
   `UUID::Upper` subclass is dropped. The owner proposed this.
2. The batch key expression (`LAST_INSERT_ID()`) and the DBD::MariaDB
   multi-statement error wording move out of `Connection.pm` into dialect
   hooks. The owner asked that insert-heavy code stay fast: measure, and
   cache the hook's result if it costs anything.
3. A dialect validates its own isolation levels in `begin_sql($level)`. The
   ORM keeps no list of level names. SQL Server accepts `snapshot`.
4. `last_insert_id()` receives the insert's statement handle. SQL Server
   reads its `SCOPE_IDENTITY()` key from it, so `Connection.pm` has one key
   path.
5. The read by key after a write also takes the dialect's lock hint (SQL
   Server `UPDLOCK`), ready for upsert, which another agent is adding.
6. A plug-in design that lets a dialect own a whole read-back strategy (the
   MySQL batch is the case) is a follow-up, not part of this branch.

Revisit if: the plug-in design lands, or a dialect needs a case the hooks do
not cover.

---

## 2026-12-15 — Behavior of the four new dialects

**Ruling: the owner settled these points after the review of the new
dialects.**

1. No minimum version checks for Exasol, SQL Server, or DBD::Firebird. The
   docs name the versions tested. The owner: "C for now, we can add minimums
   if people hit problems". Oracle keeps its 23ai floor and Firebird its 5.0
   floor until users ask for older servers.
2. `restrict` and `no action` foreign key actions are accepted on Oracle, SQL
   Server, Firebird, and Exasol wherever they mean "refuse the change". An
   action the database lacks still croaks.
3. The SQL Server scan includes `geography`, `geometry`, `hierarchyid`, and
   user CLR columns. The three built-in types are tested in docker. User CLR
   types are scanned but not supported for writes (corrected 2026-12-16).
4. Autotype maps a scanned SQL Server `bit` to Boolean.
5. Superseded 2026-12-16 (dialect `uuid_case()`, above). Was: SQL Server
   `uniqueidentifier` columns autotype to a `UUID::Upper` subclass.
6. On SQL Server, the key query of `mark_deleted` locks its rows with an
   `UPDLOCK` table hint, as `FOR UPDATE` does elsewhere.
7. When a driver rollback fails, the connection is closed, so the next use
   reconnects.
8. SQL Server reads written rows back through `OUTPUT`, as SQLAlchemy does.
   Tables with triggers fall back to `SCOPE_IDENTITY()` in the insert's own
   batch, as DBIx::Class does, never `@@IDENTITY`.
9. SQL Server supports transaction isolation levels.
10. Oracle reads `TIMESTAMP WITH LOCAL TIME ZONE` as an instant, as Exasol
    does.
11. SQL Server `temp_table()` keeps croaking. Supporting it needs direct
    execution through ODBC.

The owner reviewed the other choices made while building the dialects
against prior art and accepted them: the `LongReadLen` defaults, Firebird
-913 as a retriable deadlock, global temporary tables in the Firebird scan,
the Firebird 5.0 floor, Oracle UUIDs as `varchar2(36)`, Exasol's session-wide
`HASHTYPE_FORMAT`, its croaks for unique, check, and index declarations,
`ORDER BY FALSE` for an unordered Exasol offset, and SQL Server's
`bind_limit` of 2000.

Revisit if: users hit version problems, or need SQL Server temp tables or
Oracle 19c.

## 2026-12-15 — Oracle, SQL Server, Firebird, and Exasol join the backends

**Ruling: QuickORM adds dialects for Oracle, SQL Server, Firebird, and Exasol.
DB2, Sybase (SAP ASE), and Informix are skipped.** The owner: "yes, add SQL
Server, skip DB2, Sybase, and Informix", and for Exasol, which the owner uses
at work: "I would like to support it if possible".

Evidence: Oracle and SQL Server are the two most used databases that QuickORM
did not yet support, and both have free developer editions in docker. Firebird
is open source and maintained. DB2, Sybase, and Informix are hard to obtain or
run, their Perl drivers are weak, and they have few users. Exasol is mostly
used as a fast reporting copy of another database. At the owner's workplace,
Exasol is reached through a private `DBD::Exasol` built on Exasol's WebSocket
API. That driver cannot ship or be tested here. So the Exasol dialect relies
only on plain DBI behavior, and its tests use `DBD::ODBC` with Exasol's ODBC
driver.

Support for databases that speak the PostgreSQL or MySQL protocol
(CockroachDB, YugabyteDB, TiDB) comes later, in its own commit, built on the
existing PostgreSQL and MySQL dialects. The owner: "The ones that are
basically free we can do as a followup commit after the main 3 we are adding."

Revisit if: users ask for one of the skipped databases.

## 2026-12-15 — The new backends are tested in docker, not through DBIx::QuickDB

**Ruling: Oracle, SQL Server, Firebird, and Exasol get no `DBIx::QuickDB`
driver. Each dialect has one test that starts one docker container and runs
its subtests against it. If that test grows too big, its subtests move into
`.tx` files that the test runs. The tests run only when `AUTHOR_TESTING` or
`TEST_QORM_DOCKER_DIALECTS` is set, and skip when docker, the driver, or the
client library is missing. During development, agents always set
`TEST_QORM_DOCKER_DIALECTS`.** The owner, on Oracle: "it might make more sense
to have a single oracle test file in QuickORM that skips if it cannot start
the docker container or is missing DBD::Oracle or the oracle tools".

Evidence: on the owner's Arch Linux machines, Oracle and SQL Server run only
in docker (their native packages target RHEL, SLES, and Ubuntu), so a
throwaway server per test set is impractical. A Firebird QuickDB driver was
built and reviewed, then rejected: "I do not like the lack of unix socket
support" (Firebird listens on TCP only on Linux). That driver is kept on the
`oracle-firebird` branch of DBIx-QuickDB and is not merged. One container per
test file costs little, because every container is ready within about 8
seconds (measured 2026-12-15: Firebird 0.5s, SQL Server 3s, Exasol 5s, Oracle
8s).

Revisit if: one of these databases gains a practical non-docker install, or
the owner wants them in the per-set test matrix.

## 2026-12-14 — POD keeps the pointer to AI_AND_LLM_POLICY.md

**Ruling: the AI/LLM section of the `DBIx::QuickORM` POD keeps its closing
sentence naming `AI_AND_LLM_POLICY.md`, despite the shared rule that POD names
no `.md` file.** The owner chose option 1: "1" (keep it, and record the
exception in `AGENTS_OVERRIDE.md`, since the policy file ships and is for
users).

Evidence: the rule exists to keep agent documents out of user docs. This
sentence is the owner's own policy text, and the file it names ships in the
distribution for users to read. The exception is listed under "Overrides" in
`AGENTS_OVERRIDE.md`.

Revisit if: the policy file stops shipping, or the POD section changes.

## 2026-12-14 — DSL keywords take no parentheses in prose

**Ruling: documentation writes DSL keywords without parentheses, such as
`table_options` and `schema_header`. Methods keep them, such as
`enum_sql()` and `table_options()` on `DBIx::QuickORM::SchemaBuilder::Table`.**
The owner: "dsl is intended to be used without parens in many cases, it is an
exception."

Evidence: schema code reads DSL keywords as declarations
(`table users => sub { ... }`), and the pages mixed both forms. The shared
rule that asks for parentheses on anything you call has no exception for DSL
keywords, so the exception is listed under "Overrides" in `AGENTS_OVERRIDE.md`.

Revisit if: the DSL stops being written as bare declarations.

## 2026-12-13 — in-transaction updates keep the batch read-back

**Ruling: MySQL-family updates inside a transaction read back with `batch`,
as every other write does. The default list does not switch them to
`load_txn`.** The owner: "3, most real world use will be over network and on
load, batch will probably win there, even if it does not the added
complication is not worth it."

Evidence: a prototype (branch `txn-readback`, archived) used `load_txn` for
updates inside a transaction under the default list. On odin, six alternating
passes, it read back updates in a transaction about 20% faster on MySQL 8.4,
and about 9% faster on MariaDB 12.3, inside that cell's noise. On Abydos under
load it was 6% to 7% slower. It cost a second round trip per update, made the
default list behave unlike the same entries written out, made the default list
read-only, and left a `cas_update()` miss inside a transaction without a
`FOR UPDATE` lock.

Revisit if: a measurement over a real network link and under load shows
`load_txn` ahead.

## 2026-12-13 — a temp table dropped with raw SQL stays a documented limit

**Ruling: QuickORM drops DBI's cached statements for a temp table it ends,
and does not guard a temp table dropped behind its back with raw SQL.** The
owner chose to leave that case documented (TempTables LIFETIME note 7) rather
than turn off statement reuse for temp-table reads.

Evidence: recreating a temp table under the same name with a changed column
type made PostgreSQL refuse reused statements ("cached plan must not change
result type"). Every drop through QuickORM now clears them. A raw-SQL drop
still fails on the next read, which needs raw DDL on a table QuickORM manages
plus a retype under the same name.

Revisit if: users report the error after drops made through QuickORM.

## 2026-12-13 — a follow by primary key reads from the row cache

**Ruling: `one()` and `only()` on a `follow_fk()` handle whose link is the
other table's full primary key read the row as `find()` does, so a cached row
comes back without a query and can be as stale as `find()` returns it.** The
owner: "I accept the behavior change. Fast from cache instead of queery is
acceptible."

Implementer notes, not part of the ruling: this rules out a follow that always
reads the database, so code that needs fresh data calls `no_cache()` on the
handle, or `find()` with `cache => 0`. A hashref given to `follow_fk()` on the
ORM with a typed primary key still sends a query, because its key may be in
Perl form.

Evidence: before this, such a follow always queried and refreshed the cached
copy. In an investigation run on Abydos (the owner allowed Abydos for it),
`fk_forward` went from about 15k to 37k follows per second on SQLite (13k to
32k on PostgreSQL). `fk_forward_held`, run from a scratch copy of the bench
against both versions in the same session, went from about 15k to 61k (12k to
63k on PostgreSQL). Odin figures come with the next benchmark refresh.

Revisit if: users report stale parents from follows that they expected to be
fresh.

## 2026-12-13 — how the manuals present the lookup tables

**Ruling: the manuals present `Identity` as the safest lookup table, `Scoped`
as the balance, and `Unchecked` as having no safety net.** The owner chose
option 1, and said: "make it clear that identity is the safest with major
benefits traded for a slightly slower speed. Scopes is a good balance of
transaction safety and speed. Unchecked has no safety net. Also be clear that
even identity is faster than dbic, and the protections and cache are useful."

Implementer choice, not part of the ruling: this guidance goes in Caching's
LOOKUP TABLES section, the LOOKUP TABLES summary in Optimizations, and its
advice on reading many rows.

Evidence: in the tables at 0e1dd28dd, `Scoped` and `Unchecked` were 1.09x to
1.15x faster than `Identity` on a find by key, up to 1.32x on writes of one
row, and 1.45x to 1.58x on a join. `Identity` was 5.3x to 7.6x faster than
DBIx::Class on a find by key, 3.8x to 4.1x on a join, and 1.1x to 2.4x on
writes of one row that read nothing back.

## 2026-12-13 — the Caching manual says when the cache hits

**Ruling: the Caching manual gets a short section on when the cache hits and
what a hit is worth, with the figures.** The owner chose option 1.

Implementer content, not part of the ruling: the section names the three
cases where a find hits. A find hits while code holds the row object or the
canonical hash, while `retain_cache` keeps the row, or inside a transaction
until it ends. It also said that reading the handle from `follow_fk()` always
sends a query, which the follow-by-primary-key ruling above has since changed.

Evidence: in the benchmark runs at 0e1dd28dd, finding 500 held users by key
ran at 88.5k to 92.0k finds a second on a hit, against 12.0k to 21.6k on a
miss and 23.0k to 85.3k with raw DBI. A hit was 4.1x to 7.5x faster than a
miss, and faster than raw DBI on every server database. On SQLite it was about
even. The misses come from the six-pass run with each scenario in a fresh
process. The hits and raw DBI come from an earlier three-pass run, the only
one that measured them.

## 2026-12-13 — benchmarks run one long-term release of each server

**Ruling: the benchmarks run MariaDB 12.3 and MySQL 8.4, the long-term
releases, plus PostgreSQL and SQLite.** The owner: "agree, long term release
for each for benchmarking". The test suite is unchanged and still runs both
versions of each.

Evidence: in the odin run at f15a406b4, MariaDB 13.1 against 12.3 had a median
ratio of 1.00, with 4 of 82 cells past 10%, all of them noisy cells. MySQL
26.10 against 8.4 had a median ratio of 1.05. Single writes were 1.2x to 1.75x
faster on 26.10 for QuickORM and DBIx::Class alike, and reads were level.

Coordinator choice, not part of the ruling: a second MariaDB version comes back
once MDEV-41113 is fixed and UPDATE RETURNING turns on by server version.

## 2026-12-13 — the bench runs each scenario in a fresh process

**Ruling: the comparison benchmark runs each scenario in its own process,
with glibc's default allocator.** glibc's heap trimming made a scenario's
timings depend on which scenarios ran before it in the same process, and
master showed the same. Re-executing with a changed trim threshold was the
fallback, and is not used.

## 2026-12-13 — never croak after a committed write

**Ruling: a write the database has run does not croak over what its read
back finds.** The owner, on the two cases below: "1. That said both
situations, while possible, are really stupid patterns I doubt anyone would
use in production. But option 1 is correct."

1. An update or insert whose read by the primary key finds no row, as when a
   trigger changes the key, returns the row in the gone state a plain `load`
   gives ("2026-12-12 — the final read_back entries", point 4): the values
   given and the key, marked deleted, not canonical, out of the lookup table.
2. An insert that gave no key, where the database generated none (a key with
   a default but no AUTO_INCREMENT), returns the row `key_lost`, as the
   zero-row insert with an unknown key does.
3. A check that runs before the COMMIT and rolls the write back still croaks.
   Under `load_txn`, the insert in point 2 croaks and writes nothing.

Implementer choices, not owner rulings: the same states apply inside a
caller's transaction, and to the insert in point 2 under `load`, `as_given`
and `key_only`, which have committed it too. Under `load_txn` inside a
caller's transaction or savepoint, the insert in point 2 returns `key_lost`
and does not croak, since the ORM opened no transaction of its own to roll it
back. The caller's transaction decides whether it stays.

Evidence: before this, both cases confessed after the COMMIT, so the write
stayed in the database while the caller got an error.

## 2026-12-13 — the manuals' benchmark tables

**Ruling: Optimizations' LOOKUP TABLES section shows the full per-database
tables, and the DBIC manual sums them up instead of keeping its own tables.**

1. Layout: one `=head2` per database, one `=head3` per context (Autocommit,
   In TXN, Own TXN, Own savepoint), each a table of operations by DBIC,
   Identity, Scoped and Unchecked, then a reads table per database.
2. The DBIC manual's operation figures are a short summary of Identity
   against DBIx::Class, noting Identity is the slowest lookup table, with a
   link to LOOKUP TABLES.
3. No new startup numbers, since startup is re-measured only when the owner
   asks (owner, 2026-12-12).

Coordinator choices, not owner rulings:

- The noise lists stay off the page. One sentence says differences under
  about 10% are noise, and names the noisiest database.
- The DBIC manual calls a result within that noise "about even", not slower.
- The section says the run came from a dedicated machine, without naming it
  or the host. It gives the commit, the number of passes, the units, and
  what bold and `-` mean. It lists DBIx::Class's form of each entry, and
  says that `rebuild in process` is not like for like and that startup is
  not measured there.

Evidence: the run was at f15a406b4, six passes on six databases, on the
benchmark machine. `AI_DOCS/updating-optimizations-manual.md` has the steps.
The tables now show the run at 0e1dd28dd: six passes on six databases, each
scenario in a fresh process. They show the four default databases.

## 2026-12-13 — the default read_back reads the stored row

**Ruling: the default read_back is `[qw/returning batch load_txn/]`, with
`as_given` as the fallback only when the database cannot be consistent.**
The owner: "Consider speed secondary to correctness and consistency with
as-given a fallback when we cannot be consistent due to db capabilities".
The owner then chose the list `returning`, `batch`, `load_txn`, `as_given`,
with `as_given` as the fallback. Point 2 says why the code leaves it out.

1. The default list promises the exact row this write stored. `returning`,
   `batch` and `load_txn` all give that. `load` does not, since it can read
   another writer's change or find the row gone, so it stays out of the
   default.
2. `as_given` is reached only when no consistent entry applies: a table with
   no primary key, or a key QuickORM cannot know. The list is written
   without it, since a configured list that reaches an entry that cannot
   apply already falls back to `as_given`.
3. This amends point 3 of "2026-12-12 — the final read_back entries".

Evidence: the owner's decision on 2026-12-13. On MySQL and MariaDB with
`multi_statements => 0`, the default write now reads its row back with a
second statement in a transaction, where before it held only the values
written. A MySQL insert that sets an AUTO_INCREMENT key with `sql()` never
uses the batch, so it now reads its row back with `load_txn` even with
multi-statements on.

## 2026-12-12 — updates in a transaction keep their lookup

**Ruling: drop the change that skipped the canonical-copy lookup on each
update inside a transaction that had inserted nothing.** An update under
the Identity lookup table looks up the canonical copy whenever a
transaction is open, as on master.

Evidence: on odin, `update_rows_txn` moved +2.3% on SQLite and -5.4% on
PostgreSQL with the skip, inside the bench's noise floor of about 5%. The
skip added a flag that `mark_inserted()` set and three level ends reset,
for no measured gain.

Revisit if: a profile shows that the lookup costs a measurable share of an
update inside a transaction.

## 2026-12-12 — MySQL states the level and BEGIN in one call

**Ruling: on MySQL and MariaDB with multi-statements on, a root transaction
sends `SET TRANSACTION ISOLATION LEVEL <level>; BEGIN` as one call.** Two
calls cost an extra round trip per transaction.

1. The per-connection multi-statements check decides whether the two
   statements go in one call. Without multi-statements they go in two
   calls, as before.
2. The 2026-11-24 ruling stands: every root transaction states its level.
   `server` still sends a plain `BEGIN`.
3. The call reads every result, as the write batch does, so the next call
   is in sync. An error from either part croaks as before, and leaves no
   transaction open: a refused `SET` stops the call before `BEGIN`.

## 2026-12-12 — stored marks wait for a rollback

**Ruling: under the Identity lookup table, a transaction marks the hashes it
stored only if that transaction or savepoint rolls back.** The owner:
"paying the cost only if there is a rollback is the right call."

1. Identity records each hash it stores inside a transaction in the open
   level, with no token on the hash. A rollback, or clearing the levels
   after an unknown outcome, walks the level's stored set and marks the live
   hashes `rolled_back`. A root commit drops the set.
2. The owner's ruling on the stored set: each level keeps a hash keyed by the
   row data's address, whose value is a weak reference to it. A live hash
   stored again adds no entry. A freed hash leaves an undef value, and a new
   hash at that address replaces it, which is right, since that hash was
   stored in the same level. The level drops the undef values each time its
   key count has doubled since the last drop. A savepoint commit merges its
   set into the parent's by the same rule (a live entry stays, an undef one
   is replaced), or moves it when the parent has none. Memory follows the
   distinct rows stored, not the stores. The owner rejected walking the
   lookup table at rollback instead: it misses hashes the lookup table no
   longer holds, such as one an update replaced that another row object still
   holds. A store costs about 40-120 ns, under 0.3% of an update.
3. The rolled-back-row rule of "2026-12-12 — row data from a rolled-back
   transaction never writes" behaves exactly as before.
4. Scoped keeps marking each hash as it stores it, since its
   `canon_status()` reads the mark mid-transaction. This item is an
   implementer choice, not the owner's.
5. The owner accepted one limit as it stands: a copy's link to its
   original outlasts the transaction, so a copy made outside a transaction
   follows a later rollback of its original. The public API cannot reach
   this case. `modify()` works only on vivified rows, which follow nothing,
   or on deleted ones, which leave the lookup table. An insert writes a new
   hash. Only a direct call into DBIx::QuickORM::RowState reproduced the
   case.

Evidence: transaction bookkeeping fell from about 3 µs to about 1 µs per
update in the investigation of updates inside a transaction, and the
update_rows_txn bench rose about 3.5% on SQLite and 8% on PostgreSQL.

## 2026-12-12 — an insert that reports no row does not croak

**Ruling: insert() never throws because the insert reported no row, or no
`RETURNING` row. The row is read once by a known key. Without one the row
is `key_lost`.** The owner: "I do not want the ->insert() to throw if data was
actually written, even if we cannot get that data back."

1. A known key is a key the caller gave, or on PostgreSQL the value of the
   sequence that the key column owns. That value counts only when the column
   is an identity column or its default is `nextval()` of that sequence.
   PostgreSQL applies defaults before `BEFORE` triggers, so then the value is
   this insert's, even when a routing trigger moved the row into a child
   table. The row is read by that key once, on this path only:
   - Found: a normal canonical row (a redirect trigger, or a view).
   - Not found: the deleted state of the 2026-12-12 ruling "the final
     read_back entries" (no row at that key).
2. Without a known key, the row is `key_lost`. A key is unknown when the
   caller gave none, no `RETURNING` row gave one, and the dialect has no
   insert id it trusts. SQLite's insert id, for example, is stale after such
   an insert. It holds the plain
   values given and no key, stays out of the lookup table, and is not
   canonical. Writes, `refresh()` and fetching fields it does not hold
   croak, naming the insert with `debug` on. `key_lost` now means the row
   may or may not have been written, and its key is unknown.
3. A table with no primary key has nothing to read by, so it is `key_lost`
   too.
4. This applies under every read_back entry. Only an insert that reports no
   row pays for the extra read.
5. The owner's ruling on a key the caller gave, when a redirect or a view
   wrote the row and its transaction then rolls back: the row does not count
   as this insert's own. The row found by that key is ingested as from a
   fetch, since it cannot be told apart from a skipped insert that found an
   older row with the same key. After the rollback, a write croaks and
   advises a refresh. `refresh()` then finds the row gone and marks it
   deleted. By item 7 of "2026-12-12 — row data from a rolled-back
   transaction never writes", `insert()` then croaks and says to build a new
   row. For a skipped insert the refresh finds the older row and repairs it.
   The owner rejected treating a given key as this insert's own, which would
   make a real older row look gone after a rollback.

Evidence: a SQLite view with an `INSTEAD OF` trigger and a PostgreSQL
inheritance routing trigger that returns `NULL` both write the row and
report a count of 0. The 4f755d5d6 behaviour croaked on both. SQLite's
`last_insert_rowid()` is stale after such an insert, and a SQLite view's
`RETURNING` gives a `NULL` key for a generated one. PostgreSQL's `currval`
is set even on a real skip, but then no row has that key.

## 2026-12-12 — the final read_back entries

**Ruling: the read_back entries are `returning`, `batch`, `load_txn`,
`load`, `as_given` and `key_only`. `load` reads fresh data after the write,
and `load_txn` reads the exact row this write stored.**

1. The entries are `returning`, `batch`, `load_txn`, `load` and `as_given`,
   and `key_only` stays. `batch` is always the transaction form: a plain
   batch measured the same, so it is not offered. There are no separate
   entries for the two-statement forms without a transaction.
2. `load`: the write, then a separate `SELECT` by key, with no transaction
   ("fresh data after the write"). `load_txn`: in autocommit `BEGIN`, the
   write, a `SELECT` by key (`FOR UPDATE` where the dialect supports it),
   `COMMIT` ("exact row this write stored"). Inside an open transaction
   both are the write and the `SELECT`, and `load_txn` adds `FOR UPDATE`.
3. The default stays `[qw/returning batch as_given/]`. The owner may change
   it later. (Changed by "2026-12-13 — the default read_back reads the
   stored row".)
4. A row gone at read time (reachable only under plain `load` in
   autocommit, deleted or re-keyed by another session): no croak and no
   warning. The row gets the existing deleted state, the same for a deleted
   and a re-keyed row, is not canonical, and is out of the lookup table. Its
   data holds the plain values given plus a known generated key. Fields the
   database set (defaults, triggers, `sql()` values) are absent, never
   undef. This amends point 4 of the 2026-12-10 ruling "call options say how
   a write reads back, read_back_fallback covers the rest", which made a
   written row canonical whenever its key is known.

Evidence: the bench runs of the probe branch mysql-roundtrip-probe
(7493b8edd, its second run with `bench.pl --read-back`), which compared the
batch with and without its transaction and the two-statement forms on
PostgreSQL, SQLite, MariaDB and MySQL, and the owner's decision on 2026-12-12.

## 2026-12-12 — ORM option checks on every write, delete_row() refuses odd lists

**Ruling: the ORM checks every write's options itself, and delete_row() refuses an
odd option list, through the handle as well.**

1. The ORM checks the options of every write and refresh against the
   Connection's lists before calling it, so an unknown option croaks at the
   caller's line. The Connection keeps its own check too.
   Evidence: the extra check costs about 0.14 us, 0.3-0.7% of an update.
2. `delete_row()` croaks on an odd option list at the caller's line, before
   deleting. A handle's `delete_row()` goes through the ORM's private
   `_delete_row()` with its caller's frame, so the ORM's checks run and
   errors name the caller's line. The two checks stay inline there, not
   shared with `_primitive()`.
   Evidence: review cycle 6 found the Connection only warned on an odd list,
   so `delete_row(t => $row, 'raw')` deleted the row with no error.

## 2026-12-12 — update-defaults costs accepted, savepoint copies stay writable

**Ruling: the MySQL multi-statement probe stays on every new connection, the
remaining cost of inserts inside transactions is accepted, and copies a
savepoint rollback leaves behind stay writable.**

1. Keep the MySQL multi-statement probe on every new connection at `new()`.
   There is no lazy probe and no per-server cache.
   Evidence: the probe costs about 40 us per connection
   (`rebuild_in_process` on MySQL 26.10).
2. The remaining cost of inserts inside transactions, about 0.90-0.95 of
   master on SQLite and PostgreSQL, is accepted as the cost of the
   rolled-back rule and the `read_back` checks.
   Evidence: `agent_scripts/bench/bench.pl` scenarios `insert_rows`,
   `transactions`, and `savepoints` on SQLite and PostgreSQL, against master.
3. After a savepoint rollback, a row the savepoint got from the cache, and
   the enclosing level's copy left behind when the savepoint wrote a new
   hash, stay writable (Manual/Transactions NOTE 8).
   Evidence: the RolledBackRows test "Identity: a savepoint write that rolls
   back".

## 2026-12-12 — row data from a rolled-back transaction never writes

**Ruling: any row hash that a rolled-back transaction or savepoint stored,
read or written, is blocked for writes. A row that level inserted is not in
the database and stays blocked for good. Any other row is repaired by
`refresh()`.**

1. A row whose hash comes from a rolled-back transaction is never canon and
   must not write. Re-inserting from a rolled-back row is dangerous, so a
   rolled-back `key_lost` insert does not keep its `sql()` values for a
   retry. This replaces the 2026-12-11 review fix that let such a row end up
   vivified.
2. Rows an insert wrote in a rolled-back transaction (`is_in_db()` false
   after it): field values already held can be read. Fetching a field not
   held, `insert()`, and every write croak, permanently. This applies to all
   inserts and replaces marking rolled-back inserts vivified (the 2026-11-24
   row state ruling, "Round 3"). The Transactions manual says to build a new row.
3. Rows an update wrote in a rolled-back transaction: writes croak until
   `refresh()`, which repairs.
4. Rows only read inside the rolled-back transaction: the same as item 3.
   The rule: any hash the rolled-back level stored, read or write, is
   blocked for writes until `refresh()`.
5. The rule lands as its own commit on the `update-defaults` branch.
6. `LookupTable::Unchecked` is exempt by design. It stores nothing, so rows
   it only read or updated stay writable. Its POD and the Transactions
   manual say so in one line.
7. The owner's ruling on a refresh that finds such a row gone: it repairs
   nothing. The row is marked deleted, and `insert()`, `modify()` and every
   write croak. The message says that the row is gone, that its data came
   from a transaction that rolled back, and that the caller should build a
   new row. It gives no advice to refresh, so a refresh loop cannot start.
   This covers rows only read in the rolled-back transaction too, since
   their data may show its uncommitted changes. A row that is not gone keeps
   the advice to refresh, since a refresh repairs it.
8. The owner's ruling on inserting such row data: every insert path
   refuses any hash that a rolled-back transaction or savepoint inserted,
   read or wrote, not only an inserted or gone one. That covers the ORM's
   `insert()`, `insert_many()` and `find_or_insert()`, a handle's
   `insert()`, the Connection's `insert()` and `insert_many()`, and an
   insert into another table. The messages are the row's: advice to refresh
   for a hash that is not gone, and to build a new row for an inserted or
   gone one. A copy of the hash (`{%$data}`) has no row state, so it
   inserts.

Revisit if: the owner wants rolled-back inserts to be insertable again, or a
lookup table needs a different rule.

## 2026-12-11 — read_back is an ordered list of entries

**Ruling: one option, `read_back => \@entries`, says how every write reads
its row back. The write uses the first entry in the list that applies. It
replaces the `as_given` and `load` write options and `read_back_fallback`
of the 2026-12-10 ruling "call options say how a write reads back,
read_back_fallback covers the rest" and its earlier amendments.**

1. The entries:
   - `returning`: applies when the dialect has `RETURNING` for this kind of
     write. The row holds what the database stored, read by the same
     statement.
   - `batch`: applies when the MySQL-family batch is enabled on the
     connection and the write can use it (not an insert whose key is set
     with `sql()`, and not an update that sets a key with `sql()`). The row
     holds what the database stored, read in one round trip.
   - `as_given`: always applies. The key plus the plain values given.
     `sql()` values stay absent and are fetched on demand.
   - `load`: the whole row by a second query by key. When there is no key
     to read by, item 10 applies.
   - `key_only`: always applies. The row holds only its key, with no given
     values and no read. It stays for writes that want neither `load` nor
     `as_given` when `returning` and `batch` are unavailable.
   (Amended 2026-12-12 by the owner: `load_txn` joins the entries, and
   `load` no longer uses the batch. See "2026-12-12 — the final read_back
   entries".)
2. `as_given`, `load` and `key_only` are final: `as_given` and `key_only`
   always apply (but see item 10), and `load` applies or is refused, so
   nothing after them is ever reached. Entries that cannot apply are skipped. `as_given` is the
   implicit last resort when none applies. The default is
   `[qw/returning batch as_given/]`.
3. Unknown entry names, a value that is not an arrayref, an empty list, or
   an entry after a final one croak at the caller's line, through one
   shared validator. `[qw/returning batch load/]` is fine.
   `[qw/as_given load/]` is an error.
4. Set by `DBIx::QuickORM->new(read_back => \@entries)` or
   `{-default => \@entries, $table => \@entries}`, with the table lists in
   the database map's table records and the default on the ORM, copied to
   the Connection. DSL keywords in the `orm` block (`-default`) and table
   blocks. Every write takes it per call: the ORM's `insert()`,
   `update_row()`, `cas_update()`, `find_or_insert()` and `insert_fk()`,
   and a row's `update()`, `insert()` and `cas_update()`. The call wins over
   the table, which wins over the default. `$orm->read_back` returns the
   default list in effect.
5. Reading the key back is a separate, always-on step, not an entry.
   Whenever the chosen entry does not itself bring the key back, the key is
   read first: by `RETURNING` its columns where the dialect has it (even
   under `[as_given]`, `[load]` or `[key_only]` on PostgreSQL, SQLite,
   DuckDB, and MariaDB inserts), else the driver's insert id (MySQL
   `AUTO_INCREMENT`, with the batch's `LAST_INSERT_ID()` cross-check).
   Neither `as_given` nor `load` can provide a generated key, since `load`
   selects by it. When nothing can give the key (a MySQL or MariaDB update
   that sets the key with `sql()`) the row is `key_lost`.
6. There is no way to turn off reading the key back, except writes that
   return no row: a void `insert()` (on any table, it sends no `RETURNING`,
   and stores and returns nothing) and `insert_many()` in void context or
   with `count`.
7. The `as_given` and `load` write options are removed, and an unknown
   option croaks as unknown. `$row->load(...)` and `refresh()` are the way
   to fetch fields after a write.
8. `multi_statements` stays as it is. There are no per-operation lists.
9. The entry is resolved on each write by walking the list. There is no
   cache of the result.
10. Amended 2026-12-11 (review cycle 3): an explicit request the write
    cannot do croaks, and a configured default that does not apply falls
    back quietly. For both `key_only` and `load`:
    - A list given to the write whose chosen entry is `key_only` or `load`
      on a table with no primary key, or `load` on an update that sets a
      key with `sql()` where the dialect has no `UPDATE RETURNING` (MySQL,
      MariaDB), croaks before the write, at the caller's line. Nothing is
      written.
    - A table list (`new()` or a DSL table block) that asks for `key_only` or
      `load` on a table with no primary key croaks in `new()`, naming the
      table.
    - In the default list, and in a table list for the `sql()` key update,
      a `key_only` or `load` that cannot apply falls back quietly to
      `as_given`. That update marks the row `key_lost` as usual.
    - The croaks after the write that the first form of this ruling had
      are gone.
11. Amended 2026-12-11 (review cycle 3): a new row method, `load_all()`,
    fetches every field the row does not hold, omitted ones included, in
    one query. `load()` with no fields is unchanged.

12. Amended 2026-12-11 (review cycle 4): a list given to a write that
    returns no row is a conflicting ask. `$orm->insert()` in void context
    with a `read_back` of its own croaks before the write, at the caller's
    line, on any table. A table list or the default is skipped quietly
    there. `$row->insert()` never croaks for this, since it takes the new
    row data. An update in void context still reads back.
13. Amended 2026-12-11 (review cycle 4): `find_or_insert()` checks a
    `read_back` of its own before the find, and croaks if it cannot apply,
    even when a row is found, so the same call always works or always
    fails whatever the data.
14. Amended 2026-12-11 (review cycle 8): on MySQL, an insert that sets a
    single key field with `sql()` learns the key from the insert id. When
    the map knows the field is not `AUTO_INCREMENT` (the MySQL-family scan
    records it), the insert croaks before writing, at the caller's line.
    When the map does not know (a declared schema), the insert is written
    and the row is marked `key_lost`, as for the `sql()`-key update, with
    the location recorded only under `debug`. Amended the same day (owner,
    option 2): the insert id is trusted for an `sql()` key only when the map
    says the field is `AUTO_INCREMENT`. Without the fact the row is marked
    `key_lost` even when an id comes back. A declared schema opts in with
    `identity` on the key field, and a field record given in a `db_map`
    with `auto_increment => 1` counts too. No new keyword or option.
15. Amended 2026-12-11 (review cycle 8): the whole `read_back` explanation
    lives in DBIx::QuickORM::Manual::ReadBack, built from the existing text.
    Every place `read_back` can be set gets one short description and a link
    to it, and the "as for `insert()`" phrases go. The CONSTRUCTION entry is
    rewritten from the owner's own paragraphs.

Evidence: the owner's decision walk of 2026-12-11, and the owner's
rulings on review cycles 3, 4 and 8.

---

## 2026-12-11 — MySQL-family writes read back through one multi-statement batch

**Ruling: where a dialect has no `RETURNING` for a write but can send a
multi-statement batch (MySQL and Percona for `INSERT` and `UPDATE`, MariaDB
for `UPDATE` while MDEV-41113 keeps it off), the exact row comes back in one
round trip: the write and a `SELECT ... FOR UPDATE` by key in one execute.
This is the "best path" for those writes, ahead of `read_back_fallback`.**

1. The batch is `BEGIN; <write>; SELECT <fields> ... FOR UPDATE; COMMIT` in
   autocommit, and `<write>; SELECT <fields> ... FOR UPDATE` inside a
   transaction or savepoint. QuickORM's transaction API is not used for it.
   An insert selects by the given key, or by `LAST_INSERT_ID()` for a single
   AUTO_INCREMENT key it did not give. The write's row count, not the
   `SELECT`, detects a miss. After an error in the autocommit form a
   `ROLLBACK` closes the transaction the batch opened, and the original error
   is rethrown unchanged.
2. The batch statement is prepared with server-side prepare off, silently,
   for that statement only. Every other statement keeps the handle's
   setting.
3. `multi_statements => 1 | 0 | 'auto'` in `new()`, and a DSL keyword in the
   `orm` block only. Not given means `'auto'` with a warning. *Amended
   2026-12-17: the default is now 0, with no warning ("2026-12-17 —
   multi-statements and the batch are opt-in").*
   - Multi-statements are turned on only where the dialect will send a
     batch, never elsewhere.
   - Each new connection sets the attribute and runs a probe batch
     (`SELECT 1; SELECT 2`).
   - `1`: croak if either fails, with a hint naming DBD::MariaDB 1.23 and
     hosts or proxies that refuse multi-statements, and the driver's error
     appended.
   - `0`: never turned on. Writes use `read_back_fallback`.
   - `'auto'`: multi-statements are used when the probe passes. When it
     fails, writes fall back to `read_back_fallback` quietly. Not given:
     the same as `'auto'`, but a failed probe warns once per ORM object.
4. `dist.ini` suggests DBD::MariaDB 1.23 (runtime suggests and develop
   requires), the first release that can turn multi-statements on for a
   connected handle.
5. Every MySQL-family session appends `NO_AUTO_VALUE_ON_ZERO` to its
   `sql_mode`, in the `SET` it already sends, so 0 is an ordinary key value
   there as on every other dialect.
6. `$h->delete(mark_deleted => 1)` deletes by the keys it selected, in
   chunks under the bind limit, so the rows deleted always match the rows
   marked.
7. MariaDB error 1020 ("Record has changed since last read") is a
   `serialization_failure`, so `txn(retry => ...)` retries it.
8. The raw-SQL docs say that text interpolated into `sql()`, `where` or raw
   statements can now stack statements on these databases. Bound values
   cannot.

Evidence: the owner's decision walk on 2026-12-10 and 2026-12-11, and
experiments on six servers, where the batch returned the stored row every
time, at about the cost of today's second query, while a separate `SELECT`
read another session's value thousands of times per run. The owner: "If we
made it so the mysql flavors always use select for update until they have
returning support", and on 0 keys, "If 0 is a valid value to set on a field
that can also be auto generated, then we should support it as a value we can set."

Revisit if: MariaDB fixes MDEV-41113 (its updates then use `RETURNING` and
stop needing the batch), a common host refuses the probe in a way the hint
does not cover, or `insert_many()` needs rows back (deferred: MySQL does not
promise consecutive ids for one statement).

---

## 2026-12-10 — call options say how a write reads back, read_back_fallback covers the rest

**Ruling: `as_given` and `load` on a write say exactly what that write
does, on every database. Without them a write takes the best path to the
exact row (`RETURNING`, or the MySQL-family batch). `read_back_fallback`
decides what happens when no such path exists.**

1. `as_given => 1` on a call: read nothing after the write. The row holds
   the plain values written beside the key. Only the key is ever read back,
   and only when it cannot otherwise be known (`RETURNING` the key columns
   for a generated key, `last_insert_id()` on MySQL). `sql()` values stay
   absent and load on demand by primary key.
2. `load => 1` on a call: the exact row, by the best means the database has:
   `RETURNING`, then the batch, then a second query. `load => \@fields`: the
   key and those fields, by the same means. Both on the call: `as_given`
   fills the row, then `load` reads what it names or still lacks.
3. Neither on the call: the best path. Where there is none (no `RETURNING`,
   no batch, or `multi_statements => 0`), `read_back_fallback` applies:
   `'as_given'` (the default), `'load'`, `'both'` (`as_given` fills, then
   one query only if a wanted field is still missing, reading the held
   fields again), or `'key'` (the key alone). It takes `$value` or
   `{-default => $value, $table => $value}`, with DSL keywords in the `orm`
   block (`-default`) and table blocks, merged per key in the existing order.
4. A written row is canonical when its key is known. (Amended 2026-12-12 by the owner: a row that `load` finds gone at read time is marked deleted and is not canonical. See "2026-12-12 — the final read_back entries".) An insert into a table
   with no primary key returns a copy that is not, holding the values given
   when nothing can be read back. Its `sql()` fields stay absent, and reading
   one croaks as for any row with no key.
5. An update that sets a key field with `sql()` where the new key cannot be
   read back: the write runs, then the row leaves the lookup table, its key
   fields are cleared, and it is marked with the reason and, with `debug`
   on, the location of the write. A later fetch, update or delete croaks
   naming both. Without `debug` it says to construct the ORM with
   `debug => 1` to record the location (amended 2026-12-11 by the owner: no
   call stack is walked to find it). Where
   `RETURNING` exists the new key is read back even under `as_given`.
6. Values read back win over given values. A SQLite trigger-numbered column
   never takes a given value.
7. Out of scope: `insert_many()` and split defaults such as
   `{insert => ..., update => ...}`.

Evidence: the owner's decision walk on 2026-12-10 and 2026-12-11. The
first version made both options stand-ins that did nothing where
`RETURNING` exists, with precedence levels between two defaults. Once the
batch made exact rows cheap on MySQL, the owner reframed them: "these might
be better as 'do this instead'", and the defaults "become ways enable or
disable falling back to as_given or load when the better options are not
available". On the key case: "mark the row non canon, and clear the pk
fields so there are errors if it is used", and "also record where the write
that made the row invalid occured".

This replaces the 2026-11-23 "insert as_given" ruling. `as_given`, whether chosen per call or as the fallback, is an exception to
the 2026-12-03 principle that a row holds a value only when the write
returned it. The POD names the cases where the database stores something
else.

Revisit if: trusted values cause bugs in practice, or a new dialect has
neither `RETURNING` nor a batch.

*Amended 2026-12-11 (owner's decision walk): `read_back_fallback` table
values live in the database map's table records, as `omit` does, and the map
holds only those. `-default` stays on the ORM, which copies it to each
Connection. A write looks up the call's option, then the table's, then the
Connection's. `read_back_fallback` is a call option on the ORM's
`insert()`, `update_row()`, `cas_update()` and `find_or_insert()`, and on a
row's `insert()`, `update()` and `cas_update()`. A row's `insert()` also
takes `as_given` and `load`, and still croaks on any other argument. A bad
value croaks at the caller's line. The ORM's
`read_back_fallback()` returns the default.*

*Amended 2026-12-11 (owner's decision walk, documented behavior):*

- *Void context: an insert reads nothing back, an update still reads back,
  so `$row->update()` keeps the row current.*
- *`load => \@fields` reads exactly the key and those fields, and the row
  data becomes what was read. Fields not read, even ones the update did not
  touch, are no longer held and load on demand. With `as_given` the plain
  given values fill in too, `sql()` values never.*
- *With both options, the given values fill first, a read happens only if a
  wanted field is still missing, and values read win. Given values are
  trusted. If a `BEFORE` trigger or a database conversion changes a value,
  the row holds the value given until `refresh()`.*
- *`load` (and `RETURNING`) may miss a value a trigger sets, depending on the
  backend. The docs point to `$row->update(...)->refresh()`.*
- *An insert into a table with no primary key never croaks because the
  row cannot be read back. It returns the values given under every `read_back_fallback`.*
- *Inside a transaction on MySQL, a `cas_update()` miss still holds the
  batch's `FOR UPDATE` lock until the transaction ends. The docs show
  `$row->cas_update(\%changes, load => 0) and $row->refresh` to avoid
  it, unchained, with the `sql()` key caveat.*
- *Outside a transaction, an error raised after the server ran the write
  leaves the write committed and still reaches the caller, for `RETURNING`
  and the batch alike. The docs say to wrap such writes in a transaction.*

*Amended 2026-12-11 (owner's decision walk). This replaces the "exact" call
options of items 1 to 3 above:*

- *`as_given` and `load` are independent tri-state options. Each sets only
  its own half: 1 on, 0 off, not given or undef its default.*
- *A write with a best path (`RETURNING` or the MySQL-family batch)
  defaults both on, and the values read win where both cover a field.
  Without a best path, `read_back_fallback` gives the default pair:
  `'as_given'` (as_given 1, load 0), `'load'` (0, 1), `'both'` (1, 1),
  `'key'` (0, 0). The default `read_back_fallback` stays `'as_given'`.*
- *With both off, the row gets only its key. A generated key is still read
  (`RETURNING` the key columns, or `last_insert_id()`). A key set with
  `sql()` is read back where `RETURNING` exists, and lost on MySQL and on
  MariaDB updates.*
- *`as_given => 1` alone with a best path reads the whole row, since `load`
  defaults on. `load => 0` alone gives the values given. `load => [x]` with
  `as_given` on gives the key, the plain values given, and x, with x as
  read. `load => 1` gives the whole row.*
- *When both are on, a read happens only if a wanted field is still
  missing, and the values read win. A void insert still reads nothing.*
- *Every path that passes the options on keeps a defined false value. Only
  undef means not given.*
- *Every write takes `as_given`, `load` and `read_back_fallback`.
  `find_or_insert()` applies them to its insert, and returns a row it finds
  as found.*
- *Errors in options the user gives point at the caller's line.*
- *Kept as they are: the ORM's `read_back_fallback()` returns the value in
  effect (`'as_given'` when none was given), and `key_lost_by()` returns 1
  without `debug`.*

---

## 2026-12-10 — constructors with many options get a CONSTRUCTION section

**Ruling: a complicated constructor with many options is documented in a
`CONSTRUCTION` `=head1` above `ATTRIBUTES AND METHODS`.** It holds the
signature `=item` lines, the one-line description, the examples, then one
heading per option in its full form, such as
`=head2 credentials => {dsn => $dsn, user => $user, pass => $pass, attrs => \%attrs}`,
with the description in the body. An option gets an example when one would
help. Examples are favored over words.

This is an exception to the shared rule that named arguments are one-line
`=item *` entries. It applies to any constructor with many options, today
`DBIx::QuickORM` and `DBIx::QuickORM::Connection`. Simple constructors keep
the `=item` list.

Evidence: the owner's words, "not for all objects but any with a
complicated constructor with many options". One-line entries left long
option descriptions no room for detail or examples.

---

## 2026-12-09 — rows and types convert to JSON through TO_JSON() on the type

**Ruling:**

1. `TO_JSON()` on a row calls `TheType->TO_JSON(\%field, $conn, $raw)` for
   every typed field that is not NULL, `passthrough` fields included.
   Untyped fields use their raw value.
2. The raw value comes last, so `$obj->TO_JSON` and a call with only the raw
   value both work. The role default returns its last argument. This is
   an exception to the 2026-11-21 ruling that optional arguments are
   named.
3. UUID returns the string for 16 binary bytes. Boolean returns JSON true
   or false. JSON returns the decoded structure, not the string, and returns
   a reference unchanged.
4. DateTime is lossless where it can be and a best effort where it cannot.
   An instant is UTC ending in `Z`, a floating value has no suffix, and a
   date stays a date. If text does not parse, it is returned unchanged
   with no croak. The lazy value has its own `TO_JSON()`, which croaks
   like its other methods when its text does not parse, and returns the base
   DateTime form even when the field's type is a subclass.
5. JoinRow has no `TO_JSON()` for now.

Evidence: this replaced a `json_value()` hook on inflated values and a
DateTime form that kept the database's offset, which gave local offsets on
DuckDB. The owner on DateTime: "We should try to be lossless, as in not
return less granularity and accuracy than the database does, but we also
want to balance allowing $datetime->TO_JSON to work (without the database
info always available)." On JoinRow: "we do not need it for now".

Rules out: croaking on unparseable DateTime text given as text, and a field
kind for which `TO_JSON()` on a row skips `TO_JSON()` on the type.

Revisit if: JoinRow needs JSON, or the DateTime form without the field and
connection misreads real values.

---

## 2026-12-04 — identity helper names end with a hash of the table and column

**Ruling: every name QuickORM generates for an identity column ends with a
hash: SQLite's helper table `<table>_<column>_seq_<h>` and trigger
`<table>_<column>_identity_<h>`, and DuckDB's sequence
`<table>_<column>_seq_<h>`. `<h>` is the first 8 lowercase hex digits of the
SHA-1 of the table name, a NUL byte, and the column name. Every name is
hashed, not only clashing ones, so the same table and column always give the
same name. No compatibility code reads the old names.**

Evidence: the underscore that joins the parts can also sit inside a name, so
table `run` with column `x_ord` and table `run_x` with column `ord` both got
`run_x_ord_seq`, and building the second table failed with "already exists".
The SQLite scan could not tell the two apart either.

Rules out: hashing only names that clash (a name would then depend on the
other tables), and croaking at build time on a clash.

Revisit if: a database's name length limit makes the suffix a problem.

---

## 2026-12-03 — a SQLite trigger-numbered column is read after the insert

**Ruling: on SQLite, `insert()` and `insert_many()` leave a column the
identity trigger numbers out of `RETURNING`, and the row does not hold it, so
the first read fetches the real number. The field record carries a fact for
this, `db_fills_after_insert`, from the scan and the offline map. As for any
value the database generates, the row knows it only when the write returned
trusted data, and here it did not.**

Evidence: SQLite's `RETURNING` reports the row before `AFTER INSERT`
triggers run, so the inserted row held the column as undef until
`refresh()`, a value the database never stored.

Rules out: keeping the undef `RETURNING` reports, and copying a value the
database did not return into the row.

The column stays out of `RETURNING` even when the insert gives its value, and
a table with two such columns fetches each on its own first read. Both cost a
query and are documented. Handling them would need per-row checks for undef
and `sql()` values, which these rare cases do not justify.

Revisit if: SQLite's `RETURNING` starts reporting trigger changes.

---

## 2026-12-03 — the SQLite scan leaves out QuickORM's identity helper tables

**Ruling: a scan of a SQLite database leaves out each helper table QuickORM
writes for an identity column, matched by its names: a table
`<table>_<column>_seq` when a trigger `<table>_<column>_identity` exists on
`<table>`. A scanned map and an offline map then list the same tables.**

Evidence: the helper tables appeared in scanned maps only, so a scanned map
and an offline map of the same schema listed different tables.

Rules out: matching helper tables by structure or by the trigger's body.

*Amended 2026-12-04: the names end with a hash of the table and column
(`<table>_<column>_seq_<h>` and `<table>_<column>_identity_<h>`), and the scan
matches a helper to a trigger with the same hash. See "identity helper names
end with a hash of the table and column".*

---

## 2026-12-03 — subquery fields, qorm_deflate() under raw, and strict Boolean values

**Ruling:**

1. A handle used as a subquery selects exactly the fields an arrayref
   `fields()` names, without adding the primary key.
2. `qorm_deflate()` runs under `raw => 1` too.
3. The `raw => 1` fast path sends the values untouched only when none is a
   reference, so an object with `qorm_deflate()` among raw values is still
   deflated.
4. The Boolean type's `validate_raw()` stays strict (1 or 0). A
   `qorm_deflate()` returning `''` for a Boolean field croaks, because the
   value goes to the database as it is.**

Evidence: the owner confirmed these after the arrays, subqueries, and
`qorm_deflate()` work built them this way.

Rules out: accepting other false values for Boolean fields from
`qorm_deflate()`, and skipping `qorm_deflate()` under `raw`.

---

## 2026-12-03 — plain identity numbers SQLite non-key columns with a trigger

**Ruling: plain `identity` on a SQLite column that is not the integer primary
key is numbered by a trigger QuickORM generates with the table, so numbers
are never reused (not `MAX(col) + 1`). The per-dialect hash form
(`identity {sqlite => 0, any => 1}`) stays, and still croaks when it has no
entry for the dialect. The owner confirmed that croak.**

Evidence: yath-ui's `runs.run_ord` and `events.insert_ord` sit beside UUID
keys. They needed the hash form plus hand-written SQLite triggers, and a
rowid-based trigger reused the number of a deleted newest run.

Rules out: inferring a missing hash entry, and reusing numbers on SQLite.

---

## 2026-12-03 — insert_many respects MySQL's packet size, and can skip its savepoint

**Ruling: `insert_many` splits statements by estimated size as well as by bind
count on MySQL and MariaDB, where DBD::MariaDB writes the binds into one packet
that must stay under `max_allowed_packet` (read once per connection, inside a
select QuickORM already sends, and kept at half of it as a margin). A row too
big on its own is sent alone and the database complains. Other dialects have
no byte limit. `insert_many` also takes a per-call option to skip the savepoint
it takes inside a transaction, for callers that handle a failure by rolling
back the whole transaction. A per-process cache of finished maps is not built:
reconnecting an ORM is already cheap, and one ORM per process is the
recommended pattern.**

Evidence: the yath-ui import path kept its own byte cap (master's half of
`max_allowed_packet`) because 65,535 binds of event facets, blobs, or job
output can exceed a 16 MB or 64 MB packet, and grouped rows into large calls to
avoid one savepoint per small chunk.

Rules out: splitting by bytes on dialects without a packet limit, and caching
finished maps per process (until a caller that builds many ORMs needs it).

---

## 2026-12-03 — arrays as IN, subqueries, typed binds, and qorm_deflate()

**Ruling:**

1. QuickORM builds its SQL::Abstract objects with `array_as_in` (SQL::Abstract
   2.000003 or later), so `{id => \@ids}` renders `id IN (...)`. A handle can
   switch with `arrays_as_or()` and back with `arrays_as_in()` (the last call
   wins), and `new(arrays_as => 'in' | 'or')` sets the default (`in`).
2. A handle given as a `where()` value renders as a subquery with its own
   binds. Nothing checks that it fits the comparison: the database complains
   if it does not.
3. Binds inside `sql()` go as given, because no type is known there. Callers
   deflate inflated values themselves, except for objects with
   `qorm_deflate()`.
4. Any blessed object with a `qorm_deflate(field => $field, connection =>
   $conn)` method (named parameters, `field` undef in `sql()` binds) is
   deflated by calling it, wherever QuickORM sends a value: inserts, updates,
   `where()` values, and `sql()` binds, on typed and untyped fields alike. On a
   typed field `qorm_deflate()` wins, and the type's `validate_raw()`, when it
   has one, checks the result and croaks if it does not fit the field (such as
   a text UUID for a binary(16) field).
5. No guard against untrusted structures reaching `where()` beyond the one
   DBIx::Class has: SQL::Abstract's default `injection_guard` (operator names
   containing `;` or starting with `GO`), which QuickORM keeps on and must not
   turn off. The docs warn clearly that hashes from JSON or request parameters
   become SQL operators, and that input must be checked at the boundary.**

Evidence: the yath-ui migration hit SQLite's expression depth limit with
arrayref OR chains, needed subquery deletes it could not write with typed
UUID binds, and introduced a SQL injection through a JSON hash in `where()`.
DBIx::Class has no guard for that either beyond SQL::Abstract's
`injection_guard`, which only rejects `;` and `GO`.

Rules out: validating subqueries or `sql()` binds, a strict `where()` mode or
operator allowlist, and types overriding `qorm_deflate()`.

---

## 2026-12-03 — the UUID type writes text UUIDs in lower case

**Ruling: the UUID type turns text UUIDs into their canonical lower-case form
when it deflates them, in writes and in query values, through one small
method (`text_form()`) that a subclass can override (an upper-case subclass is
a three-line override). A `format` hint still applies, after `text_form()`, so
a hint always wins. This replaces the 2026-11-23 "Field format hints" ruling's
"key values go to the database as given" for the UUID type only.**

Evidence: the yath-ui migration stored upper-case UUIDs from yath in SQLite
text columns, where lower-case lookups missed them, while PostgreSQL and MySQL
native and binary columns return lower case. Case-insensitive columns
(`citext`, MySQL `_ci`, SQLite `NOCASE`) already matched in the database, but
still handed back mixed case to Perl comparisons, the row cache, and
cross-table joins. RFC 9562 makes lower case the canonical output.

Rules out: storing text UUIDs in the case the caller gave by default.

---

## 2026-12-03 — first() and last() stay iterator reads, one() and only() fetch one row

**Ruling: `first()`, `last()`, `all()`, and `next()` stay pure reads of the
handle's cached result set: the first read sends the whole query, later reads
use the cache. A new `one()` returns a row of the query by sending `LIMIT 1`
(keeping any `offset`; with `limit(0)` it returns undef without a query), and
caches that row on the handle so calling it again sends nothing. If the full
result set is already cached, `one()` takes its first row. `only()` sends
`LIMIT 2`, which is enough to croak when there is more than one row, and keeps
its own cache, separate from `one()`'s, because "a row" and "the only row" are
different facts. `clear()` drops every cache. The docs say loudly that
`first()` fetches the whole result set, and point to `one()` for a single row.**

Neither `one()` nor `first()` implies which row comes back unless the query
has an `order_by`. Calling `one()` and then `first()`/`all()` on one handle
sends two queries. The reverse sends one.

Rules out: `first()` or `last()` adding `LIMIT 1`, reversing the sort for
`last()`, and `ifirst()`/`ilast()` methods. The owner: "we are not here to copy
DBIC, we are here to make something better that is free to do things
differently." The name `one()` was chosen over `any()` (reads as a boolean in
Perl) and `pick()`, and is documented next to `only()`.

Evidence: the yath-ui migration found `$h->where(...)->order_by(...)->first`
loading every run of a project to return one, a trap every DBIC migrant
falls into.

Revisit if: callers show they need a cheap ordered last row often enough to
justify a reversed `LIMIT 1`.

---

## 2026-12-03 — disconnect(), reconnect(), and an opt-in idle ping

**Ruling: the ORM has public `disconnect()` and `reconnect()`, and a `new()`
setting `ping_after => $seconds` (default off): before a query, outside a
transaction, a connection idle that long is pinged and replaced if the ping
fails. Both methods close the Connection through the same path the fork case
uses (`_connect_like`), so the next Connection is built the same way. They
always work, even inside a transaction: the transaction is rolled back (a
failure is ignored when the handle is dead), every open Txn is marked failed
and taken off the stack, `commit()` on one croaks, and `rollback()` on one
does nothing. A `txn()` block whose transaction ended this way croaks when the
block returns, saying its work after that point ran outside any transaction.
The ping never replaces a connection while a transaction is open. If any
statement fails, even inside a transaction, the idle clock resets, so the next
query outside a transaction pings. The ORM never pings or reconnects on its own
inside a transaction.**

The owner, choosing option B (a public `reconnect` plus an optional idle ping,
as DBIx::Class does) for users whose long-lived processes lose connections:
"B, also add explicit disconnect() as well as the reconnect()". Then, on a
deadlock in the first draft (disconnect croaked inside a transaction, and a
dead connection's transaction could not be closed): disconnect and reconnect
always work and end the open transactions. A failed rollback, including the
one `commit()` runs on a transaction that already failed, now still takes the
transaction off the stack before the error is rethrown. Before this, a refused
explicit rollback left the transaction open for another try.

The owner confirmed, later the same day, three choices made while building
this: the block croaks (the first version returned what the block returned,
which hid that the statements after the reconnect were not part of the
transaction and had already been autocommitted), a refused rollback ends the
transaction, and every failed statement resets the idle clock (`connection()`
already refuses to ping inside a transaction, so the reset cannot reconnect
there, and skipping it cost one more failed query after a transaction lost its
connection). `new()` accepts `ping_after` on DuckDB and in-memory SQLite, where
a failed ping croaks because the database cannot be opened again. That is
documented, not refused. The ping check costs about 15 ns per `connection()`
call, which no benchmark could measure.

Rules out: `disconnect()` or `reconnect()` croaking inside a transaction, an
automatic reconnect inside a transaction (the rest of it would run outside
one), retry counts, backoff, or reconnect callbacks, and a `txn()` block
returning normally after its transaction was ended under it.

*Amended 2026-12-04: both methods still croak for an ORM given a dbh, an
offline ORM, DuckDB, and in-memory SQLite. "Always work" means a transaction's
state never blocks them, and a refused rollback still ends the transaction,
so a transaction can never leave the ORM stuck. The refusals cover only ORMs
that cannot open a fresh connection, where closing the handle would leave the
ORM unusable. The POD says so.*

Revisit if: users need retries or a reconnect hook, or the owner prefers the
block to return normally.

## 2026-12-01 — A Boolean type

**Ruling: `DBIx::QuickORM::Type::Boolean` reads a boolean as
`JSON::PP::true` or `JSON::PP::false` and writes 1 or 0. It is in the
default `autotype` list, claiming `boolean` and `bool` fields everywhere
and `tinyint(1)` fields on MySQL and MariaDB. `Boolean::Strict` claims only
`boolean` and `bool`, and is the opt-out for `tinyint(1)`. Boolean
deflates query values (see "Types can deflate plain values in queries").**

- Inflated form: the owner chose `JSON::PP` booleans ("D1: A").
- `''` is false: "if duckdb can return '' as false, then we should accept
  it as false too". DuckDB returns `''` for false.
- `tinyint(1)`: "D2: 1". The owner asked for "an option to the type
  somehow, on by default (for scan) but can be disabled if not wanted".
  A user lists `Boolean::Strict` in `autotype` in place of `Boolean`, or
  removes one field's type with `types => {t => {col => undef}}`.

Deflate accepts 1/0, `'true'`/`'false'` and `'t'`/`'f'` in any case, `''`,
`\1`/`\0`, and `JSON::PP::Boolean` objects (Cpanel::JSON::XS booleans are
those). Perl's own booleans are `1` and `''`, so they need no special case.
Anything else croaks, naming the field. `is_inflated()` is false only for
exactly 1 and 0, so those pass cheaply and are not deflated twice by a
handle's `update()`.

For `where({flag => \0})` to work, the SQL::Abstract where builder turns a
field's direct `\1` or `\0` value into 1 or 0. SQL::Abstract would write
it as literal SQL (`flag 0`, invalid). Under an operator
(`{n => {'>' => \'1'}}`) a scalar ref stays literal SQL, as existing code
relies on.

Revisit if: users want a different inflated form (Perl's own booleans once
the floor allows), or `tinyint(1)` fields used as small numbers get
claimed by mistake often enough to flip the default.

## 2026-12-01 — Types can deflate plain values in queries

**Ruling: a type may return true from `deflate_in_queries()`. Values given
to `where()` (and any other bind tied to a field) are then deflated by the
same rule as inserts: a reference is deflated, and a plain value is deflated
when `is_inflated()` says so, otherwise sent as given. The role default is
false, so the value is sent as given. UUID and DateTime opt in. JSON does
not.**

The owner: "can we do it more generically so other types can do similar,
like being able to use string uuids when the db uses bin(16)? and passing in
datetime objects in the query". On JSON: "Obviously having json in a where
is a bad idea, so it would not do it."

It is opt-in per type, so custom types (like the documentation's Email
type, which lower-cases on write) keep sending plain query values as given.
`inflated()` still forces deflation for a field whose type does not opt in.
A bind with no field (raw SQL, `sql()` binds) has no type and is sent as
given. A handle's `update()` hands the SQL builder deflated values, as the
builder contract says, and their binds then pass through the query path
again. So a type that opts in must return false from `is_inflated()` for
what `deflate()` returns (the built-in types do). Wrapping those values in
`raw()` was tried and rejected: it breaks the builder contract that values
arrive deflated and unwrapped.

Revisit if: a built-in type's query deflation surprises users (a plain
value that `is_inflated()` misreads), or the per-bind check shows up in
profiles.

## 2026-12-01 — data_only and data => 1 hand out copies

**Ruling: `data_only()`, `data => 1`, and `row_class => undef` (on a call
or a handle) return a shallow copy of the row cache's canonical hash. The
cache is ingested, merged, and stored exactly as before. Only the hashref
handed to the caller is a copy. `canonical => 1` (`data_only(canonical =>
1)`, or beside `data => 1` or `row_class => undef`) returns the cache's own
hash. Given without row data, it croaks. Row objects still hold the
canonical hash.**

The owner's reasoning: people modify `data_only` hashes assuming there is no
state tracking behind them, which corrupts the cache. Marking the hashes
read-only was rejected as too slow. The copy is shallow: a reference value
(DBD::Pg returns array columns as arrayrefs) is shared by the copy and the
canonical hash.

Consequences: a copy is not canonical, so `update_row()` and `delete_row()`
croak on it under `enforce_canon`, as for a `bare()` hash. A copy does not
keep the row in the weak cache. Internal callers that pass row data back to
writes or compare identity (`find_or_insert`, `$row->insert`, `vivify`) ask
for the canonical hash. Lookup tables that cache nothing (`Scoped`,
`Unchecked`) and tables without a primary key hand out fresh hashes
uncopied, and accept `canonical => 1` harmlessly.

Not covered: a table or ORM whose row class is undef (with no `data` or
`row_class` on the call) still hands out the cache's own hashes, so code
written for hashref-only ORMs keeps writing with what it read. The owner has
not ruled on this.

Revisit if: the copy shows up as a measured cost on bulk `data_only` reads,
or users keep tripping over copies refused by writes.

## 2026-12-01 — String errors gain context, never rewritten

**Ruling: an error keeps its own location. Code that wants to show where the
user called it wraps the work in an eval and rethrows with `_rethrow_at`:
an exception object passes through untouched, and a string gets
`(from name() at FILE line N)` appended. Error text is never rewritten or
stripped.**

The owner, on `temp_table` errors: "inside temp_table wrap what it does in
an eval, and re-throw errors that are strings with proper context appended,
we have prior-art for doing this. Each DSL command can probably do this,
then we also get trace of the dsl calls in a nested set (but not a complete
stack trace)." Prior art: `new()` and `set_datetime_parsers()`. An earlier
fix stripped locations with a regex, which missed errors raised while the
table was built and edited message text.

Nested wrappers stack: an error inside `column` inside `table` inside `orm`
shows the error's own place, then one `(from ...)` line per DSL call.

Revisit if: the appended lines grow noisy enough that a full stack trace
(confess) reads better.

## 2026-12-01 — The DSL is never required

**Ruling: every feature works without the DSL. The DSL is sugar, an
alternate form. Modules that define schemas or row classes may still depend
on it.**

The owner, asking for `temp_table(\%columns)`: "it is a good one to have when
people do not want to use the dsl, as a general note the dsl should not be
required for anything, it is sugar to provide an alternate form. (Though
schmebuilding and defining row classes and such in their own modules can
depend on the DSL)."

So `temp_table` takes a hashref of column names to `add_column` options,
created in name order, with `pk => [...]` for a compound key. A new feature
that only a DSL keyword reaches needs a plain-Perl form too.

Revisit if: a feature cannot reasonably have a non-DSL form.

## 2026-12-01 — Documentation is code first, over one shared schema

**Ruling: examples come first, words only where the code is not enough.
Every example runs against one of two documentation schemas.**

- `DBIx::QuickORM::Manual::DocSchema` is the simple schema: `users` (id,
  uuid, name, email, prefs JSON, created timestamp) and `posts` (id,
  user_id, title, views, `status` enum draft/published, `user_id` indexed).
  The owner: "If DocSchema is too complex than the simple examples are too
  hard to understand."
- `DBIx::QuickORM::Manual::DocSchema::Extended` is standalone: the simple
  schema copied in full, plus what other examples need (composite keys,
  virtual and self-referencing keys, binary and UUID columns, raw SQL, views). It grows as
  examples need it. Each page links to the other.
- Both give dialect-agnostic pseudo-SQL, the schema-building code, and the
  generated SQL per dialect. Mirrors check the generated SQL against
  `build_sql(pretty => 1)`.
- Docs link the simple schema near their start, and the extended one right
  above the examples that use it.
- The main module's QUICKSTART replaces `Manual::Quickstart`. Its sections
  end with "For more details see L<...>" pointing at the matching manual.
  Its scan overrides are types, autotype, and time zones only, the ones
  most likely needed (a wrong time zone is the likeliest problem).
  `Manual::ScanOverrides` covers every override, those three in more depth.
- Only public methods and exports are documented: no `PRIVATE METHODS`
  sections, no `_name` items, internal modules included.
- Every non-accessor method of a user-facing or extension-author module gets
  an example. This amends "Every non-trivial documented method gets a code
  example" (2026-11-30), whose "not self-evident" bar no longer applies
  there. Internal plumbing modules keep the same template with a one-line
  "internal" DESCRIPTION, no SYNOPSIS, and no examples.
- `TEMPLATE.pod` holds the format: `ATTRIBUTES AND METHODS` replaces the
  separate attribute, public, and private sections, accessors use the
  owner's one-line wording, other methods give at most three `=item` forms,
  one or two sentences, an `Arguments` list, then examples. *Amended
  2026-12-01: an accessor's sentence says what it returns, not "Simple
  getter for attribute X". The owner: "Returns the current
  L<DBIx::QuickORM::Connection>, making a new connection if there is no
  current one for this process. We should follow this as a pattern specially
  for anything that returns anything complex like an object or data
  structure."*
- `Arguments` lists number the ordered arguments (`=item 1.` alone, the
  argument as its own paragraph) and bullet the named ones (`=item * ...` on
  one line), in two lists with the ordered first, since POD cannot mix them
  in one list. Neither renders bold. The owner: "giving ordered a number, and
  making none of them bold when the docs are rendered, similar to how we made
  notes not bold."
- A plain `=item` renders bold, like a heading, so it is only for method,
  function, and DSL keyword entries. Every other list, including one nested
  under such an entry, uses `=item *` (or `=item 1.` where order matters).
  The owner: "=item bolds things and makes them look like a header, thats
  fine for method/function items, but not for things nested under them."
  A list of import tags or options is written like named arguments, one
  `=item *` per entry (the owner: "it is essentially arguments to
  ->import() anyway").
- What a dialect supports is stated as current, not permanent: "`async()`
  currently works on PostgreSQL, MySQL, and MariaDB. Other dialects may add
  support later." The owner: "it is possible others will add support later,
  or new dialects may be written." Facts about a database itself (only
  PostgreSQL has `citext`) stay as plain statements.
- An `Arguments` list is needed only where the `=item` line and the example
  leave something unclear: optional or named arguments, defaults, accepted
  shapes, or more than two arguments. One obvious argument needs none.
- NOTES lists are numbered: `=item 1.` alone on its line, then the note
  as its own paragraph, so a note can be named by number and does not
  render bold. The owner: "I wanted them as numbered lists so we can refer
  to notes in a section by number, and so they do not render bold."
- "Field" is the ORM's view of a column, and "column" belongs to schema
  building (SchemaBuilder, the DSL's `column` keyword, `CREATE TABLE`). Prose
  never mixes them for one thing: following a foreign key, reading a value,
  or computing one in a query is about fields. The owner: "field refers to
  the orms understanding of a column, 'column' refers to schema building."
- Prose follows the shared discouraged writing structures (condition-first
  sentences, method names written as `C<clear()>`, whole sentences rather
  than fragments). Keeping one of those structures needs a reason, given in
  the report.
- The DSL's class methods (`orm_spec`, `table_spec`, `orm_tables`,
  `orm_schema`, `table_schema`, `enum_values`) stay public as a read-only
  introspection API for tools such as a future schema-diff tool, each with an
  example and a note that the data's shape may change while the distribution
  is experimental. They are no API for adding DSL keywords.
- A private method a ruling names as an override point may be named in a
  one-line NOTE, without an item of its own: Role::Row's `_inflation_cache`
  and `_inflated_value` (2026-11-22). Private names keep them from clashing
  with field accessors.
- Custom dialects: `new(dialect => $class_or_object)` overrides the driver
  map (a class name is loaded when missing), and the Dialect base croaks
  naming any method a dialect must provide but lacks. Chosen over leaving
  dialects closed, with no known user yet.
  `dialect` means one thing everywhere: `build_schema` takes it too, and
  `build_sql`, `offline`, `enum_sql`, and `db_map_from_schema` accept a
  dialect class or object as well as a database name. *Amended
  2026-12-01: the command line's `--dialect` takes a dialect class too (the
  owner: "yes on --dialect option").*
- Map tables are `DBIx::QuickORM::Map::Table` objects: blessed closures over
  the table record (which gains `name`), stringifying as
  `DBIx::QuickORM::Map::Table(users)`, with `table_data`, `name`, and
  accessors. `$map->table($name)` gives the object, `table_ref($name)` the
  record, `tables` `{name => object}`, `dump` `{name => record}`. Every row
  keeps its table's object in `+qorm_table_record`
  (`$row->qorm_table_record` returns the record), so rows of a dropped or
  reused temp table keep their own metadata and reads skip the ORM. A
  closure keeps `Dumper($row)` short, and the owner accepted that Dumper
  shows no table name. Row methods that are uncommon and mostly internal
  take a `qorm_` prefix, the common ones stay as they are.
  *Amended 2026-12-01: the role no longer assumes rows are hashes. It
  defines the interface and the storage-free methods, and requires `orm`,
  `table`, `row_data`, `set_row_data`, and `qorm_table` (the row's
  `Map::Table` object, passed to `new` as `qorm_table`). The row class owns
  storage: `DBIx::QuickORM::Row` uses HashBase (`<qorm_table`) and keeps
  `fast_bless`. The owner reversed the earlier "We can assume it is a hash"
  ruling: "make the role be just to define the interface, required methods,
  and common implementations, while letting the object that implements it
  do the storage and anything that requires knowledge of how it is stored."
  A role that also supplied `new` and the accessors was tried and dropped:
  Role::Tiny installs a role's method over an inherited one, so it replaced
  a parent class's constructor.*

---

## 2026-12-01 — One-module schemas: tables and views inside the orm block

**Ruling: an ORM and its whole schema can live in one module.**

- Tags: `:orm` imports the orm, table, view, and schema keywords. `:table`
  is the table and schema keywords, `:view` the view and schema keywords.
  `:schema` is gone. `:row` and `:temp` stay. `:orm` still croaks beside
  `:table`, `:view`, or `:row` in one package.
- Forms, the same in an orm block and in table or view classes:
  `table 'NAME'`, `table NAME => sub { ... }`, `table NAME => schema { ...
  }`, and `schema { ... }` or `schema_sql ...` inside the sub. `view` takes
  the same forms. The `table { ... }` and `view { ... }` blocks, the `name`
  keyword, and a table class's top-level `schema` and `schema_sql` are gone,
  with no shims: one place for a table's schema.
- `schema { ... }` decides by calling context. In void context it attaches
  to the block running (orm: the ORM-level schema, a table or view sub: that
  table's). Otherwise it returns its block for `table` or `view` to take.
  The DSL calls every block and sub in void context. No croak for an
  unused returned block.
- The ORM-level `schema_sql ..., after => 1` is replaced by `schema_header`
  (SQL before the tables) and `schema_footer` (after them), the same names
  on `SchemaBuilder::ORM`, with spec keys `header` and `footer`.
  `schema_sql` now means only a table's or view's raw SQL. Order: settings,
  extensions, enums, header, tables and views, footer. The owner: "I do not
  like the `after => 1` tail on schema currently."
- Mixing is intended: some tables in the orm block, others in table classes
  (simple ones inline, complex ones or those with their own row class in
  files). Inline tables follow every table-class rule, precedence included.
  A table named both inline and by a class croaks, as two classes do.
- Enums may be defined at the top of the orm block (`enum NAME => \@values`,
  for that class), beside the tables using them. The outside-block form
  stays for table classes and enum modules. This replaces "The orm block
  defines none" (2026-11-30). Not in the orm's `schema` block, which runs
  only when building, so `temp_table` callbacks could miss the enum.

This amends "The DSL exports through Importer, by tag" (2026-11-23) and the
`:schema` tag of the 2026-11-30 entries.

---

## 2026-11-30 — Documentation example tests are author tests

**Ruling: the tests that copy documentation examples (`t/acceptance/examples/`,
`t/acceptance/Manual/`) check only what the examples show, and run only under
`AUTHOR_TESTING`, as do the example guard (`t/acceptance/Examples.t`), the
Manual index check (`t/acceptance/Manual.t`), and the test-harness check
(`t/01-test-support.t`). Behavior those mirrors tested beyond their examples
lives in the regular unit and acceptance tests, at the database scope it had.**
This replaces the 2026-11-23 ruling's "an ordinary acceptance test" for the
mirrors. Duplication between an example and an independent test is fine.

The owner: the mirrors "should focus only on the examples, and can be
AUTHOR_TESTING, but the "only tested here" stuff in them needs to exist
elsware." Installers and smokers run the behavior tests, not the documentation
checks.

Revisit if: a release ships an example that no longer runs, which the author
run should have caught.

Author tests skip with `use Test2::Require::AuthorTesting;` at the top of the
file, before anything else runs, not a runtime `skip_all`: it acts at compile
time, so `BEGIN` blocks that build fixtures never run for an installer. Every
author test uses it unless it has a compelling reason not to.

Regular tests may also check a database's own behavior that QuickORM or its
manual relies on (an isolation level overwriting a concurrent update, a
`citext` unique column, the order temporary-table drops are sent in). The
owner: "good to notice if a database breaks a contract on a specific version
with tests like these."

## 2026-11-30 — Minimum MariaDB 10.5 and SQLite 3.35, checked at connect

**Ruling: QuickORM needs MariaDB 10.5 or later and an SQLite library of 3.35
or later, for `RETURNING`. The Dialects manual states both, and connecting to
an older server or library croaks with the version found. Tests skip a set
whose server or library is too old instead of dying. No version-gated
fallback to the MySQL path.** MariaDB 10.5 shipped 2020-06-24 and reached end
of life in June 2025. SQLite 3.35.0 shipped 2021-03-12. The required
DBD::SQLite 1.70 bundles 3.36.0, but a DBD::SQLite built against an older
system library (as some distribution packages are, e.g. Debian 11 with 3.34.1)
has none, hence the check.

Rules out: supporting older servers through a fallback we cannot test.

Revisit if: someone needs an older MariaDB or SQLite and the test matrix can
cover it.

---

## 2026-11-30 — Every non-trivial documented method gets a code example

**Ruling: every documented public method or export whose use is not
self-evident from its `=item` line gets a tested code example. That means
several calling conventions, more than two `=item` forms, options that change
behavior, or different uses in different situations. Plain getters and setters,
even ones with a default, need none. Scope: user-facing modules,
extension-author APIs (`Dialect` and its subclasses, `Role::Type`,
`Role::SQLBuilder`, `Role::WhereBuilder`, `SQLBuilder::SQLAbstract`, the where
builders), `DBIx::QuickORM::Connection`, and the lookup table classes. Other
internal plumbing (`Connection::Offline`, `Process::BuildSchema`, `Map`,
`Role::Source`, `Source::Table`, `Source::Query`, `Source::Join`) stays
without. Examples are still copied into tests as the 2026-11-23 ruling below
says.** This replaces that ruling's "not for rarely used one-liners or
internal modules" bar.

The owner: "Code examples speak louder than text." New examples are checked
for clarity by a small model (Haiku) and reviewed by Gemini and Codex.

Revisit if: the examples' upkeep outgrows their value for a module whose
readers are few.

## 2026-11-30 — Schema DSL redesign (after the old DSL review)

**Ruling: the schema DSL takes the old (archive old/old1) DSL's column style,
keeping today's split of scans/overrides (`table`/`view` blocks) from SQL
generation (`schema` blocks).** The owner: "We want to keep the current
seperation of scans, overrides, and sql building, but some of the
terminology, function forms, etc might be worth brigning in."

- Columns: `column NAME => sub { db_type '...'; not_null; ... }`, or a
  hashref of the same keywords (`{db_type => 'citext', not_null => 1}`), or
  `\'sql'` for everything after the name. A keyword with several arguments
  takes an arrayref in the hash form. Column keywords: `db_type` (SQL type),
  `type` (ORM type, as in `table` blocks), `not_null` (no `nullable`),
  `primary_key`, `identity`, `unique`, `default`, `check`, `collate`,
  `generated`, `references TABLE, COLUMN => {on_delete, on_update}` (column
  optional: the same name), `indexed` (not `index`, a Perl builtin), `enum`.
- Table level: target, then one options hashref. `primary_key $col |
  \@cols`, `unique $col | \@cols => {name}`, `check \'sql' => {name}`,
  `foreign_key $col | \@cols => {table, columns, ...}` (columns optional:
  the same names), `add_index $col | \@cols => {name, unique, using,
  dialect}`. `unique`, `primary_key`, and `check` are shared with the
  column-level keywords, their meaning taken from the block they run in.
- "field" is the ORM's word (map, rows, handles, `table` blocks), "column"
  schema building's (keywords, builder methods, spec key `columns`,
  `view_sql`'s `columns` option, messages, docs). The builder keeps `add_`
  method names with the same hashref shapes: `add_column` (alias
  `add_field`, since temporary tables are created and mapped in one call),
  `add_unique`, `add_check`, `add_foreign_key`, `add_index`, `primary_key`.
- Enums: `enum NAME => \@values` only outside blocks, registered with an ORM
  class (given first, `enum 'My::ORM', name => [...]`, or the nearest parent
  package that is an ORM, loaded if needed, resolved later when nothing is
  found yet). Identical redefinitions are fine, different values croak. In a
  column, `enum 'name'` uses the building ORM's (`enum 'NS', 'name'` another
  namespace's), `enum \@values` is a one-off named `<table>_enum_N`, emitted
  before its table. No sharing machinery between ORMs, no inheritance. The
  orm block defines none. `enum_sql` gives the named ones. Temporary tables
  take enums as a `CHECK` on PostgreSQL and DuckDB.
- A `:temp` tag lets `temp_table`'s callback use these keywords on its
  builder (found through the building context), plus `fill` and `row_class`.
  The callback may return a handle (or `\[$sql, @binds]`) to fill from,
  croaking when it differs from `fill`'s. `:temp` goes alone in its own
  `use`, after the package's blocks: it unimports every DSL name first.
  `no DBIx::QuickORM::DSL` after the last use keeps keywords from staying
  as methods. Any keyword is importable by name (Importer), not only whole
  tags.
- Temporary tables keep map-only references, and `on_delete` and
  `on_update` croak there.
- History: squashed into the existing commits during implementation.
- This supersedes the spellings in the earlier 2026-11-30 entries (`add_field`
  with trailing pairs, `index`, `null`, `orm_type`, `fields` on `view_sql`,
  and the orm block's `enum`). Their substance stands.

---

## 2026-11-30 — Indexes in schema building

**Ruling: indexes are declared on fields (`index`) or tables (`add_index`),
with per-dialect options, raw `using` tails, and full statements as escape
hatches. The database validates SQL, not the ORM.**

- `index => 1` on a field: a plain index everywhere, named
  `<table>_<field>_idx`. With `unique => 1` it croaks (unique already
  indexes).
- `index => {dialect => \%options | undef | \'statement'}` and
  `add_index(\@fields, ..., dialect => {...})`: keyed as other per-dialect
  values. A missing dialect gets the plain index (field) or the base
  options (`add_index`), `undef` skips it there, a reference to a string is
  the whole statement, placed right after its table and refused on
  temporary tables (on MySQL it would commit an open transaction). A plain
  string entry croaks as ambiguous.
- `using => \'...'` replaces everything after `USING` (method, columns,
  anything after), unchecked: the owner, "I think the parentheses check is
  overengineering, we can let the database just fail if someone puts
  something bad into `using => \'...'`, extra protections on our end are not
  needed so long as the database exception also include the statement".
- So schema building's errors name the failing statement, since drivers do
  not reliably include it.
- `add_index` keeps its positional fields (no `fields =>` named form).

---

## 2026-11-30 — The :view tag, and pk on tables

**Ruling: view classes use their own `:view` tag and `view { ... }` block,
which promises the class names a view. `pk` declares a key on a view, or on
a table the database reports no primary key for.**

- `view { ... }` takes the `table` block's keywords and registers the same
  spec. `new` croaks when a `view` class names a table, or a `table` class a
  view. `view_sql` needs a `view` class, whose `schema` block gives only
  `view_sql`. `:view` and `:table` never share a package. `:view` combines
  with `:row` and `:schema` as `:table` does.
- `pk` (and `pks` in `new`) works on tables with no primary key: legacy and
  staging tables, or a `UNIQUE NOT NULL` key. It croaks for a table that has
  one. The database need not enforce the declared key: the ORM trusts it,
  and the docs say what breaks when it is not unique.
- No backward compatibility is kept here. The owner: "no backwords
  compatibility concerns, no current users."

---

## 2026-11-30 — Elective tables

**Ruling: a table the database may lack is declared elective. Absence of
any other table class's table still croaks at `new`.**

- `table { name 'pg_only'; elective }` marks the class's table elective.
  Plain `DBIx::QuickORM->new` takes `elective => \@tables` for the same
  purpose. An ORM class unions its table classes' flags with any `elective`
  given to `new` or `override`.
- An absent elective table is left out quietly: the class's claim, the
  per-table arguments naming it (`types`, `omit`, `default_fields`, `pks`,
  `row_classes`, `fks`, also as an `fks` target) go. A handle on it croaks,
  noting it is elective and absent. A present one behaves like any table.
- A `dialect => undef` or `any => undef` entry in `schema_sql` or
  `view_sql` croaks at schema-building time unless the class is elective.
  The check needs no schema block at load.
- No method on row classes: row classes are never checked against tables
  (`row_namespace` goes from table to class).
- The offline ORM keeps its own rule: it leaves out tables it cannot map
  (raw SQL, no schema) without needing `elective`.

Rejected: moving `view_sql` to the top level so skips are known at load,
and treating every schema-defined table as possibly absent (loses the early
typo croak).

---

## 2026-11-30 — Views built from handles

**Ruling: what the database cannot report about a view lives in the
table/view class's `table` block, never in the schema definition.**

- `pk`, `fk`, types, `omit`, `row_class`, and the like stay in the `table`
  block, which is read at class load and applies online and offline alike.
  `view_sql` takes no such settings. Settings inside the deferred `schema`
  block would apply after `deploy` or offline but vanish on a plain `new()`
  against the built database. The owner: "The pk, fk, and similar things
  that cannot be scanned from a view must be specified in the table/view
  definition, not the schema one."
- `view_sql`'s code gets an offline ORM of the ORM's own class over the map
  built so far (table-class settings for tables not in it yet are dropped),
  so the handle behaves as it would in the application: binds deflate by
  the declared types, and default fields follow `omit`.
- Joins and computed fields are allowed. A column traceable to one source
  field keeps that field's facts. Any other column needs its column type in
  `view_sql`'s `fields => {name => $db_type}` (scannable facts, so they
  belong to the schema definition), and a missing one croaks.

---

## 2026-11-30 — MySQL literals mirror mysql_real_escape_string in Perl

**Ruling: every literal the ORM writes into SQL (DDL defaults, `sql()`
binds, settings, enum values, binds written into views) goes through the
dialect's `quote_literal`, online and offline. The MySQL family's mirrors
`mysql_real_escape_string` in pure Perl: `\0 \n \r \\ \' \" \Z`, for
the `utf8mb4` session the ORM sets.**

- The C function needs a live `MYSQL*` connection and is reachable from Perl
  only through a DBD's `$dbh->quote`, so offline SQL cannot use it. Using
  `$dbh->quote` online and the mirror offline was rejected: two paths, and
  online and offline SQL could differ.
- Known gap: under the server mode `NO_BACKSLASH_ESCAPES` the mirror is
  wrong (`$dbh->quote` only doubles quotes there). Documented, not handled.
- Revisit if a reasonable way to reach the C implementation without a
  connection appears. The owner: "I do not like it, but without a reasonable
  way to access the C implementation I think it is out only choice."

Superseded 2026-11-30 for connected dialects: the owner chose to quote
through the connection's `$dbh->quote` online (the dialect holds a weak
handle), keeping the Perl mirror offline. Online SQL runs on that session, so
it must follow its `sql_mode`, and the two paths agree wherever the mirror is
right (the default mode). Offline SQL still assumes the default mode.

---

## 2026-11-30 — Per-dialect SQL in schema building

**Ruling: raw SQL in schema building is given as `dialect => $sql` pairs,
with these keys and rules:**

- `sql`, `schema_sql`, and `view_sql` take `dialect => $sql` pairs (plus
  `after` or `depends`). The bare-string and hashref forms are gone:
  `any => $sql` replaces the bare string.
- Keys, lowercase: `postgresql`, `mysql`, `mariadb`, `sqlite`, `duckdb`,
  `any_mysql` (MySQL and MariaDB), `any` (every dialect). Precedence: the
  exact dialect, then `any_mysql`, then `any`. `mysql` means MySQL only.
  The field options `db_type` and `collate` use the same keys and
  precedence (MariaDB no longer falls back to `mysql`).
- ORM-level `sql`: a dialect with no entry skips it, since it probably does
  not need it. Tables and views: a dialect with no entry croaks, and
  `dialect => undef` builds without that table or view there.
  `any => undef` plus specific dialects means only those.
- `schema_sql` and `view_sql` may be called several times in one class, each
  call's `depends` for its own dialects. One dialect key in two calls
  croaks.
- A table or view skipped on a dialect is left out of `build_sql`,
  `build_schema`, `deploy`, and the offline map. References to it are the
  database's to report. A `view_sql` code reference works as any value.

- The ORM-level keyword is `schema_sql`, not `sql`: the same sub as a table
  class's `schema_sql`, its meaning taken from where it runs (a table
  class's top level: the table's SQL, with `depends`; the orm block's
  `schema` block: ORM-level SQL, with `after`). The bare name `sql` would
  collide with `DBIx::QuickORM::Value`'s `sql()` marker.

The owner: "For orm overall there is no fatal, correct, if nothing is listed
for a specific dialect it probably does not need it. If building a table
though yes, we need to have one defined for the dialect or it is an
exception."

---

## 2026-11-29 — Schema building

**Ruling: the ORM can write a database's schema from definitions in code
(`AI_DOCS/2026-11-29-schema-building.md` has the spec). The calls that could
be raised again:**

- **The database stays canonical.** This widens the temp-table exception to
  "the database is the only schema" (`ARCHITECTURE.md` section 1). Schema
  building writes SQL for setting up databases and for people who would
  rather not write it by hand. Once the tables exist, what the scan reads is
  the source of truth. For an existing database the definitions are ignored.
  Only the offline ORM maps the definitions, and only to generate SQL, test,
  and validate. The owner: "the data read from the db after the creation is
  what is canonical source of truth. For an already deployed DB we connect
  to the schema builder definitions are completely unused and ignored."
- **`schema { ... }` blocks never run at class load.** They are stashed and
  run only when schema building is used, results cached. The owner: "We do
  not want to make bootstrap take longer by running the `schema {...}`
  blocks".
- **All or nothing, no transaction.** `new(deploy => 1)` assumes none of the
  schema exists, creates all of it, and throws on any failure. Without it
  `new` only scans. No partial schemas, and no transaction around the build:
  "If we are deploying to a new DB then wiping it and starting over is
  trivial". `deploy` is allowed as this one option name.
- **SQL without a database.** `My::ORM->build_sql(dialect => ..., version =>
  ...)` requires a dialect name. With no version the newest server is
  assumed. No method on table classes, and no file output.
- **Scope, in four commits:** tables, views, the ORM-level block (`sql`,
  `extension`, `enum`, `setting`, portable enum columns), and the offline
  ORM (`db_map_from_schema`, `offline`, views from handles).
- **Real foreign keys** for ordinary tables, with `on_delete` / `on_update`
  and compound keys (`add_foreign_key`). Field options `null`, `check`,
  `collate` (resolved like `db_type`), and table methods `add_check`,
  `add_unique`.
- **Raw SQL** (`schema_sql`, `view_sql`) takes one string or one per
  database, with `depends` so it joins the build order. Raw tables are left
  out of the derived map.

Rejected: building on a live ORM after construction (needs the map rebuilt,
and all-or-nothing makes `new(deploy => 1)` enough), and a transaction
around the build. A schema-diff migration tool is a later TODO.

---

## 2026-11-29 — Lookup table role, Scoped and Unchecked

**Ruling: the lookup table is a role (`DBIx::QuickORM::Role::LookupTable`)
with three implementations: `Identity` (the default, the old class), `Scoped`,
and `Unchecked`, picked with the ORM's `lookup` argument. Row state moves to
`DBIx::QuickORM::RowState` and what `debug => 1` records to
`DBIx::QuickORM::Debug`. `AI_DOCS/2026-11-29-lookup-role.md` has the design.
The calls that could be raised again:**

- **Scoped tags nothing outside a transaction.** So rows read outside one
  are not checked there: stale copies, rows a forked child inherited, and raw hashes from another
  connection all read as canonical. Tagging outside rows would cost a
  fieldhash write per row and take back the speed Scoped exists for. The
  owner, on the fork case: "it would be fine for the fork to consider
  inherited row hashes canon despite the reconnect, but probably not worth
  fixing", and on raw hashes from another connection: "Not worth protecting
  against when using raw hashes, and not a problem for row objects."
- **Scoped rows from before a transaction are canonical again after it, even
  after a commit that changed them.** A table- or key-level generation would
  need the same per-row tag. The owner: "a, clearly document the risk." Users
  who need staleness caught keep Identity, which already drops what a
  transaction touched.
- **Unchecked: `is_canon` is always true.** Row state (deleted, vivified, the
  row methods that need a stored row) still applies, since the Connection
  drives RowState for every implementation.
- **Without a cache, cache options miss quietly** (`cache => 1` misses,
  `db => 0` gives undef, `clear_cache` does nothing), and `caches` says so.
  Croaking would break code written for Identity. **`retain_cache => 1` with
  a lookup table that does not cache croaks**: one setting, plainly
  contradicted. `enforce_canon` is accepted everywhere.
- **One merge-policy hook,** Identity's `merge_or_replace`, chosen over finer
  hooks for speed. A merge only adds fields, so a hook that merges despite a
  difference keeps the stale value (the subclass's risk). Identity may later
  inline its policy when the hook is not overridden, if benchmarks show the
  call matters. The owner: "we can make that decision if it looks like a hot
  path for performance later".
- **Defaults live in the role** (`differ`, `canon_reason`, `lookup_value`), so
  an implementation need not inherit the base class. Role::Tiny installs a
  default even over a parent's method, so the role is composed in an
  implementation's root class only.
- **The lookup table holds its connection weakly.** Whether a transaction is
  open is the Connection's to say (its `txns`, which `enforce_canon` reads),
  never the lookup table's: `in_txn` left the role. An implementation tracks
  only its own per-level data, pushed and popped by the transaction events the
  Connection sends, so no second depth counter can drift.
- **The caller slot lives on a Debug object**, built only for `debug => 1`
  and never loaded otherwise, held by the ORM, Connection, row state, and lookup table.
  Not on the Connection, nor the ORM, which the Connection never refers to.
- **The role keeps requiring `clear`** (2026-11-30), though the Connection
  and `clear_cache` call only `forget`. Identity needs it, and elsewhere it
  costs an empty sub. The owner: "keep".
- **The conformance test stays in `t/lib`** until an outside implementation
  appears, written so shipping it is a move plus POD.

---

## 2026-11-29 — Temp tables and views

**Ruling: the ORM creates temporary tables and views and scans ordinary views.
`ARCHITECTURE.md` section 10.9 has the design, and
`AI_DOCS/2026-11-29-temp-tables-and-views.md` the measurements and roads not
taken. The calls that could be raised again:**

- **Users may declare temp tables and their columns.** This is an exception
  to "the database is the only schema" (`ARCHITECTURE.md` section 1).
  Schema building (creating ordinary tables from code) is a separate branch
  after this one.
- **Temp-object tracking joins transaction management.** Each Connection
  records the level that created or dropped each temp object. This is more
  than the "ordering commits and rollbacks and moving lookup levels" that
  section 1 treats as the limit, and the owner accepted it for consistency.
- **One behavior on every backend.** A temp object created in a rolled-back
  level is gone. A drop in a rolled-back level is undone. On MySQL and MariaDB,
  where temp DDL ignores transactions, the ORM drops after the rollback and
  holds back drops until the outermost commit.
- **Each Connection has its own copy of the map**, made from the ORM's finished
  map. Temp objects go only into the Connection's copy, so hot paths are
  unchanged and a reconnect starts clean. The owner: "if putting the temp
  tables directly into the db map while each connection caries a clone of the
  original scan will make that easier and reduce changes to hotpath code we
  can go that way."
- **Foreign keys from temp tables are map-only.** PostgreSQL, DuckDB, and the
  MySQL family refuse an FK from a temp table to an ordinary one (measured).
  Documented, and extendable later.
- **Column types:** a `db_type` string, else a dialect-keyed hash (MariaDB
  falls back to `mysql`, never the reverse), else the type class's
  `db_type_for($dialect)`, else croak. No `default` key. The owner: "other
  direction is not safe, so mysql does not fall back to maraidb value."
- **No `ON COMMIT` control.** Every backend keeps rows until the session ends,
  which is PostgreSQL's default and the only behavior elsewhere. The owner:
  "If someone wants different behavior later in postgresql they can request
  the feature."
- **No drop in `DESTROY`.** A temp object lives until `->drop`, a rollback of
  its creating level, or the Connection ending. `$orm->temp_tables` and
  `$orm->temp($name)` reach it without the original object, since the owner's
  concern was losing the ability to drop it.
- **Ordinary views are scanned into the map now** (no longer post-MVP).
  Writes to views go to the database, which may refuse them.
- **A given name is checked only against the map.** The owner: "do not
  overengineer, we can assume the map list is correct."
- **`name` and `pk` are named options** on `temp_table` and `temp_view`
  (the source stays positional), per "Required arguments are positional,
  optional ones are named". The first cut had followed the proposal's
  leading `$name`, which broke that ruling. The owner: "agree, named
  params."
- **Names are chosen for schema building, so they survive it.** The table
  builder is `DBIx::QuickORM::SchemaBuilder::Table`, with
  `SchemaBuilder::Table::Temp` as the temporary one (later
  `SchemaBuilder::View` and others beside them). The object handed back is
  `DBIx::QuickORM::Source::Table::Temp`, a subclass of `Source::Table`. The
  dialect methods take general names with `temp => 1`. The DSL tag will be
  lowercase `:schema`. The term is "schema building", never "deploy". The
  owner: "I do not like the term 'deploy', that is DBICs term" and "lets
  figure out the term we will use, I like schema-builder, schema building,
  SchemaBuilder".
- **A handle keeps the temporary table or view it made**, and a call without
  arguments returns that object even once it is gone, never a silently built
  replacement. `rebuild => 1` makes it again explicitly. The owner: "a user
  should not be surprised by operating on a different table than the one
  they first created, even if it is made the same way, it is not the same
  table." State a temporary table cannot carry (a background mode) croaks,
  and `sync` clears it. A row class the handle set carries over.
- **Temp views take SQL, SQL with binds, or any handle.** Views cannot hold
  placeholders (SQLite and DuckDB refuse them, DBD::Pg and DBD::MariaDB fill
  them in client-side), so the ORM writes every bind in as a literal:
  `$dbh->quote` for plain values, a per-dialect `quote_binary` for binary ones.
  The owner chose full binary support from the start over croaking on binary
  binds.
- **PostgreSQL materialized views are scanned as views.**
- **Dropping a temp table a temp view reads passes the database's behavior
  through:** PostgreSQL refuses, SQLite and DuckDB leave a view that fails on
  use. Documented, no dependency tracking.
- **Views may get a declared primary key** (`pks` on `new`, a DSL `pk`
  keyword, `pk` on `temp_view`), so their rows are cached and support `find`
  and row writes. Against the recommendation, which was to wait for a caller:
  the lookup table clears by table name, so a write through a base table does
  not clear a view's cached copy of the same row, and a view row can stay
  canon after the database changed. The owner accepted that hole, documented,
  with linking views to base tables left as a TODO.

Revisit if: a backend changes its temp DDL transaction behavior, or callers
need per-backend lifetimes.

---

## 2026-11-29 — An argument with three states is a named parameter

**Ruling: when a sub must tell "not given" from "given as undef" from "given
a value", that argument is a named parameter (a hash key), never an optional
positional. `exists` says whether it was given and `defined` says whether it
is undef. Do not pass a list of zero or one items (`@class`), wrap one in an
arrayref (`[$self->_class]`), or count `@_` to find it. This covers private
subs too. Add the key to the sub's named options when it has them, or add
named options after its ordered arguments. Flag a conversion that is hard.**

The row class override needs all three states: the table's class, undef for
row data, or a class. Passed as `@class`, it spread through `Handle::_class`,
`_row`, `_row_builder`, `_primitive`, `_find`, `_find_or_insert`, and
`Role::Source::results`, and every reader had to know the trick. A hash key
says the same thing plainly. This extends "Required arguments are positional,
optional ones are named" (2026-11-21) beyond the public API.

The owner also made `row_class` a public option of the CRUD operations that
return rows, rather than keeping it private ("C"), and changed
`Role::Source::results` to take it as an option although it had shipped. The
dist is experimental, so the docs describe only the new form and `Changes`
records the change. With `data => 1` too, `data` wins.

Not covered: an accessor where no argument reads and one argument writes, and
forms that differ by argument count where undef is an error rather than a
value (`clear_cache`, `clear_cache($table)`, `clear_cache($table => $pk)`).

Revisit if: building the options hash shows up as a measured cost on a hot
path.

## 2026-11-28 — cas_update on a hashref may lose the inserted mark

**Ruling: `$orm->cas_update` on a plain or `bare` hashref carries the row's
inserted-in-this-transaction mark from the given hashref or the row's cached
copy. When neither carries it (say a hashref fetched again with `bare` after
`clear_cache`), the returned row data cannot, and if a rollback undoes the
insert it may still report being in the database. This narrow case is
documented, and callers find the row again before relying on it.**

Rejected: tracking inserted keys per transaction level so the mark survives
without a cached copy. It needed key-change tracking and invalidation on
deletes, bulk writes, and foreign-key cascades, still had seven edge cases
after nine review rounds, and could wrongly report a surviving row as gone
(a key changed by a trigger, or keys equal under a collation). Also rejected:
continuing to chase those cases. The owner chose the simpler code with one
clearly stated limit.

Revisit if: the missing inserted mark bites real code that writes hashrefs inside
transactions after clearing the cache.

## 2026-11-28 — A database is scanned once per process unless rescan is given

**Ruling: the first scan of a database in a process is kept, and every later
`new` without a `db_map` starts from a copy of it. `rescan => 1` scans again.
The cache is keyed by which database the connection reaches and what the
session sees of it (server, database, user, namespace, search path or active
roles, or the database file), holds the raw scan before any argument is
applied, and never covers an in-memory SQLite or DuckDB database.**

The owner asked for "a dbmap cache that is automatically kept and used,
unless `rescan => 1` is given to the qorm constructor, so that scan only
happens the first time in a process, or when requested (because someone knows
the db changed)". Building an ORM inside a running process rescanned the
database each time, about 6 ms on PostgreSQL, where DBIx::Class only clones a
schema it already compiled.

Of the options (on by default with `rescan`, on by default with a cheap
staleness check where a database offers one, or opt-in), the owner chose on
by default: "if someone is writing a migration or changing tables while the
process is running they can restart their process or add the rescan flag. A
long running server is likely to be bounced or told to reload during an
update or migration that changes tables, and in a migration script you can
write the rescan in as needed. The most common case will be long running
processes that need to reconnect due to expired connections or similar, and
if that happens at the start of a web request the extra scan time is cost we
do not want to pay when we are not expecting a change."

Revisit if: stale maps after a schema change in a running process become a
common report.

---

## 2026-11-28 — Who made row data stop being canonical, canon_status

**Ruling: with `debug => 1` given to `new` (off by default), the public APIs
that may write or replace canonical row data record their caller in a slot on
the lookup table, set as
`local $lookup->{caller} = [(caller(0))[0 .. 3]] if $lookup &&
!$lookup->{caller}`, so the outermost such call is the one kept, as a frame
of package, file, line, and the call. When a hash stops being canonical, the lookup table notes the cause
and that caller on the old hash. `$orm->canon_status($table, $row_or_data)` is
a primitive reporting it, and `$row->canon_status` delegates to it. The
non-canonical croak names the cause, and "Last replaced by SUB call in FILE at
line LINE" when the caller is known. Without `debug` nothing is recorded:
`canon_status` still gives the cause it can work out (a hash another one has
replaced is `replaced`, with no `by`), and the croak says to construct the ORM
with `debug => 1` to record the call.**

The owner's design: "any public API that may result in row data being written
sets it to their caller, then it clears when they go away, nested calls do not
change it cause the outermost 'might change it' call is the one we care about"
(likened to `Test2::API::Context`). "It is not worth it to walk the call stack
from the point where the hash is replaced, and if something fails to write the
tag then the error message can just omit the 'Last refreshed by SUBNAME call in
FILE at line LINE' part of the error message." On the helper: "Can we do A and
B, with A delegating to B treating the functionality as another primitive?"
(A the row method, B the ORM method).

Notes are written only when a hash stops being canonical, never on an ordinary
ingest: a fieldhash write measured 0.84 µs, about 27% of a cached fetch of
many rows. Clearing a whole table or the whole cache records its caller once
instead of walking the entries, reported as the last clear rather than as the
cause. A rollback records nothing, and a field fetched through `field()`
records no caller, since its frame is the row role's own wrapper: the
complexity auditor flagged a per-entry rollback pass and a file-based frame
search as more machinery than the diagnostic is worth, and both were dropped.

Recording moved behind `debug` after measuring its cost on writes. The owner,
on the fixes for it: "I want 1, 2, 3, and 4, off by default opt-in with
'debug => 1' and docs explaining the slowdown it causes and a realistic
determination of how much that slowdown will matter in the real world." Every
single-row update paid for the slot, a second slot set by the ORM method the
row method calls, and a note, about 3 µs of the 9 µs an update had slowed on
SQLite. The three no-cost fixes stay on for everyone: an update works out its
read-back list and its row cache keys once, and a row's write sets the slot
once. Without `debug`, a copy that was never canonical and a hash another one
replaced cannot be told apart, so both report `replaced`.

The frame is a slice of `caller(0)`, not the whole list or `[caller]`: on the
owner's question whether to "fetch the larger caller, but only record the
items it returns that we care about", slicing measured 0.187 µs against 0.215
for the 11-element `[caller(0)]` (trimming afterwards with `splice` was
slower, 0.248), and keeps the method name `[caller]` would drop.

Revisit if: a common decanonization path keeps reporting `not_cached` or no
caller with `debug` on, so the message does not help in practice, or the cost
of `debug` grows enough that turning it on to chase a stale row changes the
behavior being chased.

## 2026-11-28 — auto_omit replaces leaving JSON out by default

**Ruling: nothing is left out of default selects unless asked. `auto_omit =>
{types => [...], db_types => [...]}` (in `new`, or `auto_omit types => [...],
db_types => [...]` in an `orm` block) leaves out fields whose `orm_type` is or
inherits from a named ORM type, or whose base `type` is a named database
type. Primary, unique, and foreign key fields stay, a table without a primary
key keeps every field, and a table named in `omit` or `default_fields` keeps
what those say (a bare `omit;` in a table class selects every field). Types
declare nothing about being left out.**

This replaced a branch that left JSON out by default through a type method.
The owner: "I think that we are solving the problem wrong with our omit json
by default branch work. Lets undo it ... We should instead add an auto_omit
new() and dsl option that allows us to specify by ORM Type, or database type
that we automatically omit fields of that type, none by default, allowsing
someone to opt in to things like omitting json." And: "auto_omit by orm and
db type is probably less surprising and better than making types declare they
omit or not." The abandoned branch is kept as `refs/backup/json-omit-final`.

Rulings made on that branch that still hold, since they decide what a fetch
holds and apply to `omit` and `default_fields` too:

- **A write returns the fields it set.** Where the database has `RETURNING`,
  `insert`, `insert_many`, and `update_row` read back the default fields plus
  every written field, as the database stored them. Keeping the sent Perl
  value instead was rejected: the database can normalize it (MySQL reformats
  JSON). It covers every written field, so there is one rule.
- **An update also reads back the fields the row held, and so does a
  `refresh` without `fields`.** Copying the held values from the old row data
  instead was rejected: a trigger or generated column could change them.
- **A `cas` on a field the row has not read still croaks**, saying to read it
  first or select it with `fields`. Fetching it just before comparing was
  rejected, since it would compare against a value the row never saw. So was
  quietly dropping it from the comparison.
- **A given `db_map` keeps the default fields it carries**, including ones an
  earlier `auto_omit` set, even when the new ORM's arguments differ. `omit` or
  `default_fields` changes them. The owner: "fixing it would be
  overengineering for an uncommon use case. We can do A later if people end
  up needing it." Option A was marking automatic default fields in the map
  and working them out again.

Revisit if: users want a type to be left out wherever it is used, or the
per-row fetch on read surprises them in loops.

## 2026-11-28 — A read lacking fields the canon hash holds replaces it

**Ruling: when a read returns a row whose canon hash holds a field the read
lacks, the read's data replaces the canon hash, even when every field both
hold agrees. Row objects holding the old hash keep their fields, but are no
longer canon, so a write through one croaks until it is refreshed (or written
with `cas_update`). A read holding every field the canon hash holds still
adds its new fields in place when nothing changed. The croak says the row
data is no longer canonical, most likely because the row was fetched again
elsewhere, and how to go on.**

Before, an unchanged read merged into the canon hash and left the fields it
did not select in place, unverified: a value changed by another process in a
field the read skipped stayed marked canon. Alternatives rejected: dropping
the unverified fields from the canon hash in place ("not A"), reading back
the fields cached copies hold on every select ("Not C"), and keeping the
merge. The owner: "if we fetch a new copy of a row data, and it is missing
fields the canonical copy already has, we do not merge, we replace the
caninical copy. That way rows that already expect to have those fields still
have the old hash that does have the fields, they are just not canonical and
need to cas or refresh to fetch all the fields they need." Shown that a
listing after an insert can then refuse a write through the inserted row, the
owner kept it: "I suspect it will be very rare, documenting and giving it a
good error message (no longer canonical, use refresh, the row data was
fetched in code somewhere else leaving it stale here) should be sufficient."

Follow-up, the same day: the review of master showed the croak in common
sequences once `auto_omit` is on (insert a row with its JSON, list the table,
then update the row, or read the JSON, list, then update). The owner kept the
rule and had the Quickstart and Caching pages say so plainly, with the fixes
(refresh, `cas_update`, or a listing whose `fields` names every field the row
holds), instead of calling it rare. Rejected: writes reading back only the default fields (it removes
only the first sequence and gives up reading back what was just written), and
dropping omitted fields from the canonical copy in place (ruled out before).

Revisit if: the croak keeps biting code that does not omit fields.


## 2026-11-28 — data_only keeps the row cache, bare skips it

**Ruling: `data_only` does not imply `no_cache`. Its table rows are still
ingested, and each hashref is the lookup table's own copy. The handle
modifier `bare` is `data_only` plus `no_cache`, for hashrefs the cache never
sees.**

A benchmark showed `data_only` reads slower than `no_cache` row objects (2.6
against 1.5 µs a row on 1000 rows), since ingest is most of the cost. The
owner kept `data_only` as it is ("Data_only does NOT imply no_cache, keep it
that way, but document it more clearly") and asked for a modifier doing both,
choosing the name `bare` over `plain`, `detached`, and `raw_rows`.

Revisit if: callers keep reaching for `data_only` as the fast path and the
documentation does not steer them to `bare`.

## 2026-11-27 — via: follow a key the map does not know

**Ruling: everywhere `link` is taken, `via => {our_field => their_field}`
gives a link that needs no foreign key in the map. That covers `follow_fk` on
the ORM, rows, and aggregate rows, `insert_fk` and `insert_many_fk`, and
joins. Both tables must be in the map and every named field must exist on its
side, so typos still croak. `via` with `link` croaks. Single or multi comes
from the target fields, as for a mapped key. For `insert_fk` the new rows'
right-hand fields are filled from the parent's left-hand fields, and the
children-only check does not apply.**

    my $editor = $post->follow_fk('users', via => {editor_id => 'id'})->only;
    $orm->handle('posts')->join('users', via => {editor_id => 'id'});

The owner asked for it ("I think we should add that capability without
forcing someone to add the fks to the db map itself"), chose scope "a", then
the name: "agree, 'via'". `fks` on `new` stays the way to declare a key for
every caller.

Rejected names: `with_link` and `assume_link` (close to `link`, or long), `on`
(SQL's `ON` takes any condition, so it stays free for that), `using` (SQL's
`USING` means same-named columns), `by` (taken by `find_or_insert`), `fk` (the
DSL's field option).

---

## 2026-11-27 — having names computed columns on every database

**Ruling: `having` may name a computed column on every database. On MySQL and
MariaDB the name goes to the database as written, since they accept a select
alias in `HAVING`. Elsewhere (PostgreSQL, SQLite, DuckDB) the ORM replaces the
name with the column's SQL, binds included. A string or `sql()` `having` is
sent unchanged.**

Measured 2026-11-27 (1M rows, 2,000 groups, every local server version):
MySQL, Percona, and MariaDB compute a repeated aggregate twice. The expression
repeated in `HAVING` costs 10-30% over the alias, while the alias costs the
same as no `HAVING`. PostgreSQL merges identical aggregates, so repeating
costs nothing there. MySQL bug 103869 records the double computation (open).
The owner: "I would prefer B if there are optimizations we would miss without
it", then "b".

Corrected after review: SQLite and DuckDB also accept the alias, and only
PostgreSQL rejects it. They keep the substitution anyway: SQLite lets a table
column of the same name win over the alias, and DuckDB takes the default
(`having_uses_alias` false).

Rejected: substituting on every database (one code path, but it loses the
MySQL/MariaDB alias optimization), and leaving `having` as written (the
PostgreSQL trap stays).

---

## 2026-11-27 — insert_fk and insert_many_fk: insert rows linked to a row

**Ruling: two methods insert rows linked to an existing row by a foreign key,
filling the link fields from that row. `insert_fk` inserts exactly one row and
returns it (through `insert`). `insert_many_fk` inserts any number (through
`insert_many`) and follows the insert_many ruling: an arrayref outside void
context, `count => 1` for a count, nothing in void context.**

    my $post  = $alice->insert_fk('posts', {title => 'One'});
    my $posts = $alice->insert_many_fk('posts', @rows);
    my $n     = $alice->insert_many_fk('posts', link => {id => 'author_id'}, count => 1, @rows);

    $orm->insert_fk(users => $alice, 'posts', {title => 'One'});
    $orm->insert_many_fk(users => $alice, 'posts', @rows);

- **Arguments: the other table, then options, then rows.** After the table, a
  plain string is an option key and takes the next argument as its value (a
  hashref too, as `link`'s). Every other unblessed hashref is a row. Options
  may sit anywhere among the rows. Unknown keys, a key with no value, and
  anything else in row position croak. This is a deliberate exception to the
  argument-order ruling (options after the payload): the rows are a list and
  come last. The owner: "Ok to make exception to argument order ruling."
- **`link` resolves ambiguity exactly as `follow_fk`'s does**
  (`{my_field => their_field}`). Without it there must be one key. Every other
  option passes through to the primitive, checked up front so errors name the
  method called: `raw`, `data`, and `as_given` for `insert_fk`, and `raw`,
  `data`, and `count` for `insert_many_fk`.
- **Names pair with `insert`/`insert_many`** (`insert_many_fk`, not
  `bulk_insert_fk`). The owner chose both forms: "most of the time the main
  use cases are 'We want to insert one related row and return it to work
  with' and 'we have many to insert, we do not need them all now'".
- **Examples write `'posts', link => ...`, never `posts => link => ...`.** The
  owner: "the => on both sides of a string is weird and not common in perl."
- **Children only.** The inserted rows point at the row given: only keys of
  the other table to this one count. A `link` that points from the given row
  (the parent direction, which would need an update of that row) croaks,
  saying why. So a self-referencing table needs no `link`
  (`$alice->insert_fk('users', {...})` sets `referred_by`). Insert a parent
  yourself, then update the row. The owner: "a".
- **A row that sets a link field croaks,** even with the parent's own value:
  the link fields belong to the parent, and no comparison rules (deflation,
  value markers) are needed. It can relax to "croak if different" later
  without breaking callers. The owner: "b".
- **Parent side, as `follow_fk`:** a linked field missing from the parent's
  data is fetched with one `refresh_row`, croaking if the row is gone. A NULL
  linked value croaks. A parent not in the database (vivified or deleted, as
  its row state says) croaks before anything is sent. No query checks that
  the parent exists beyond the database's own constraint.
- The manual pages, the DBIC page included, show the new methods.

Rejected: inserting through a `follow_fk` handle (new handle state, and an
exception to handles croaking on a `where`), and one method whose return
shape depends on the row count.

---

## 2026-11-25 — Review-flag round: strict transactions, AutoCommit, background queries, SQLite foreign keys

**Ruling: a failed statement inside a transaction marks it failed, and nothing
is sent but a rollback until it is rolled back; committing it rolls back and
croaks. Every connection runs with AutoCommit on. aside and forked queries
cannot be started or read with a transaction open. The ORM turns SQLite's
foreign keys on. Smaller rulings below.**

From the second-opinion review of the MVP (review "mvp2"). The owner: "a lot
of these red flags found in review are things where solutions may not need
my input ... walkin discussiion mode for any flags (red or yellow) that truly
need my input, ones that are clear bugs with obvious non-complex solutions go
ahead and fix."

- **Failed transactions (strict, every backend).** A statement that fails
  while a transaction is open marks the innermost transaction or savepoint
  failed. While it is marked, every statement but a rollback croaks; a
  commit of it rolls it back and croaks. Rolling back a savepoint clears its
  mark, so a nested `txn` is the way to catch an error and carry on. Found
  as PostgreSQL reporting a commit of an aborted transaction as success, and
  a MySQL deadlock inside a savepoint ending the whole transaction while the
  ORM kept it open. The owner: "can we also have our internal machinery that
  sends statements see failures and mark any active transaction so that it
  never mistakenly gets assumed to be comitted?" then "a". Code that catches
  an error inside a transaction without a savepoint and carries on now
  croaks at commit on every backend, where MySQL and SQLite used to commit.
- **AutoCommit.** Every connection must have AutoCommit on, which under DBI
  also means no transaction open; credentials force it on and croak when
  attrs turn it off. The owner: "we can enforce autocommit, and croak if a
  dbh passed in has a transaction already in place. If someone tries to
  override AutoCommit in attrs passed in we croak telling them not to."
- **aside and forked in transactions.** Starting one, or reading its
  results, with a transaction open croaks. One started before a transaction
  can be read after it ends; its rows may be stale if the transaction
  touched the same rows. The owner: "there is a valid use case of sending an
  aside or forked to fetch data from one table while a breif txn operates on
  another ... We will not attempt to protect people from using aside/forked
  on the same table a txn operates on while we wait to fetch their results.
  But starting or fetching aside/forked with a transaction open is always
  forbidden".
- **Unknown outcome.** When a commit or rollback statement itself fails, row
  state follows the rollback rules as a guess; the docs say to re-read the
  rows touched. The owner chose this over marking rows unknown.
- **SQLite foreign keys.** The ORM sends `PRAGMA foreign_keys = ON` on every
  SQLite connection, including a dbh passed in. This is a connection-scoped
  pragma, not a transaction setting, so it does not conflict with stating
  the isolation level per transaction. The owner chose it over documenting
  SQLite's default.
- **and/or with no where** croak, pointing to `where`. The owner: "c, and()
  probably should get the same treatment."
- **ORM class merging.** `new()`'s `types` merge per field and `fks` per
  target table into the class's; `omit`, `default_fields`, and `row_classes`
  replace per table.
- **row_namespace** classes must do DBIx::QuickORM::Role::Row, or `new`
  croaks naming the table and class.
- **DSL registration.** A package is its table's row class only once its
  `row` block runs (either order with `table`); `:row` with no `row` block
  gets the default row class. The owner: "do not register until block is
  run".
- **Missing fields on a row that is not canonical** are fetched without
  touching the row cache and merged into the row's own data; the row stays
  not canonical. This includes an `as_given` copy, which no longer becomes
  canonical by reading a missing field.
- **find_or_insert** croaks on an undef `by` value. **find** never writes;
  a row object passed in may show what the read found. **MySQL's repeated
  daylight-saving hour** is documented as ambiguous for TIMESTAMP, with how
  to run in UTC.

*Amended 2026-11-26: `enforce_canon` and `datetime_parsers` can be changed on a
live ORM (`set_enforce_canon`, `set_datetime_parsers`, validated as `new`
validates them); `db_map`, `retain_cache`, `isolation`, and `time_zone` stay
fixed at construction. The owner: "Enforce_canon, and datetime parsers make
sense being settable, the others do not. I could see people temporarily
turning off canon enforcement and adding datetime parsers or reordering
them."*

Revisit if: the strict failure rule blocks a real pattern that a nested txn
cannot express, or the SQLite pragma breaks a database that relies on
foreign keys being off.

## 2026-11-25 — Errors: no Carp globals; pass the caller frame down

**Ruling: no Carp globals or package magic (`@CARP_NOT`, `%Carp::Internal`,
`$Carp::CarpLevel`) in this distribution. Use `croak` where it reports the
caller, `confess` where a trace serves better, and for a known deep chain
capture `[caller]` at the public entry and pass it down to where the error
is thrown (`_croak_at`).**

The owner (2026-11-23): "I want to avoid messing with CARP internals,
globals or magic package variables in our packages that do this, they
alwasy end up complicating things and exposing more and more edge cases."
On 2026-11-25 the owner asked to remove the last `@CARP_NOT` (in
DBIx::QuickORM) while keeping reasonable error messages. Frames are passed
for `follow_fk`, the joins' foreign key links, and `find_or_insert`; rarer
misuse errors reached through a handle report a QuickORM file and line, and
their messages name the mistake.

*Amended 2026-11-25: a public entry that reaches many errors in other modules
may instead wrap its work in `eval` and rethrow with the caller's file and
line appended (`_rethrow_at`); the error keeps its own location. `new` does
this. The owner: "What about wrapping the code inside new() that is likely to
hit exceptions like this in eval, and then re-throwing with the file+line
where new was called appended to the message?" then "do it, and add this as
an option for other locations that have similar issues, but no need to
audit/fix other locations at this time."*

*Amended 2026-12-02: the two helpers live in `DBIx::QuickORM::Util` as
`croak_at` and `rethrow_at`, exported on request, and every module that uses
them imports them and calls them by their short names. The owner, on the
fully qualified `DBIx::QuickORM::_croak_at()` calls: "remove the _ since the
utility can document what it exports publicly, and the modules that import
them do not need to document them. Then fix the calls not to be fully
qualified."*

*Amended again 2026-12-02: Util also holds `is_marker` and `is_sql` (which
replace four private copies of the value-marker tests) and `load_class`. Util
and Value export through Importer (`use Importer 'Importer' => qw/import/`),
and every module that imports from them ends with `no Importer;`, so the
imported functions are not also callable as its methods. The owner: "We should
use Importer.pm for our exports where possible."*

Revisit if: users report errors pointing inside the distribution for a
mistake they commonly make.

## 2026-11-25 — Round 4: handles cache their query until clear; \"SQL" in fields

**Ruling: a handle is stateless until its query is sent; then the results
stay on it until `$h->clear`. Every `iter` is a new iterator over that one
query with its own position. `next` and `reset` on a handle work again.
`fields()` takes `\"SQL"` as shorthand for `sql("SQL")`.**

- **One query per handle.** The first read (`first`, `last`, `all`, `only`,
  `ready`, `next`, `reset`, or `iter`) sends the query once. The iterators
  share a plain query hashref (rows, build, pending, error); each keeps its
  own index and `state`. No query-state class.
- **`iter`** returns a new iterator over the shared query every call; it
  never sends a second query.
- **`next` and `reset`** on the handle delegate to the handle's own iterator,
  like `first` and `last`.
- **`$h->clear`** drops the cached query and the handle's own position in
  place, so the next read sends the query again. It returns nothing and
  leaves the lookup table alone (`clear_cache` clears that). Iterators
  already returned keep the old rows.
- **Modifiers** still return clones without the cached query.
- **Background modes** run one query per handle, however many iterators read
  it. Collecting through any iterator collects for all. The last iterator
  freed before collection cancels it. The busy croak stays as it was: a
  second `iter` does not hit it because no second query is sent.
- **`\"SQL"` in `fields`** is a computed column's raw expression, same as
  `sql("SQL")`, and only there. Insert and update values do not take it: a
  scalar ref there is ambiguous with JSON's `\1` and `\0`. `having` and
  `order_by` already take SQL::Abstract's `\"..."` literals; `group_by` takes
  field names only.

The owner, on iteration: "can iter() on first call on a handle that has not
yet made an iterator cache the rows and/or hashrefs, and pass that to each
iter created so that it does not need to resubmit the query or re-fetch
results, but eahc iteratro has its own index and similar, just share
relevent things: rows, pending, error, ...?, maybe as a $query_state hashref
that is shared by iterators? --- This would slightly change a ruling, it
would mean that a Handle does have some state that changes without a new
clone being returned, but that state is only "query sent or not + results",
and we can add a ->clear method to clear that state and force a re-query.
Essentially "Handles are stateless until query is sent, then results are
cached in the handle until cleared" this would then also make it so that the
handle can have 'next' and 'reset' work again (delegating to the internal
iterator)." Then: "do parts 1 and 2, the shared position issue is not why I
changed things ... The handle having a state for ->next is no different or
more risky than any iterator having such a state. Someone passing the handle
around and using ->next in multiple places is already doing something
silly." Then: "Agree on iterator and handle forms too".

The owner, on #59: "Would it make sense to support \"sql string" as a
shortcut for sql("sql string") in fields? Anywhere else we use sql() where
\"sql" might make sense to support? not anywhere that might be ambiguous."
Then, on limiting it to `fields`: "1 agree".

This SUPERSEDES the 2026-11-24 "Handles keep no iteration state; iter is
always new" entry, and through it the 2026-11-23 "A handle's iter is its own
iterator; new_iter is independent" entry. `new_iter` stays removed.

Also this round: "gap" is a banned word in the shared audit <!-- banned-words-ok -->
(`~/projects/Agents/agent_scripts/audit-banned-words`; write caveat,
limitation, or missing case). The daylight-saving use in
`lib/DBIx/QuickORM/Type/DateTime.pm` is exempt through the script's
`banned-words-ok` marker on that line. The owner: "add to agents repo, allow
datetime exception".

Revisit if: callers trip over a handle's shared position, a cached query
holds rows longer than callers expect, or a scalar ref gains a meaning in
`fields` that clashes with raw SQL.

---

## 2026-11-24 — Yellow-flag walk: insert_many returns an arrayref, row_class_name, handle find_or_insert

**Ruling: the owner's yellow-flag walk changed three things and accepted the
rest of the flags:**

- **`insert_many` returns an arrayref outside void context.** In void context
  it inserts, sends no `RETURNING`, and returns nothing. Otherwise it returns
  an arrayref of rows (of row data with `data => 1`), and croaks where the
  rows cannot come back (MySQL keys not given, a keyless table without
  `RETURNING`), pointing at `count => 1`. `count => 1` returns the number
  inserted on every backend and never adds `RETURNING`; with `data` it
  croaks. The `returning` option is removed, with no alias. An empty list
  returns `[]` (0 with `count`) and sends nothing. `$h->all` stays a list.
  The owner: "insert_many should probably always return an arrayref in
  non-void context, an arrayref of rows, or an arrayref of hashes. Passing
  aroudn the arrayref is more efficient then passing around a list." Then:
  "$h->all stays list because it is often used in a loop. insert_many should
  only return count when asked for a count, it should not depend on what the
  backend supports, we want portability and predictability. If called in
  void context no return, called in non-void default is to return an
  arrayref, croak if no returnign available. Add option 'count => 1' if you
  want the number of inserted rows, but not the actual row objects, which
  works even without returning." Then: "agree".
- **`row_namespace` warns on an invalid name; `row_class_name` names the
  class.** A table whose derived class name part is not an identifier warns,
  naming the table and the part, and keeps the default row class. The
  constructor option `row_class_name => sub { my ($table) = @_; ... }`
  returns the part after the namespace in place of the default rule; undef
  skips the table quietly, and an invalid part warns the same way. The DSL's
  `override()` takes it. The owner: "we should warn for invalid names, also
  we should have a table2name callback option ... input is the table name,
  output is the table name in package form (no ::, just the table part of
  the package name)", then "3c: row_class_name is fine".
- **Table handles have `find_or_insert`.** `$h->find_or_insert(\%data, by =>
  [...], %opts)` uses the handle's table and row class (`data_only` and
  `row_class` apply) and croaks on join and query handles, like the other
  table primitives. The owner: "handle should get a wrapper to make
  find_or_Create on a handle with a table easy", then "3d: correct".

An arrayref is cheaper to pass around than a list, and a count only on
request keeps the return portable instead of depending on what the backend
supports. A silent skip hid a misnamed table; a callback covers naming rules
the default cannot guess.

Revisit if: callers need the rows back on MySQL with auto-increment keys, or
handles need more of the ORM-only helpers.

---

## 2026-11-24 — Round 3: row state follows the transaction, a stated isolation level, a three-method lazy DateTime

**Ruling: the owner's round-3 walk adopted these:**

- **Key cache dropped.** Row state holds only `deleted` and `vivified`; the
  lookup key string is built each time it is needed. This withdraws the
  cached key of the 2026-11-24 row-state entry. The owner: "a".
- **Inserts are tracked per transaction level, like deletes.** An insert
  inside a transaction records its row hash in that level; a rollback of the
  level unmarks its deletes, then marks its inserted hashes vivified (not in
  the database, insertable again); a savepoint commit carries the record up,
  a root commit drops it. The owner: "a". A row inserted and then updated or
  refreshed in the same level gets new row data the level never recorded;
  option C covers that missing case: `update_row` (and so `cas_update`) and
  `refresh_row` given a row carry the insert record to the new hash
  (`LookupTable::carry_inserted`). The owner: "C".
- **`find_or_insert` keeps `raw`,** with the caveat that `raw` `by` values
  must already be in database form exactly, or the find misses and the
  insert fails on a duplicate key. The owner: "agree, keep it, caveat".
- **Every root transaction states its isolation level.** The level is the
  `txn` call's `isolation`, else the ORM's new `isolation` argument, else
  `read committed`, sent through the dialect's `begin_sql` each time a root
  transaction opens; no session-level `SET` at connect. `'server'` sends a
  plain `BEGIN` and leaves the server's default. SQLite and DuckDB cannot set
  a level: by default they send nothing extra, and an explicit level still
  croaks when the transaction opens (dialect fact `supports_isolation`).
  Savepoints inherit. This supersedes "without it the level is the
  database's" in the 2026-11-23 isolation ruling. `find_or_insert`'s
  snapshot limit (a concurrent insert's row stays invisible, so the error is
  rethrown) now applies only to a stronger level someone opts into. (The
  session-level part is superseded by the 2026-12-16 ruling on the session's
  isolation baseline.)
- **Bulk delete can mark what it deleted.** `$h->delete(mark_deleted => 1)`,
  off by default, learns the deleted rows' primary keys and marks held rows
  for them deleted through `gone`, recorded per level so a rollback undoes
  it. The table is still forgotten as for any bulk write (the 2026-11-21
  bulk-write ruling stands; auditor flag 18). PostgreSQL, SQLite, DuckDB,
  and MariaDB append `RETURNING <pk>` (dialect fact
  `supports_returning_delete`); MySQL runs `SELECT <pk> ... FOR UPDATE` with
  the same `where`, then the same `DELETE`, in its own transaction when none
  is open. At `READ COMMITTED` a row another session commits between the two
  statements can be deleted unmarked; documented. A keyless table croaks.
- **Ruling (d) of 2026-11-24 reworded:** generated values are deflated by
  the normal rule; `raw` never skips them. The owner: "a".
- **API odds:** `find_or_insert` checks every field name up front, hit or
  miss; `insert_many` with no rows returns 0 (an empty list with
  `returning`) and sends nothing (now `[]`, or 0 with `count`: see the
  2026-11-24 yellow-flag walk); documented as they are: a keyless
  vivified row's `is_canon` (the row's answers false, the ORM's croaks), and
  that the primitives with `enforce_canon => 0` bypass the row-lifecycle
  guards (not recommended). The owner: "agree on recommendations for all 4".
- **The lazy DateTime is a blessed closure with three methods:** `datetime`
  (a copy to change), `datetime_ref` (the DateTime itself; discouraged, for
  reads), and `string` (ISO 8601, for display only, never sent to the
  database). It stringifies to `string`, is always true, and `<=>` and `cmp`
  compare through `DateTime->compare`, so `==`, `eq`, `sort`, and the rest
  derive. No `AUTOLOAD`, installed methods, mutator rule, void-context
  croaks, lazy-argument unwrapping, `isa`/`can` overrides, or
  `qorm_datetime`. The type unwraps a lazy value with `datetime_ref` and
  never trusts its string. This supersedes the 2026-11-23 performance
  round's installed methods and `AUTOLOAD`, and the 2026-11-22 entry's
  mutators returning copies.
- **Private calls within the distribution are fine.** Any DBIx::QuickORM
  module may call another's private methods where it makes sense; a method
  goes public only when users would want it. `require_type($type,
  $context)` and `load_row_class($class)` are now public on the ORM, with no
  aliases.

The owner on isolation: "the ORM does not need to let transactions do the
default the dialect does. If anything we should pick the default an ORM does
for any transaction across backends for consistency, and someone can opt-in
to an alternate if they need it." Then: "can we specify the isolation level
every time we start a transaction in case someone messes with the setting?
Or a setting gets injected into sql somewhere?" Then: "agree, make sure it
gets documented well in transaction docs, the manual and the module docs."

On bulk delete: "agree, adopt, document how it is slower/harder on mysql due
to lack of 'returning'".

On the lazy DateTime: "I think our Lazy wrapper has actually become too
complicated. The fact we are adding all this, and have AUTOLOAD at all is a
problem. ... Stringify to a sane string. Blessed coderef that returns the
DateTime object. Methods: ->datetime_ref: returns the actual datetime inside
the sub, documented as discouraged, but fast for read-only operations,
->datetime: returns a clone that users are then free to mutate in place,
->string: get the string that we stringify to. No other methods. Our
internal tools can use ->datetime_ref to avoid cloning in operations that do
not mutate things ..." On the string: "the string is only used for printing
and perl code ... inflate/deflate just need to be smart enough to not trust
the ->string or "$lazy" value". On calls such as `->year`: "->year becomes
->datetime_ref->year ... accept it, it is the better way". On comparisons:
"how hard would it be to override eq and == to make them do real
comparisons", then "add it, agree, and adopt the simpler approach".

On private calls: "DBIx:QuickORM modules can call private methods on
eachother where it makes sense, they are all the same unit. Thats said some
of these look like they would be useful as public interfaces, like
require_type and load_row_class."

The key cache's benchmark was a net loss on reads (ingest paid to store it;
only `is_canon` gained). A rolled-back insert left a row saying `is_in_db`,
asymmetric with deletes. Each server's own default level made the same code
behave differently across backends, and a session setting could change it
unseen. The lazy wrapper had grown an `AUTOLOAD`, installed stubs, a
mutator naming rule, argument unwrapping, and `isa`/`can` overrides to pass
for a DateTime.

Revisit if: `datetime_ref` misuse (changing the shared DateTime) shows up in
practice, a backend's stated level costs a round trip that matters, or
`mark_deleted` on very large deletes needs streaming keys.

## 2026-11-24 — Docs-feedback round: row lifecycle, find_or_insert, row_namespace

**Ruling: the owner's walk through the documentation feedback adopted these:**

- **Row lifecycle:** `$orm->vivify($table => \%fields)` builds a row not in
  the database; rows gain `is_in_db`, `was_deleted`, `insert`, and `modify`.
  `update`, `cas_update`, `delete`, and `refresh` croak on a row not in the
  database; `insert` and `modify` croak on one that is. `is_canon` is false
  for such rows.
- **Row state lives in a fieldhash keyed by the row data hash, never in
  it** (option 3): deleted, vivified, and the cached typed or compound key.
  (Amended 2026-11-24: the cached key is withdrawn; see "Round 3" above.)
- **`data_only`:** a handle modifier, shorthand for `row_class(undef)`.
- **`row_namespace`:** a constructor argument giving each table a row class
  named from the table under a namespace; explicit `row_classes` win.
- **`find_or_insert`:** `$orm->find_or_insert($table => \%fields, by =>
  \@fields)`, `by` defaulting to the primary key; it finds, else inserts in a
  savepoint, and on a failed insert finds again.
- Declined: a `delete_cascade` helper. The docs point at `ON DELETE CASCADE`
  in the schema instead.
- Review flags agreed: (a) a clear in the root transaction applies to the
  outside level on commit; (b) `load_class` is a public class method
  (*amended 2026-12-02: it is the function `load_class` in
  `DBIx::QuickORM::Util`; the owner: "load_class should probably be moved
  to util, just because it is documented and used this way does not mean it
  is correct"*); (c) a
  `types` hashref without `class` keeps the field's type; (d) `raw` covers
  only the values given, generated values are always deflated (reworded
  2026-11-24: deflated by the normal rule; `raw` never skips them); (e) the
  Aggregates manual notes that `date_trunc` is PostgreSQL's.

The owner on the row lifecycle (#46): "we also need an ->is_in_db or
->was_deleted or both, something to tell is a row is actually stored, if it
was stored but is not anymore, etc. Like if a refresh comes back null, etc.
->is_canon should be false when either of those is false. -- We probably
also need a my $row = $orm->vivify(table => {}) which creates a row not
stored int he db, and ->insert can be called on it, same for rows that are
already created but not in the db (possibly due to deletion). ->update on
such rows should fail (have to insert first) but we can have a ->modify()
that only works on rows not stored in the db, and it lets you modify the
fields before you later insert it (directly modifies the hash, which is safe
since it is not a cached, shared, or canonical hash, it can copy it to make
the modifcation in case it was a deleted row and there could be others with
the same hash in their row_data)."

While choosing where that state lives: "...it may be easier to just make the
cache store {primary_key => {$META => ..., fields => {}}} and have row_data
in rows point at that so there is access to the meta fields which can
include 'deleted' and 'vivified' flags (only present when they matter). This
would also be a good place to cache the primary key normalization...." and,
offered a side table keyed by the row data hash's identity, "agree on 3."

This supersedes the 2026-11-23 "Declined: caching the primary-key hash key
inside the row data", which was about storing the key IN the row data; the
key is now cached beside it. The key cache's benchmark showed a net loss on
reads (ingest slower, `is_canon` faster); keeping it was pending the owner's
decision, and on 2026-11-24 the owner dropped it.

On `data_only` (#52): "should probably add ->data_only as a shortcut for
->row_class(undef), reads better". On `row_namespace` (#55): "a and b, B is
actually a really useful addition, I like it". On `find_or_insert` (#56) the
owner agreed to the `by` form and declined `delete_cascade`.

The owner kept the other 14 yellow review flags for later review; they carry
no ruling.

Revisit if: the key cache stays a net loss, or rows need state the fieldhash
cannot hold.

## 2026-11-24 — Handles keep no iteration state; iter is always new

*Superseded 2026-11-25 by "Round 4: handles cache their query until clear;
\"SQL" in fields".*

**Ruling: a handle's `first`, `last`, `all`, `only`, and `ready` delegate to
a private cached iterator, which a modifier's new handle does not carry
over. `iter` returns a new iterator every call, with no access to the
cached one. `new_iter` is removed. `next` and `reset` on a handle croak,
telling the caller to get an iterator with `iter`.**

The owner: "I still want a cached internal iterator that iterator methods
delegate to when called on the handle, and it should not clone over when a
new handle is returned from mutation. ->iter should always return a new
iteratro though, no direct access to the internal iterator. Only stateless
iterator methods are allowed though ->only, ->first, ->last, ->all, no ->next
or others that change the state of the iterator. This gets most use cases
cleanly, avoids mutating state in the handle, ->new_iter is not needed,
->iter is always clean. ->next can throw explaining that you need to get a
real iterator with ->iter and call next on that." Then, on adding `ready` to
the delegated methods: "agree on 'ready'".

This replaces the 2026-11-23 ruling below, where `iter` returned the
handle's own iterator and `next` walked it.

Revisit if: callers need a position shared through a handle.

## 2026-11-23 — Performance round: hot paths do their work once

**Ruling: the owner's performance walk adopted these, keeping behaviour and
croak messages:**

- **Lookup keys:** built once per ingested row, with a fast path for a single
  untyped primary key.
- **Prepared statements:** the fixed-shape single-row primitives use
  `prepare_cached`, with their SQL text built once per table and field set.
- **Row building:** the row class is resolved once per result set; a row
  class's `fast_bless` (false in the role, true for `DBIx::QuickORM::Row`
  when safe) lets the ORM bless rows directly.
- **`field()`:** one field-record lookup per read.
- **`find`:** a primitive like `refresh_row`, taking a key in any form.
- **`insert_many`:** per-column work done once per call.
- **Lazy DateTime:** known methods installed when it loads, `AUTOLOAD` as
  the fallback, installing on first miss. (Superseded 2026-11-24: the lazy
  value has three methods and no `AUTOLOAD`; see "Round 3".)
- **UUID passthrough:** text UUID fields skip inflation
  (`inflate_is_identity`).
- **Where builders:** a chain, default `[RawSQL, Simple, SQLAbstract]`,
  the first whose `can_build_where` is true renders the `WHERE`; set for
  the ORM (`where_builders`) and per handle. A plain-string `where` is raw
  SQL, and `sql($where, @binds)` is supported.
- **Sources:** one `Source::Table` per table; `field_records` is a shared,
  read-only reference.
- **`no_cache`:** an opt-in handle modifier whose reads skip the lookup
  table.
- **Savepoints:** push an empty level over the parent instead of copying it;
  reads walk down to the root transaction level, never the outside level;
  no promotion.

Declined: caching the primary-key hash key inside the row data. Kept: `read
uncommitted` as an isolation level, and the eager `BEGIN` on PostgreSQL.

The owner, item by item: on prepared statements, "agree, a, also build the
SQL text once per table and field-set."; on row building, "the row role can
define 'fast_bless()' which returns a boolean, false by default, but true in
our row class ... skip ->new altogether and just do bless"; on `find`, "the
primitive find() should work more like insert and others, these primitives
that delegate from orm to connection should avoid calling out to handle"; on
`insert_many`, "if the complexity gets crazy or we bump into too many edge
cases we need to fix or work around flag it"; on Lazy, "pre-populate the
known obvious methods when Lazy is loaded, AUTOLOAD as fallback, install on
first miss."; on where builders, "Default will be [RawSQL, Simple,
SQLAbstract]" ... "can_build_where() ... only build out _where ... agree on
a global, but I also want the ability to override on individul handles"; on
`field_records`, "a fast private one that just gives us the reference since
we are safe with it"; on `no_cache`, option B, "no_cache is fine"; on
savepoints, "making savepoints push a new top onto the lookup table, but not
clone an item until it is used", adopted without promotion.

Profiling showed per-row and per-call work repeated on every read and write:
key building, statement preparation, row class resolution, method dispatch
through `AUTOLOAD`, and savepoints copying every held row.

Revisit if: a pooler or driver mishandles cached statements, a row class
needs `new` while `fast_bless` says true, or the where builder chain gives
different SQL from SQL::Abstract for a shape it accepts.

## 2026-11-23 — Handles can ask for a background mode and fall back

**Ruling: handles get `can_async`, `can_aside`, `can_forked` (whether the
mode can run) and `maybe_async`, `maybe_aside`, `maybe_forked` (apply the
mode when it can run, otherwise run normally). A `maybe_` call always
returns a new handle with no iterator, mode applied or not, and croaks in
void context like any modifier.**

The owner: "lets also add ->maybe_async, ->maybe_aside, and ->maybe_fork
that do it if supported, otherwise simply do not do it, I am assuming
everything else one migth do works regardless of the outcome, getting an
interator, iter->ready, etc should be fine regardless of if it went async or
not?" Then "agree, maybe_forked, can_forked", and on the fallback: "it should
probably also always return a clone, even if the async/forked/aside is not
supported, new iterator and all that, insures there is always a clean state
after the method call even in the not supported not using case."

Revisit if: callers need to know which mode a `maybe_` call chose beyond
`$h->mode`.

## 2026-11-23 — insert_many always takes a savepoint inside a transaction

**Ruling: inside an open transaction, `insert_many` always takes a
savepoint, not only when it needs more than one statement. DuckDB, without
savepoints, still relies on the outer transaction.**

The owner chose "a". A single-statement `insert_many` that failed inside a
transaction left PostgreSQL's transaction aborted, so a caller who caught
the error (a duplicate, say) could not continue. The savepoint costs two
statements and makes every batch size behave the same.

Revisit if: the extra savepoint statements show up as a cost for many small
calls inside one transaction.

## 2026-11-23 — Root transactions take an isolation level

**Ruling: `$orm->txn(sub {...}, isolation => $level)` and
`$orm->txn(isolation => $level)` open a root transaction at `read
uncommitted`, `read committed`, `repeatable read`, or `serializable` (any
case). A level on a nested transaction, an unknown level, and any level on
SQLite or DuckDB croak. The dialect gives the opening statements; retries
begin at the same level. This replaces "the isolation level is the
database's".**

The owner chose "a, and fix documentation for it too" when asked whether
transactions should take an isolation level. Retry exists for serialization
failures, which only stricter levels raise; without the option, callers and
the manual's own tests had to change the session's default with `SET
SESSION`, which leaks into every later transaction.

Amended 2026-11-24 ("Round 3"): without `isolation` the level is no longer
the database's. Every root transaction states the ORM's level, `read
committed` unless the new `isolation` argument names another; `'server'`
leaves the database's default.

Revisit if: callers need other transaction characteristics (read only,
deferrable) or a level on a savepoint-capable database without settable
levels.

## 2026-11-23 — Generated primary key values

**Ruling: a typed primary key field an insert leaves out can get its value
from its type (`generate_key_value($field, $conn)`; UUID gives a version 7
UUID). A `generate` field hint decides: `none` (never), `prefer_db` (only
when the database does not fill the column; the default), or `prefer_orm`
(always, even over a database default). It is given like `format`: per type
in `type_options`, per field in `types` or the DSL type hashref; no
ORM-wide argument. It covers any missing typed part of a primary key, single
or compound, and given values always win. The scan records whether the
database fills a column (`db_fills`) and whether it refuses explicit values
(`db_refuses_value`); `prefer_orm` on a refusing column (such as PostgreSQL
`GENERATED ALWAYS AS IDENTITY`) croaks when the map is built.**

The owner: "a feature I want on typed keys, the ability to generate a value
when it is used as a key but the DB does not auto-fill. So if we insert a
row into users, it has user_uuid, but the DB does not generate a user_uuid,
the ORM would be smart enought o go 'it is typed, it is a key, and the type
can generate a value' in our case UUIDs will generate v7 uuids." Then: "3:
primary only, Should be configurable for these 3 options: 'opt out', 'prefer
db when it populates', 'prefer orm'. opt out means never let orm fill it in,
prefer db means let the db generate it when it can, fallback to orm, prefer
ORM means do not care if the DB can generate, we prefer the ORM to do it
when possible, this is extra useful for DBs that can generate DBs, but
generate a version other than 7 and we prefer 7." Then, on the follow-up
questions: names "Agree" (`generate => 'none' | 'prefer_db' |
'prefer_orm'`, default `prefer_db`); "b" (a field hint like `format`, no
separate ORM-wide argument); "b" (any missing typed part of a primary key);
"orm forces value yes, however cases like generated as identity should croak
when orm does its scan and builds map."

A hand-written map without the scan facts reads as "the database does not
fill", so `prefer_db` generates there and the build croak cannot fire.

Amended 2026-11-23: under `prefer_db` the ORM defers to the database only
when the dialect can return the inserted key (`supports_returning_insert`);
otherwise it generates. On MySQL a UUID column with a database default
cannot be read back after the insert (no `RETURNING`, and the last insert id
covers only auto-increment), so the ORM fills it. The owner chose "c.",
meaning "let the database generate it when it can, and the ORM can read the
result". Auto-increment integer keys are unaffected: no type generates
integers, and the last insert id reads them. The check lives in
`Connection::_generate_keys` alone.

Revisit if: a non-key field needs generated values, or a type other than
UUID needs a generator.

## 2026-11-23 — Field format hints, merged into the field record

**Ruling: a field may carry a `format` code reference, applied in the
Connection's one deflate path: after a type deflates a value to plain text on
a non-binary field, the ORM sends `format->($text)`. It is given per field
with the hashref form of `types` (`{class => 'UUID', format => sub {...}}`,
no other keys; the DSL `type` keyword takes the same hashref) or per type
with the ORM argument `type_options => {TypeName => {format => sub
{...}}}` (also through `override`). The field's own wins; both are merged
once at map build into the field record. Canonical keys are unaffected. Key
values otherwise go to the database as given (deflated); this is documented,
not changed.**

The owner, on how key values are spelled: decision "A" (document it), then
"type_options for global is fine. But the field specific ones I want to join
the other meta-data the way type information is merged in ... How about
`format => \&lc`, `format => \&uc`, `format => sub { ... }` ..." then
"agree". A legacy column storing upper-case UUIDs never matched the
lower-case form the UUID type sends. `\&lc` itself does not work (a
built-in), so the documentation shows `sub { lc $_[0] }`.

The map holds code references for this; `Map::clone` keeps them as they are.

Revisit if: a second hint is needed, or a format must see more than the text.

## 2026-11-23 — DateTime text: dialect parser, then ISO 8601, then the ORM's parsers

**Ruling: date and time text is parsed by one chain, for inflation and for
keys alike: the dialect's parser, then `DateTime::Format::ISO8601`, then the
ORM's `datetime_parsers` in order, then a croak naming the text and the ways
out (`datetime_parsers`, or `types => {table => {field => undef}}`).
`datetime_parsers` is a `new` argument (also through the DSL's `override`):
each entry a class or object with `parse_datetime`, or a code reference,
checked at construction and carried on the Connection beside `time_zone`. A
parser fails by returning undef or dying; the first DateTime wins and any
other result croaks. PostgreSQL sessions set `DateStyle` to `ISO, YMD`. No
`DateTime::Format::Flexible`.**

*Amended 2026-11-23 (owner: "2: yes load where reasonable"): a class name in
`datetime_parsers` is loaded at construction, as type names are, and one
that cannot be loaded, or has no `parse_datetime`, croaks there.*

The owner: "set ISO on handle for PsotgreSQL, DateTime::Format::ISO8601 as a
fallback is good. no DateTime::Format::Flexible, Only expansion is maybe we
also allow people to provide a fallback list of datetime parsers to use,
DateTime::Format::*, or subroutines that parse and return DateTime objects
... we will not attempt to handle everything up front." then "agree". Text a
backend stored in another form (SQLite holding ISO `T...Z` text written by
other code) could not be read at all, and a key in that form could not be
built.

Revisit if: a common stored form needs a parser most users would have to add
themselves.

## 2026-11-23 — Typed primary key fields are keyed canonically

**Ruling: a type used on a primary key field must have
`canonical_key_value($value, $field, $conn)`, which turns any form of a key
value (database text, an inflated value, a deflated one) into one string. The
lookup table's key builder calls it for typed key fields and uses untyped
values as they are. Building the map croaks for a key field whose type lacks
it; `types => {table => {field => undef}}` makes it a plain key. UUID gives
lowercase hyphenated text (as given when already so, `lc` when only the case
differs, converted from 16 bytes). DateTime gives
`YYYY-MM-DDTHH:MM:SS.nnnnnnnnnZ`, the UTC instant, for a timestamp with time
zone; the same without `Z`, the wall clock as stored (floating), for one
without; `YYYY-MM-DD` for a date. JSON has none, so JSON keys are not
supported.**

*Amended 2026-11-23 (owner approved, "a"): dates and timestamps without a
zone are floating, as stored, not wall clocks in the ORM's zone. Inflation
gives a floating DateTime; deflation and keys use a DateTime's own wall clock
and never convert it. Only a timestamp with time zone converts. A local time
the ORM's zone skips (Sao Paulo's 2018-11-04 midnight, New York's 2024-03-10
02:30) had made inflation croak.*

*Amended 2026-11-23 (owner: "1: confirm"): on MySQL and MariaDB the zoneless
type is `DATETIME`; `TIMESTAMP` is an instant, keyed and converted as a
timestamp with time zone. The server stores it in UTC and reads and writes it
in the session zone, so a UTC DateTime written as its own wall clock under
another ORM `time_zone` had been stored as another instant.*

The owner: "This is not even an inflation/deflation issue, it is about
comparing a key value that can be expressed in multiple formats, and how that
effects the lookup table. ... When a field has no type associated with it no
extra logic needed, we just use and match as simple scalar. I think for typed
fields though we need a new method on types, 'canonical_key_value()' ... We
need canonical_key_value() to be as lean as possible ... we probably should
simply not support JSON as keys for now. IF a type does not have a
canonical_key_value method then using it on a key field should be an
exception." The croak comes at map build time ("1 - build time").

A DateTime key deflated to `+0000` text while PostgreSQL returns `+00`, so an
inflated timestamp key missed the cache. Making deflation produce each
database's exact text was considered and dropped: it needed per-dialect
formatting, and DBD::DuckDB's own timestamp printing cannot always be matched.
Deflation now only needs a form the database accepts.

Revisit if: canonical_key_value shows up in profiles of reads from typed-key
tables, or a type needs a key form that loses information.

## 2026-11-23 — A handle's iter is its own iterator; new_iter is independent

*Superseded 2026-11-24 by "Handles keep no iteration state; iter is always
new", itself superseded 2026-11-25 by "Round 4: handles cache their query
until clear; \"SQL" in fields".*

**Ruling: `$h->iter` returns the handle's own iterator, the same object every
call, and `next`, `first`, `last`, `reset`, `all`, and `only` delegate to it.
`$h->new_iter` returns a new iterator each call, not part of the handle and
with no effect on its own. A modifier's new handle starts without an
iterator.**

The owner: "->iter should return the internal iterator, and always return
the same iterator, internal iterator functions delegate to it as now.
->new_iter to return a new independent iterator not part of the handle, has
no effect on handles internal iterator, new one each call." Before, `iter`
built a fresh iterator and the handle's own was private, so `$h->iter` and
`$h->next` did not share a position.

Revisit if: callers lose track of a shared iterator's position.

## 2026-11-23 — update stays simple; cas_update is the explicit compare-and-swap write

**Ruling: `$row->update` is unchanged: it follows `enforce_canon`, so a row
that is not canon croaks, and the message names `cas_update`. The new
`$row->cas_update(\%changes, cas => \@fields)` writes only while the database
still holds the row's values for the changed fields (or the `cas` fields),
whether or not the row is canon: a match returns the row with the new data, a
conflict returns undef and leaves the row unchanged. It never refreshes. A
compared field the row does not hold croaks.**

The owner: "Keep update() as is, but add a new method that meets expectations
(sync, cas) ... error for update() can point at it. I want update kept
simple, and a new method for this use case to be explicit. Not automatic."
then "Cas_update, skip refresh". Writing a row read before a transaction
otherwise meant refreshing it inside the transaction first, which loses the
values the caller decided on.

Revisit if: callers want a refresh-and-retry variant.

## 2026-11-23 — Documentation examples are copied into tests

Superseded in part on 2026-11-30 ("Documentation example tests are author
tests"): the mirrors check only their examples and run only under
`AUTHOR_TESTING`.

**Ruling: the POD of user-facing modules leads with code examples, and every
code block in it (and in the Manual) is copied into an ordinary acceptance
test that runs it and asserts what it does: `t/acceptance/examples/<Module>.t`
for a module, and a Manual page's own acceptance mirror. Each such test opens
with a comment saying it must change whenever the examples it copies change.
One guard test, `t/acceptance/Examples.t`, fails when a block in a covered
module has no copy, comparing text with whitespace removed; a short literal
list skips blocks that are not code. No extraction from the POD, no markers in
it, no generated tests. Examples use PostgreSQL unless they document another
database. An example is warranted when the feature is complicated or widely
used (CRUD, nearly everything a handle does), or when even its simplest use
takes several lines; not for rarely used one-liners or internal modules,
which get at most an untested SYNOPSIS. Transactions get one block-form and
one object-form example, not repeated under `commit()` and `rollback()`.**

The owner found the documentation leaned on exposition where developers look
for code first, and chose mirror tests over extracting the examples from the
POD. Duplication between the Manual and module docs is allowed.

The Manual pages' copies live under `t/acceptance/Manual/`, not
`t/acceptance/examples/`, because the strict layout audit requires a Manual
page's tests at that path. That is an implementation choice, not part of the
owner's ruling.

Revisit if: keeping the copies in step costs more than the guard catches, or
an example cannot run on PostgreSQL.

## 2026-11-23 — Dialects are objects holding the server version

**Ruling: `Dialect->for_dbh` returns one dialect object per Connection,
holding `server_version`, read once at connect: PostgreSQL's
`pg_server_version`; `major * 1_000_000 + minor * 1_000 + patch` from
`version()` on MySQL, MariaDB, and DuckDB, and from `sqlite_version()` on
SQLite. Method names stay the same and callers keep calling
`$conn->dialect->method`. No per-version subclasses and no second
constructor. Methods that need no server fact stay callable on the class (the
MySQL family's END-block release, `for_dbh` itself), and messages naming the
dialect use `ref($dialect) || $dialect`.**

Version checks were done inline on the handle (`$dbh->{pg_server_version}` in
the PostgreSQL unique-key scan), which only PostgreSQL's driver exposes. Holding
the version on the dialect gives every backend one place to branch on it.

Revisit if: a dialect needs more server facts than the version, or the
version must be refreshed without reconnecting.

Amended 2026-11-30: the dialect object also holds a weak reference to its
connection's handle, so the MySQL family's `quote_literal` can quote through
`$dbh->quote` and follow the session's `sql_mode` (`NO_BACKSLASH_ESCAPES`).
An offline dialect (`for_name`) has no handle and assumes the default mode.
The owner chose this over passing a handle through every SQL-building method.

## 2026-11-23 — Primary-key arguments take four forms; the lookup table takes raw row data

*Amended 2026-11-23: the owner ruled the lookup table "dumb": "The lookup
table can be 'dumb' and assume it is only handed raw/deflated values. Most
people will operate on rows and handles, conversions can be done by libraries
that interface with the lookup table." The key forms are a feature of the
user-facing calls only. The normaliser stays the public
`DBIx::QuickORM::Map::normalize_pk` ("Keep it public, may be useful"), and a
row object stays accepted as a key.*

*Amended 2026-11-23 (owner approved): the lookup table judges no key forms,
but typed key fields go through their type's `canonical_key_value` (see
"Typed primary key fields are keyed canonically"), so an inflated key value
matches the cache. It still croaks on a table without a primary key and on a
missing or undef key field.*

**Ruling: every user-facing primary-key argument (`Handle::find`,
`$orm->find`, `$orm->clear_cache($table => $pk)`) accepts a hashref of the key fields (extra
fields allowed, so row data works), a row object (its row data), an arrayref
of the values in the primary key's declared order, or a single value for a
single-field key. One private Connection path normalises the form with
`normalize_pk`, deflates each value through its field's type, and hands the
lookup table a raw key-field hash. `normalize_pk` judges the shape, not the
values: it croaks on a table without a primary key, a single value for a
compound key, an arrayref of the wrong length, a missing or undef key value,
and an unblessed reference that is not a hash or array; any other object
(a `DateTime`, a value marker) is a value. The lookup table's `lookup`,
`clear`, and `forget` take only the raw key-field hash and judge nothing.**

*2026-11-28: `find` and `refresh_row` with no options and one defined plain
value, on a table whose key is a single field with no type, skip that path and
use the value as the lookup key directly. It is the key the path would produce,
so the result is the same (a speedup, not a change of rule).*

Callers had a scalar or a hashref depending on the method, and a compound key
could only be given as a hash. One rule everywhere is easier to learn, and one
normaliser keeps the croaks identical. The arrayref follows the declared key
order, not the column order, because the column order is not kept in the map.
Deflating the key lets `find($datetime)` and `clear_cache($table =>
$datetime)` work, while the lookup table stays simple.

Revisit if: callers trip over the arrayref order, or row-data primitives
should take key forms too.

## 2026-11-23 — insert as_given

Superseded by "2026-12-10 — call options say how a write reads back, read_back_fallback covers the rest".

**Ruling: `insert($table => \%fields, as_given => 1)` returns a copy of the
given fields in database form, `sql()` fields left out (absent, not undef),
with the primary key merged in (`RETURNING` only the key columns, else the
last-insert-id path). It is never stored in the lookup table, so it is not
canon; reading a missing field fetches it, and a row with no usable primary
key can never be updated, deleted, refreshed, or fetched, even with
`enforce_canon => 0`. It must be asked for; `insert_many` has none for now.**

A caller that already has the values can skip reading the whole row back,
without the ORM pretending sent values are what the database holds: the copy
is not canon, so the usual canon rules guard writes through it.

Revisit if: bulk inserts need the same, or callers want the copy cached.

## 2026-11-23 — One return rule for the row primitives

**Ruling: `insert`, `insert_many` (with `returning`), `update_row`, and
`refresh_row` return nothing in void context; given a row object
(`update_row`, `refresh_row`), that same object after `set_row_data` with the
new data; with `data => 1`, the row data instead of a row; otherwise a new row
of the resolved row class (the row data when it is undef). Undef when nothing
matched, leaving a given row alone. `delete_row` returns a count.**

`refresh_row` returned a new row object even when handed one, so the caller
held two objects for one row and had to swap them. Returning the given object
keeps the caller's reference current; `data => 1` covers code that wants the
hashref without dropping row classes for the whole ORM.

`insert_many` now returns an arrayref, and has no `returning` option (see
the 2026-11-24 yellow-flag walk).

Revisit if: a caller needs a fresh object for a row it passed in.

## 2026-11-23 — Computed rows are aggregate rows when the ORM uses row objects

**Ruling: `DBIx::QuickORM::AggregateRow` is the default class for computed
rows when the resolved row class is defined; hashrefs when it is undef. It
holds the ORM, the source, the column records, and the row data; reads
fields in the raw and inflated forms through each column's record; and
follows foreign keys with `follow_fk($other_table, link => {column =>
'target_field'})` (without `link`, the one column keyed to that table, else
croak). The handle is single when the target is a primary or unique key,
else multi, and a NULL value matches nothing. With no primary key, `update`,
`delete`, `refresh`, and `is_canon` croak and the row is never ingested or
cached. There is no `from => $alias`.**

The column records only pay off if the rows use them: an aggregate's type
should inflate and its keys should be followable, as on table rows. Hashrefs
stay available exactly as before for ORMs that use no row objects.

Revisit if: computed rows need writes (they would need a primary key carried
over from the source, which is post-MVP).

## 2026-11-23 — Computed columns carry field facts; the like-preserving set starts at min and max

**Ruling: `fields({...})` on grouped or computed handles takes a column spec:
`'field'` (shorthand for `like => 'field'`), `sql(...)` (no type, no foreign
key), `[func, field]` (rendered `FUNC(field)`, `func` matching `/^\w+$/`,
implicit `like` only when `func` is like-preserving), or a hash with exactly
one of `sql`/`agg` plus `type`, `db_type`, `fk`, and `like`. `like` copies
the field's type, declared type, affinity, and single-field foreign keys;
explicit keys override. `fk` is single-field only. The like-preserving set is
`min` and `max` to start with, extended by the ORM argument
`like_aggregates`; it is a starting set the owner may grow, not a ruling that
only these functions qualify.**

Computed rows lost every fact about the fields they came from, so a
`MAX(created)` could not inflate and a grouped `customer_id` could not be
followed. A function whose result is one of the field's own values keeps
those facts honestly; any other function needs them stated.

Revisit if: users routinely need multi-field foreign keys on computed rows,
or a common aggregate keeps facts but is missing from the built-in set.

## 2026-11-23 — The DSL exports through Importer, by tag

**Ruling: `DBIx::QuickORM::DSL` exports through `Importer`, with the tags
`:orm`, `:table`, and `:row`, each holding its block and that block's
keywords (`use DBIx::QuickORM::DSL qw/:table :row/`). Importer's renaming
works (`use DBIx::QuickORM::DSL ':table', type => {-as => 'col_type'}`). The
plain-name form (`qw/table row/`) is dropped. The safety rules stay and work
by coderef identity wherever a keyword was installed, renamed names included:
auto-unimport when a block completes, `no DBIx::QuickORM::DSL [@tags]`, the
croak when a keyword was replaced by a same-named sub, the import-time croak
when a sub already sits where a keyword would land, and `orm` never with
`table` or `row`.**

Renaming lets a combined table and row package keep a row method named like a
keyword (`type`, `name`) instead of moving the row class to its own package.
Importer is the owner's exporter and already handles tags and renaming. There
were no users of the plain-name form.

Revisit if: a keyword set grows large enough that partial imports of a tag
are wanted.

## 2026-11-22 — Rows read raw or inflated; cached values are shared only when immutable

**Ruling: rows get `raw_field(s)` (never inflated) and `inflated_field(s)`
(inflated for typed fields, raw for untyped); `field(s)` delegate to the
inflated form, with no fallback when the inflated value is undef. Types
declare `inflated_is_immutable_for_cache` (role default false; UUID and
DateTime true, JSON false) and provide `clone_inflated($value)` (role
default `Storable::dclone`). The row cache hands out the cached value when the
fact is true and a clone otherwise. A lazy DateTime's mutators return a new
lazy value holding a modified clone and croak in void context (superseded
2026-11-24: it has no mutators; its `datetime` hands out a copy to change,
see "Round 3"). New row data
keeps cached values for fields whose raw value is unchanged. The default form
and the cache policy change by overriding `field`/`fields` and the two private
methods `_inflation_cache` and `_inflated_value`; no options.**

*2026-11-28: `field` reads a field the row holds straight from its row data
(through `_inflated_value` when typed) for a class that keeps the role's
`inflated_field` and `_inflated_value`, checked once per class as
`fast_bless` is. The value is the same. Owner accepted that a method replaced
at run time after a class's first read is not seen. `fields` still
delegates.*

A shared cached value was mutable: changing a JSON structure or calling
`->add` on a DateTime read from a row changed what every later read returned,
without touching the database. Copy-on-change DateTimes keep the cheap shared
cache for the common types, cloning keeps JSON safe, and selective carry-over
stops an unrelated update from discarding every inflated value.

Revisit if: deep-copying JSON on every read proves too costly, or a common
custom type cannot meet the immutable-or-clone contract.

## 2026-11-28 — A type may copy by inflating again, and JSON does

**Ruling: a type declares `inflate_on_each_read` (role default false) when
inflating the raw value again is cheaper than copying an inflated one. With
`inflated_is_immutable_for_cache` false and it true, a row inflates the raw
value for every read and caches nothing for that field. JSON declares it
true. `inflated_is_immutable_for_cache` still wins, and `clone_inflated`
serves types with both false.**

The owner: "lets fix JSON for sure, re-decode instead of dclone the cache.
See if any other types can benefit from this, make it generic so a type can
choose the faster of the 2 options (dclone vs re-decode/inflate) with json
picking re-decode since it is faster." Measured per read, decoding JSON beat
`Storable::dclone` of the decoded data at all three measured sizes: 0.15 against 0.72 µs at
23 bytes, 4.1 against 6.7 µs at 891 bytes, 30 against 45 µs at 6 KB
(`Clone::clone` was slower than both past tiny values). DateTime and UUID
keep sharing their immutable cached values, which costs next to nothing:
inflating again would cost 1.4 µs for a DateTime (17.7 µs once used, since
its lazy DateTime would be built again) and 0.24 µs for a binary UUID.

Revisit if: a JSON decoder change makes decoding slower than copying, or a
type cannot inflate the same value twice.

## 2026-11-22 — A root transaction layers over the cache instead of clearing it

**Ruling: a root transaction start no longer clears the lookup table. It
pushes a new level above the outside level; canon is decided by the top level
only, so nothing from before the transaction is canon inside it. Any key the
transaction touches (store, write, delete, an ingest that replaces the hash;
bulk writes per table) is removed from the outside level. A read that ingests
a key the transaction does not hold yet reuses the outside hash when the data
matches on the fields both hold, verifying it, so a pre-transaction object
holding that hash is canon again. Root commit merges the transaction level
into the outside level; root rollback pops it. An unknown transaction outcome
empties only the transaction levels.**

Clearing the whole cache at every root transaction made unrelated held rows
non-canon after any transaction, and made a multi-statement `insert_many`
(which opens its own transaction for atomicity) wipe the cache as a side
effect. Layering keeps the firm boundary inside the transaction while keeping
untouched rows cached and canon afterwards.

Revisit if: removing touched keys from the outside level proves too coarse
or too costly.

*Amended 2026-11-22: `clear_cache` inside a transaction is a touch too: it
clears the top level and the outside level, so a root commit no longer brings
the cleared entries back (except a row the transaction had re-read that a
savepoint rollback restored to the transaction level) and a root rollback
never restores them (those rows are fetched again).*

## 2026-11-22 — Joins and aggregates are in the MVP, as sources

*Amended 2026-11-23: computed rows are now `DBIx::QuickORM::AggregateRow`
objects built from a column spec (see the 2026-11-23 rulings "Computed rows
are aggregate rows when the ORM uses row objects" and "Computed columns carry
field facts"); they are hashrefs only when the row class is undef.*

**Ruling: joins and aggregation are part of the MVP. Joins are a third source
(`Source::Join`), reached through `$h->join` / `$h->inner_join` (inner) and
`$h->left_join`, with table aliases (`as`, so self-joins work) and no column
aliases; each result is a flat `JoinRow` whose component rows are ingested
through the lookup table, which is the de-duplication (no collapse).
Aggregation is plain handle modifiers, `group_by` and `having`, with
`fields({name => expr})` giving computed hashref rows; there is no
`aggregate()` method or aggregate source.**

The owner judged the design settled enough to build: sources already own the
`FROM` SQL and key facts, so each feature is one more source class, and the
lookup table deduplicates component rows repeated across join rows for free.

*Settled the same day in a design walk: joins are `join`/`inner_join`
(inner, SQL's default) and `left_join`, with table aliases (`as`, so
self-joins work) but no column aliases; results are flat join rows, the
lookup table being the de-duplication (collapse is post-MVP, as the
complexity auditor recommended); aggregation turned out simpler as plain
`group_by`/`having` modifiers plus `fields({name => expr})` computed rows than
as an aggregate source, and the owner agreed. The complexity auditor
recommended no aliases (self-joins unsupported); the owner chose table
aliases.*

Revisit if: building joins shows the source seam cannot carry them without
reshaping handles or the Connection.

## 2026-11-21 — DateTime parsing and formatting use the Format modules

**Ruling: the DateTime type does no parsing of its own. PostgreSQL and DuckDB
use `DateTime::Format::Pg` to parse and format; MySQL and MariaDB use
`DateTime::Format::MySQL` (0.08+, which keeps fractional seconds); SQLite
parses with `DateTime::Format::Pg` and formats with DateTime's own methods so
stored offsets keep the colon (`+05:30`) that SQLite's date functions
require. Both Format modules are runtime requirements.**

The owner's goal is not to duplicate work the mature Format modules already do
and test. The first port wrote its own ISO parser for every backend but
PostgreSQL, partly on the mistaken belief that `DateTime::Format::MySQL` drops
fractions (0.08 does not). `DateTime::Format::SQLite` does not fit: it tags
values UTC, formats without fractions, and rejects offsets. The complexity
auditor had recommended one hand-written ISO path everywhere, which the owner
declined as duplication.

Revisit if: a Format module mishandles a backend's real output, or a backend
gains a module that fits.

## 2026-11-21 — Required arguments are positional, optional ones are named

**Ruling: across the public API, required arguments are positional and
optional arguments (or ones with a default) are named options after them.
Where a precedent for argument order exists, follow it: table first, then the
row data acted on, then the main payload. So `insert($table, \%fields, %opts)`,
`update_row($table, $row_data, \%changes, %opts)`, `delete_row($table,
$row_data, %opts)`, `refresh_row($table, $row_data, %opts)`, and
`follow_fk($table, $row_data, $other_table, link => \%link)`.**

mvp2 mixed positional (`insert`) and named (`update_row`) forms. One rule keeps
the common calls short and the optional ones self-describing, and Handles
delegate by dropping the leading table.

Revisit if: a call gains so many required arguments that positions stop being
readable.

## 2026-11-21 — Class-based definition through a small block DSL

*Amended 2026-11-23: imports are by tag through `Importer` (`qw/:table
:row/`), not by name; see "The DSL exports through Importer, by tag".*

*Amended 2026-11-24: "Row classes are declared, never discovered" holds for
the DSL; `row_namespace` (`new` or `override`) now derives a row class per
table by name. See "Docs-feedback round: row lifecycle, find_or_insert,
row_namespace".*

**Ruling: `DBIx::QuickORM::DSL` offers `orm`, `table`, and `row` blocks,
imported by name (`use DBIx::QuickORM::DSL qw/table row/`). A package may be a
table class, a row class, or both; the import list decides. Each block
unimports its own keywords when it completes; `no DBIx::QuickORM::DSL [@list]`
unimports manually, removing only stash entries that still hold the DSL's own
coderef. Before running a block the DSL croaks if a keyword was replaced by a
same-named sub in the package. A table block must state `name`; package names
never decide behavior. Each keyword means one thing: per-table settings (`omit`,
`default_fields`, `type`, `fk`, and a table's `row_class`) live only in
`table` blocks; the `orm` block holds ORM-wide settings, including the
ORM-wide default `row_class` (the same split as `new`'s `row_class` and
`row_classes`), plus `override(...)`, which takes any
`new` argument except the connection forms. Table classes are found by a
one-level scan of the ORM class's own namespace (modules that registered a
table spec), or by `tables` (namespace or list). Row classes are declared,
never discovered. Precedence, low to high: `orm` block, table classes, `new`
arguments. Virtual foreign keys can be declared (`fk`, or `fks` on `new`).**

Tables needing no customization need no class. Prior art merged declared and
scanned schemas (a recurring bug source in old3), shadowed builtins, and left
DSL imports behind as row methods; here the DB is the only schema and the DSL
only collects `new` arguments. The collision croak exists because Perl defines
named subs at compile time, so a row method named like a keyword would
silently replace it before the block runs. No intermediate `::Table::`
namespace: the spec registry, not the package name, identifies table classes.

Revisit if: loading every module directly under the ORM namespace causes
problems in practice, or the DSL needs keywords whose meaning depends on the
block they appear in.

## 2026-11-21 — Classified DB errors and root-transaction retry

**Ruling: database errors on the ORM's dbh are thrown (via DBI `HandleError`)
as a small exception object carrying `kind`, `state`, `native`, `errstr`, and
`statement`, stringifying to DBI's message. Each dialect maps SQLSTATE or
native codes to kinds. `->retriable` returns 1 (deadlock, serialization
failure, lock timeout), 0 (constraint violations), or undef (unknown).
`$orm->txn(sub {...}, retry => N)` replays a root transaction block while the
error is retriable; retry on a nested transaction croaks. No stack-trace or
error-location machinery, no `connection_lost` retry, no standalone
`auto_retry` in the MVP.**

Retrying a whole root transaction is the standard fix for deadlocks and
serialization failures, and only the root can be replayed safely. Constraint
kinds let callers handle "already exists" without driver-specific strings.
`connection_lost` retry needs in-doubt detection (a COMMIT in flight must
never be retried) and was left for later; it slots into `->retriable`.

Revisit if: lost connections need automatic retry (add `connection_lost` and
`in_doubt`), or callers need retry outside transaction blocks.

---

## 2026-11-21 — Connection stays separate from the ORM; forked children reconnect

*Amended the same day by the owner: the Connection is a self-contained data
layer. It is constructed after the scan and map setup, holds the map and owns
`retain_cache`, `enforce_canon`, and `time_zone` (not kept on the ORM), its
primitives take and return hashrefs only, and it holds no reference to the
ORM. Row building moves to the ORM layer (its delegators, Handles, rows);
types receive the Connection instead of the ORM. This replaced a proposed
weak back-reference from the Connection to the ORM, which the complexity
auditor had suggested to stop settings being copied into the Connection.*

**Ruling: `DBIx::QuickORM::Connection` holds the dbh, dialect, pid, transaction
stack, and lookup table, and implements the primitives; the ORM holds config,
map, row classes, the connector, and the current Connection, delegating to it.
When a method runs in a forked child, the inherited dbh is set
`InactiveDestroy` and, if the ORM has a connector, a new Connection replaces
it automatically (fresh lookup, no transaction); the `dbh` form croaks.**

An agent recommended folding Connection into the ORM. The owner kept the
separation from prior art: fork and reconnect must reset dbh, session, pid,
transactions, and the lookup together, and replacing one object does that in a
single assignment instead of field-by-field resets in every reconnect path.

Revisit if: Connection ends up holding nothing the ORM could not reset as
simply.

---

## 2026-11-21 — Bulk writes: table-wide invalidation, bulk insert in the MVP

**Ruling: a Handle bulk update or delete clears that table's entries from the
top lookup level (no per-row RETURNING tracking). Bulk insert is an MVP ORM
primitive, `insert_many`: batched multi-row `INSERT` under the dialect's bind
limit, atomic in one transaction or savepoint, every row with the same keys.
It caches nothing unless `returning => 1`, which ingests the RETURNING rows.
On MySQL, `returning` croaks unless every row carries its full primary key.
No forked staging.** (`returning` is gone: outside void context the rows are
ingested and returned, and `count => 1` caches nothing; see the 2026-11-24
yellow-flag walk.)

Clearing the table is correct on every backend in one path; over-invalidation
costs only a refresh. (2026-11-24: `delete(mark_deleted => 1)` also marks
the deleted rows; the table is still cleared. See "Round 3".) Bulk insert is a significant use case for the owner. The
first MVP's 562-line bulk insert was mostly forked staging and pipe framing,
dropped as unproven.

Revisit if: refreshes after bulk writes show up as a cost (add RETURNING-based
precise invalidation), MySQL users need `returning` with auto-increment keys
(per-row fallback), or deflation dominates bulk insert time (forked staging as
an IPX process).

---

## 2026-11-21 — Types are chosen at map build; the ORM deflates, rows inflate

**Ruling: supersedes the 2026-10-12 rule that types are attached explicitly
and never chosen from the declared type. The scan records the facts a type
needs (affinity, declared `db_type`, base `type`, `size`) and runs type
determination once, storing the result as a class-name `orm_type` in the map.
`autotype => [...]` (default UUID, JSON, DateTime, in that order; `undef` or
`[]` turns it off) and `append_autotype => [...]` choose the classes, first
match wins; `types => {table => {field => $class_or_undef}}` overrides last. Everywhere a type class is named (`types`, `autotype`, `append_autotype`,
the DSL), a bare name gets the `DBIx::QuickORM::Type::` prefix and a leading
`+` marks a fully qualified class; the map stores the resolved full name. A
map passed in from another ORM keeps its types unless `autotype` or
`append_autotype` is given, which re-autotypes the clone.**

**The ORM's write primitives deflate unless called with `raw => 1`: a
reference on a typed field is deflated, a reference on an untyped field
throws, and a scalar is deflated when the type's `is_inflated` returns true;
anything else is sent as given. Rows inflate only and pass `raw => 1`.**

Deciding once at map build keeps rows from repeating the determination, and
lets constructor overrides work on the stored result. Deflating in the ORM
makes direct primitive calls work with inflated data; `raw` gives row classes
(including third-party ones) an optimal path when they already hold raw
values. A plain scalar cannot always be classified (JSON `123`, a DateTime
string): it is sent as given, and round-trip tests are the caller's
safeguard; this limitation is documented. `is_deflated` was left out until a
type needs it. Literal SQL never reaches the primitives (the Handle owns the
SQL builder), so the only legitimate untyped reference is a PostgreSQL array
bind, which needs `raw => 1`.

Revisit if: scalar ambiguity causes real bugs a type check could catch (add
`is_deflated`), or array columns become common (add an array type).

## 2026-11-21 — The row lookup holds rows weakly outside transactions

**Ruling: outside a transaction the lookup table holds row data weakly by
default; `retain_cache => 1` keeps it strong until cleared. Inside a
transaction entries are always strong, and the root commit weakens the
entries it merges into the outside level (unless `retain_cache`).
`$orm->clear_cache` (all, one table, or one row) is public; inside a
transaction it clears the top level only. A freed weak slot reads as a miss
and is deleted when met; no fieldhash guard.**

*Amended 2026-11-22: what a root transaction does to the cache (its levels,
touched keys, commit and rollback) is now governed by the 2026-11-22 ruling "A
root transaction layers over the cache instead of clearing it".*

*Amended 2026-11-22: "inside a transaction it clears the top level only" no
longer holds: `clear_cache` inside a transaction now clears the top level and
the outside level (see the 2026-11-22 layering ruling).*

Weak by default so rows nobody is using are freed and long-running processes
do not grow without bound. Retain is a boolean, not a mode string, for a plain
truth check. Strong inside transactions because transactions are short and a
longer-lived cache helps there. A `Hash::Util::FieldHash` guard was considered
to remove dead keys immediately: the lookup is keyed by primary-key strings
with refs as values, so a fieldhash cannot replace it directly and would need
a guard object with a destructor (about 20-30 lines) to remove a cosmetic
leftover key.

Revisit if: dead keys measurably accumulate in a real workload (add the
fieldhash guard), or a workload needs a cache mode the boolean cannot express.

## 2026-11-21 — The MVP restarts from the simplified `mvp2` design

**Ruling: a new `ARCHITECTURE.md` is written from the owner's `mvp2` notes.
The previous `ARCHITECTURE.md` (and the `worktrees/mvp` implementation) is
prior art only; its sections are brought in individually as needed, not
carried over wholesale.**

The first MVP grew to about 14k lines of `lib/` (row stamps, savepoint bit
vectors, staged/stored row state, three row-identity modes, error
classification, bulk writers). The owner judged it too complicated. `mvp2`
replaces that machinery with an ORM that operates on plain row hashrefs, a
per-transaction-level lookup table that defines which hashref is "canon", and
thin row objects that only wrap a hashref and handle inflation.

Revisit if: the simplified design cannot meet an essential requirement that
the earlier design handled.

## 2026-10-12 — The MVP ships JSON, UUID, and DateTime types

**Ruling: the MVP ships three built-in types: JSON, UUID, and DateTime. Types
are still attached explicitly per column; none is chosen from `db_type`.**

*The explicit-attachment half is superseded by the 2026-11-21 types ruling;
the three built-in types stand.*

The agent recommended JSON only, since it alone exercises the hard parts of
the type interface (ambiguous plain strings, non-idempotent deflation) and the
other two are additive later. The owner chose all three. Accepted cost: a
dependency or more per type, UUID storage that differs by declared type (text
versus 16 bytes), and DateTime formats per backend, including MySQL `TIME` as
a duration and time zone offsets.

Revisit if: per-backend DateTime work stalls the MVP.

## 2026-09-22 — DBD::MariaDB is the only MySQL-family driver

**Ruling: MySQL and MariaDB servers are reached through `DBD::MariaDB` only.
`DBD::mysql` is unsupported. Drivers are validated in one place: once any
connection form yields a handle, its driver name is looked up in the table of
supported drivers, and anything absent croaks naming the supported drivers.
No DSN parsing and no driver-specific rejection branch.**

`DBD::mysql` has broken or undesirable behavior that cannot be fixed
compatibly, which is why `DBD::MariaDB` was forked from it. This is new
development with no legacy callers, so there is no compatibility reason to
support both. The driver is unrelated to the server flavor: MySQL versus
MariaDB behavior is chosen from the server, never from the driver.

Connecting before rejecting a `dsn` is accepted; a second, pre-connect check
would duplicate the logic.

Reaffirmed 2026-10-12 for the MVP, over a draft plan that proposed supporting
`DBD::mysql` on request. Support can be added later if a need appears; it may
never be needed.

Revisit if: enough users ask for `DBD::mysql` support.

## 2026-09-22 — Every backend from the first cut

**Ruling: SQLite, PostgreSQL, MySQL, MariaDB, and DuckDB are built together
from the start, beginning with connection and map scanning. Do not narrow the
first cut to fewer backends. MySQL and MariaDB are separate families that may
share code where they behave identically. Percona and MySQL Community are not
split; their differences are version, not flavor.**

An agent recommended SQLite plus PostgreSQL first. The owner chose every
backend so the design cannot bake in assumptions that fail on some backend,
which would force major refactors later. The earlier implementation supports
each of them and serves as prior art.

MySQL and MariaDB are already diverging and are expected to diverge further,
so treating them as one family would force a split later.

Revisit if: the owner changes the supported backend set.

## 2026-09-22 — The database map is one object

**Ruling: the database map is a single object holding plain nested data, with
all map query methods on it. No separate table, column, or link objects.**

The earlier implementations used one object per table, column, and link.
Foreign keys belong to two tables, so they needed back-references, schema
pointers, or duplicated storage, and a key naming an unscanned table needed
pending-link machinery. Captured table and link objects also went stale.
One object stores each foreign key once, lets a key name a table not in the
map, and dumps to a module as plain data. Methods are added only as a real
caller needs them.

Clarified 2026-10-12: handles and rows use thin source objects (one class for
tables, one for subqueries, behind a source role). A table source holds only
its name and the map and answers from the map; it stores no schema facts, so
it does not break this ruling.

*Amended 2026-11-23: each field record carries its own `table` and `name`,
set when the scan builds it; a computed column's record takes the column's
name. The owner: "Adding the table and name to the field record when it is
created seems like a small easy thing, and helpful for debugging and would
make the parse croak more useful."*

Revisit if: working with the map code shows the single object is not working
out. The owner expects to reassess after seeing it. A thin per-table view
over the same data can be added later without changing storage.
