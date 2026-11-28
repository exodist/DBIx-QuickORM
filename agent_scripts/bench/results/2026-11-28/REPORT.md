# Benchmarks: DBIx::QuickORM against DBIx::Class, 2026-11-28

Measured overnight on Abydos at a low baseline, before the nightly backup.
The ORM code is master `39e22ab6` (the run's commit, `b9ea1b0f` on the bench
branch, adds only the harness). Full tables per database are in `tables.md`.
Raw results (one JSON line per measurement) are in `pass*.jsonl`.

## How it was measured

- Three players do the same work in each scenario: QuickORM (`qorm`),
  DBIx::Class 0.082844 (`dbic`), and raw DBI (`dbi`) as the floor. Variants
  add QuickORM's `data_only`, `no_cache`, `fields`, and cache hits, and
  DBIx::Class's HashRefInflator and `columns`.
- Every implementation returns a check value (a count or a sum of a column),
  and the run aborts if any implementation disagrees, so a broken comparison
  cannot pass as fast.
- One untimed warmup, then the median of 15 timed runs. Five passes of the
  whole suite, one database at a time. The order of the players rotates each
  pass, so table state one player leaves behind (PostgreSQL's dead tuples,
  for one) is spread evenly. Setup and cleanup are outside the timed part.
  Times below are per operation, the mean of the five passes' medians.
- Each player has its own connection. DBIx::Class runs with `quote_names`
  (PostgreSQL rejects its unquoted `user` alias otherwise) and
  `auto_savepoint`, and with `InflateColumn::DateTime` plus a JSON
  `inflate_column`, so inflation compares like with like. QuickORM gets an
  explicit JSON type for its JSON columns, since MariaDB declares JSON as
  text.
- Schema: `users` (1000 rows, with a small JSON `prefs` and a timestamp),
  `posts` (10000 rows, 10 per user, foreign key to `users`), and `docs`
  (1000 rows, each with about 8 KB of JSON).
- Servers: SQLite 3.51.1, PostgreSQL 18.7, MariaDB 12.3.4, each a throwaway
  instance on the same machine. Their files live on tmpfs, so no player pays
  for fsync on commit. On a real disk the per-commit cost would be higher for
  everyone, and the ORM-overhead ratios in the write scenarios smaller.

## Headline

DBIx::Class time divided by QuickORM time. Above 1.00 means QuickORM is
faster.

| scenario | SQLite | PostgreSQL | MariaDB |
|---|---:|---:|---:|
| find by primary key | 6.91 | 5.67 | 6.23 |
| follow a key to the parent | 3.31 | 2.69 | 3.43 |
| follow a key to the children | 2.05 | 1.80 | 2.20 |
| update rows one by one | 1.69 | 1.67 | 1.94 |
| one bulk UPDATE | 1.21 | 1.14 | 1.04 |
| insert rows one by one | 3.19 | 3.20 | 2.83 |
| bulk insert, void | 0.59 | 1.13 | 1.54 |
| small transactions | 2.04 | 2.05 | 1.59 |
| nested savepoints | 3.02 | 2.16 | 2.01 |
| join, both sides | 2.78 | 2.79 | 2.93 |
| COUNT(*) | 9.25 | 1.33 | 9.14 |
| fetch 1000 rows as objects | 0.46 | 0.49 | 0.46 |
| iterate 1000 rows | 0.90 | 0.92 | 0.92 |
| aggregate, 1000 groups | 0.73 | 0.86 | 0.72 |
| DateTime inflation | 0.99 | 0.93 | 0.93 |
| small JSON, read | 0.49 | 0.50 | 0.49 |
| users, JSON never read | 0.50 | 0.52 | 0.49 |
| 8 KB JSON docs, JSON never read | 0.59 | 0.67 | 0.77 |
| 8 KB JSON docs, JSON read | 0.63 | 0.64 | 0.68 |
| startup (build and one find) | 0.96 | 0.38 | 0.71 |

## What it shows

**QuickORM wins wherever each operation is its own query.** Finding a row,
following a foreign key, inserting or updating one row, a transaction, a
savepoint, a join, a count: 1.6x to 9x faster than DBIx::Class, on every
database. The main reason is cheaper SQL building. QuickORM builds the SQL
text for each single-row primitive (find, insert, update, delete) once per
table and field set and reuses its prepared statement. Handle queries
(`follow_fk`, joins, `count`) prepare each time, but still build their SQL
far more cheaply than DBIx::Class, which renders every statement through
SQL::Abstract. A primary key find costs 22-28 µs against DBIx::Class's
152-157 µs (raw DBI: 4-8 µs). A cached row comes back in about 11 µs.

