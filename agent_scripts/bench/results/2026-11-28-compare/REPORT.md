# QuickORM 0.000031 against master 8da440cf

Interleaved operation and startup benchmarks, with DBIx::Class and DBI alongside. Every number is in `tables.md`, raw runs in `old/`, `new/`, `boot-old/` and `boot-new/`. The page: https://claude.ai/artifact/3XoV6Y1g6KEbp1QpNUmbsW

## Findings

**Reading many rows is 1.2x faster.** Fetching 1000 rows and reading a field takes 3.1 to 3.2 µs a row, down from 3.7 to 3.9. With `no_cache` it is 1.7 to 1.8 µs, down from 2.3 to 2.5 (1.37x to 1.38x), which now matches DBIx::Class objects. Iteration, aggregates, JSON reads and skipping JSON gained 1.1x to 1.2x as well. This is the field-read and fetch work.

**`bare` reads plain hashrefs faster than DBIx::Class's HashRefInflator.** 0.74 to 0.95 µs a row, 1.1x to 1.3x faster than HashRefInflator and about 2x faster than DBIx::Class objects. It is within 0.2 µs of raw DBI.

**Building an ORM no longer loads DateTime, so a scan builds in 6 to 17 ms instead of 64 to 76.** DateTime and its formatters now load on the first date a program reads. This run reads one at startup, so its total time is the same: about 60 ms moved from the build to the first query, as DBIx::Class pays it on its first inflated read. A program that reads no date at startup saves those 60 ms.

**`auto_omit` pays off when JSON is large and rarely read.** Leaving 8 KB JSON documents out makes reading their titles 1.3x faster on SQLite, 1.7x on PostgreSQL and 2.2x on MariaDB, ahead of a full DBIx::Class fetch on PostgreSQL and MariaDB. For small JSON the gain is 4% to 5%. Reading an omitted field without asking for it costs a query per row: 5x to 6x slower for small JSON, 1.3x to 1.4x for the large documents. Selecting it with `fields` brings that back to within 3% to 6% of the same read without auto_omit.

**Everything else is unchanged, within the noise.** Finds, foreign keys, single and bulk writes, transactions, savepoints and counts moved between 8% longer and 11% faster, in mixed directions across the databases. DBIx::Class's own times, which did not change, moved by up to 18%. One scenario looks slower: reading every 8 KB JSON document took 8% to 19% longer. It is too noisy to call: its passes differ by up to 2x, DBIx::Class took 10% to 28% longer on it, and the new version runs two extra players in the same process.

**Against DBIx::Class, the picture is the same as before, a little better.** QuickORM is 5x to 7x faster at finds, 3x at following a foreign key forward and at joins, 2x following one back, and 1.7x to 2x at transactions. DBIx::Class still materializes many rows faster as objects (QuickORM's default takes 1.8x as long), and its aggregates take 7% to 16% less time. The `no_cache` and `bare` paths close that gap.

## Method

- Old is QuickORM 0.000031 (commit 39e22ab6). New is master at 8da440cf, which adds faster field reads and fetches, lazy DateTime loading, the `bare` handle modifier and the opt-in `auto_omit`.
- Both ran with the same harness, each run on fresh throwaway servers (DBIx::QuickDB, data on tmpfs) built and seeded the same way, interleaved: each of 5 passes ran every database with both versions, alternating which went first, and rotated the players' order. The new version has extra players in five scenarios, so a shared player can sit at a different position in the rotation than it did in the old version.
- Each scenario's time is the median of 9 runs after an untimed warmup, per pass. The page shows the median of the 5 passes, so one disturbed pass does not move it. Spread is how far the passes differ.
- Every player in a scenario returns a check value, and the harness stops if any differs from the others.
- DBIx::Class 0.082844 ran with quote_names, auto_savepoint, InflateColumn::DateTime and a JSON inflate_column. It does not change between the two versions, so its old and new times show how much the machine itself moved.
- Players new in this version (`qorm_bare`, `qorm_auto_omit`) have no 0.000031 time.
- Startup runs each config in a fresh process: load, build, connect, find one row and read a date and a JSON value. DBIx::Class and DBI configs ran once, with the new version.
- Abydos, 32 cores. The one-minute load stayed under 1.8 for the whole run.