COUNT on PostgreSQL is the exception (1.33): the server's own COUNT takes
about 420 µs even for raw DBI, which hides the difference.

QuickORM's single-row `update` sends `UPDATE ... RETURNING` with every column
on PostgreSQL and SQLite and stores the row again, while DBIx::Class sends a
plain UPDATE. QuickORM is faster anyway.

**QuickORM loses when it builds many rows at once.** Fetching 1000 rows as
objects costs about 3.8 µs a row against DBIx::Class's 1.7-1.9 µs (raw DBI:
0.5-0.8 µs). Where that time goes (NYTProf, SQLite):

- About 37% is the row cache: ingesting each row, building its key, and the
  lookup. With `no_cache` a row costs 2.4-2.5 µs instead of 3.8.
- About 25% is reading the field: `field` goes through `inflated_field` even
  for a plain integer column.
- `data_only` (2.6-2.7 µs a row) still pays for the cache, so it stays well
  behind DBIx::Class's HashRefInflator (1.0-1.1 µs).

Iterating one row at a time is close to even (about 0.9x), because there
DBIx::Class's own per-row cost is higher.

**Small JSON reads cost 2x, mostly from the same per-row cost.** Reading the
raw text, with no JSON at all, is already 2x slower (4.6 µs a row against
2.3 µs). The JSON-specific extra is about 3.0 µs for QuickORM and 1.4 µs for
DBIx::Class. Part of that is the deep copy QuickORM hands out on every read of
a mutable value (`clone_inflated`, `Storable::dclone`), about 0.7 µs for this
small document.

**Large JSON makes the deep copy matter.** Reading a value from an 8 KB
document costs QuickORM 142-149 µs a row, DBIx::Class 90-101 µs, and raw DBI
(just decoding) 32-34 µs. The difference over DBIx::Class, about 50 µs a row,
is mostly copying the decoded document on each read. When the JSON is never
read, both still fetch it: QuickORM 5.0-7.7 µs a row, DBIx::Class 2.9-5.9 µs,
and DBIx::Class with only the other columns (`columns`) 1.7-1.9 µs. This is
the case for leaving JSON out of default selects (the `json-omit` branch).

**DateTime inflation** is even with DBIx::Class: building the DateTime
dominates both. QuickORM's lazy DateTime saves that cost only when the value
is never used as a DateTime.

**Aggregate rows** are about 1.2-1.4x slower. A quarter of their time is
`Object::HashBase` construction, since aggregate rows have no fast-bless path
like table rows.

**Bulk insert in void context** is faster than DBIx::Class on PostgreSQL and
MariaDB (fewer round trips with multi-row INSERTs), but slower on SQLite,
where round trips cost nothing and DBIx::Class's prepared single-row insert
wins. The cost is per value: deflating it, building its SQL, and a
`bind_param` call. On SQLite the default bind limit of 999 also splits 1000
rows into 5 statements, though SQLite 3.51 allows 32766 binds. Getting the
rows back (`qorm_rows`) is 6.4-7.2x faster than DBIx::Class's `populate` in
list context.

**One bulk UPDATE** is even to slightly faster. An earlier run showed 0.74x on
PostgreSQL, but that came from QuickORM always running first and paying for
the table state. Rotating the order fixed it.

**Startup** is not a like-for-like comparison. QuickORM scans the live schema
inside the timed part. DBIx::Class's Result classes are compiled before the
timing starts, so its time is only a schema clone, a connect, and a find. The
fair counterpart would be DBIx::Class::Schema::Loader.

## Possible work (not done, the owner's call)

- Bulk reads: a cheaper ingest path, and a `field` fast path for fields with
  no type.
- `data_only`: skip the row cache, or document `no_cache` beside it.
- Large JSON: avoid the deep copy on every read, for example by copying only
  when the caller asks to change the value. Leaving JSON out by default (the
  `json-omit` branch) avoids the fetch when it is not read.
- Aggregate rows: a fast-bless path.
- `insert_many`: per-column work hoisted out of the per-value loop, and a
  SQLite bind limit set from the server version.

## Caveats

- One process, one connection per player, no concurrency.
- Short rows, apart from `docs`. Wider rows shift per-row costs toward the
  drivers.
- Deletes are not measured.
- NYTProf percentages come from a profiled run, which inflates absolute
  times. Use them as shares, not timings.

## Reproduce

    perl -Ilib agent_scripts/bench/bench.pl --db sqlite --iters 15
    agent_scripts/bench/run_all OUTDIR 15 5
    perl agent_scripts/bench/report.pl OUTDIR
