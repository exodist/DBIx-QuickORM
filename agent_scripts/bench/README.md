# Benchmarks

Dev-only. Not shipped (`dist.ini` excludes `agent_scripts/`). Compares
DBIx::QuickORM with DBIx::Class and raw DBI on common operations, on MariaDB
12.3, MySQL 8.4, PostgreSQL 18, and SQLite. `@SERVERS` in `BenchLib.pm` lists
every server known, in the order reports use (MariaDB first), and marks the
default ones. Set `DBS` (space-separated names) to run other servers. The
runners and the reports both read it through `db_list` in `BenchLib.pm`, so
give the same `DBS` to a report as to the run it reads. Without it they cover
the default servers.

By default the benchmarks run one long-term release of each MySQL-family
server (owner, 2026-12-13). The test suite still runs both versions of each.
In the run at f15a406b4, MariaDB 13.1 measured within noise of 12.3. MySQL
26.10 was faster than 8.4 for both ORMs alike. `BenchLib.pm` still knows
`mariadb-13.1` and `mysql-26.10`, so `DBS="..."` can name them. Bring a second
MariaDB version back once MDEV-41113 is fixed and `UPDATE ... RETURNING` turns
on by server version.

| File | What it does |
|---|---|
| `bench.pl` | Runs every scenario on one database (`--db NAME`, `--iters N`, `--only a,b`), one JSON line per implementation. Options below. |
| `BenchLib.pm` | The database list (`db_list`, `db_info`). Starts a database (DBIx::QuickDB from `~/dbs` for the servers, connecting to MySQL and MariaDB through DBD::MariaDB, a temp file for SQLite), creates and seeds the schema, holds the DBIx::Class schema and the timing helper. |
| `run_all` | Every database, one at a time, for several passes, into a results directory. `DBS="pg sqlite"` runs fewer. |
| `compare-tables.sh` | The like-for-like comparison run: every database, every lookup table, several passes, into `OUTDIR/raw`. See below. |
| `compare-report.pl` | Turns a `compare-tables.sh` directory into the comparison tables, as terminal text, HTML, or POD. |
| `report.pl` | Turns a results directory into Markdown tables. It and `page_data.pl` share `BenchLib`'s `summarize`, so both quote the same figures. |
| `page_data.pl`, `page_template.html` | Turn a results directory (and startup results, given after it) into the HTML results page (the data JSON is pasted into the template). |
| `boot/` | The startup benchmark: `boot.pl` builds 10, 100 and 1000 table databases and times fresh processes, `boot_report.pl` makes tables. Schema::Loader reaches MySQL and MariaDB through DBD::mysql, which has to be built against a MySQL client library. |

Results are not committed. Run into a scratch directory.

## A fresh machine

The benchmarks need a quiet machine of their own, so they may run on a host
other than the one you develop on. It needs:

- A checkout of this repository. Run the tools from its root: they load `lib`
  from the current directory, so the code measured is that checkout's.
- Perl with the dist's own dependencies (`cpanm --installdeps .` in the
  checkout), plus `DBIx::Class` (the figures quote 0.082844),
  `DBIx::QuickDB`, `DBD::SQLite`, `DBD::Pg`, `DBD::MariaDB` 1.23 or later
  (for the MySQL-family batch), `Cpanel::JSON::XS`, and
  `DateTime::Format::SQLite`, `DateTime::Format::Pg` and
  `DateTime::Format::MySQL`.
- The database servers, which DBIx::QuickDB starts from
  `~/dbs/<engine>-<version>/bin`: `mariadb-12.3`, `mariadb-13.1`, `mysql-8.4`,
  `mysql-26.10` and `postgresql-18` (the paths are in `BenchLib.pm`).
  SQLite needs no server. The MySQL and MariaDB installs are the vendors'
  binary tarballs unpacked there. PostgreSQL is built from source with
  `--prefix=$HOME/dbs/postgresql-18`. `DBS="pg sqlite"` runs only the
  databases a machine has.
- Optionally, the shared test lock. `compare-tables.sh` looks for it at
  `~/projects/Agents/bin/agent-test-lock`, or at `$AGENT_TEST_LOCK`, and runs
  without it when it is not there. A machine that runs nothing else does not
  need it.
- Optionally, for `boot/`'s Schema::Loader config, `DBD::mysql` built against
  a MySQL client library.
`AI_DOCS/updating-optimizations-manual.md` says how to refresh
DBIx::QuickORM::Manual::Optimizations from a run.

Every implementation in a scenario returns a check value, and the run aborts
when they disagree. Each timing is one untimed warmup, then the median of N
runs, with setup outside the timed part. The order of the players rotates
each pass (`--pass`), so state one leaves behind is spread evenly.

    agent_scripts/bench/run_all /tmp/bench 15 5
    perl agent_scripts/bench/report.pl /tmp/bench > /tmp/bench/tables.md

## bench.pl options

| Option | What it does |
|---|---|
| `--lookup CLASS` | Passes `lookup => CLASS` (`Identity`, `Scoped`, or `Unchecked`) to every `DBIx::QuickORM->new()` it makes. Without it QuickORM uses its default, `Identity`. |
| `--read-back ENTRY,...` | In the write scenarios that take `read_back`, replaces the main players with one per entry that applies on the database: `qorm_ENTRY`, using an ORM with `read_back => [ENTRY]`, and `dbic_ENTRY` where DBIx::Class has a form of the entry. Their other `qorm_` players are left out. |
| `--main-only` | Runs only each scenario's main QuickORM and DBIx::Class players (`qorm` and `dbic`, or the `main` pair, as for `insert_many`). |
| `--list` | Prints the scenario names in run order and exits. It still builds the database first. |
| `--trace-sql` | Times nothing. Runs each player once and prints how many statements it sends per operation, and the first few, so you can check a player sends what it claims. |

Every JSON line names the scenario's `label` and the `lookup` table. A main
player's line also has `side` (`qorm` or `dbic`), and a write scenario's
lines have `context`, plus `entry` with `--read-back`.

The write scenarios that take `read_back` write one post at a time in a
context: `insert_rows` (autocommit), `insert_rows_txn` (in txn, one
transaction around all the writes), `transactions` (own txn, each write in its
own transaction), `savepoints` (own savepoint, each write in its own savepoint
inside one transaction), `update_rows` and `update_rows_txn`.

DBIx::Class's form of each `read_back` entry:

| Entry | DBIx::Class |
|---|---|
| `as_given` | `create()` or `update()` |
| `returning` | Inserts only, on PostgreSQL only: `create()` on a schema whose columns set `retrieve_on_insert`. DBIx::Class sends `INSERT ... RETURNING` for that only on PostgreSQL, and has no `UPDATE ... RETURNING`. |
| `batch` | None |
| `load` | The write, then `discard_changes()` |
| `load_txn` | In autocommit, `txn_do()` around the write and `discard_changes({for => 'update'})`. Inside a transaction, the same two calls with no `txn_do()`, since a nested one would add a savepoint. SQLite has no `FOR UPDATE`, and DBIx::Class leaves it out there. |

## Comparison tables

`compare-tables.sh` runs one `bench.pl` process per scenario, lookup table,
database, and pass. One process cannot host two lookup tables, and a scenario
run after others can be slowed or sped up by the heap they left behind, so
each scenario starts fresh. Database setup in each process is not timed. Each
runs with `--main-only --read-back as_given,returning,batch,load,load_txn`, under
`agent-test-lock --jobs 16 --timeout 0` when the lock is there (see above).
Each scenario runs for all three lookup tables before the next scenario
starts, and the lookup tables take turns going first. It logs the load before
each process to
`OUTDIR/progress.txt` and never waits for a lower load. Each process writes
`OUTDIR/parts/passN-DB-LOOKUP/NN-SCENARIO.jsonl`, and once a database's pass
is done they are joined in run order into `OUTDIR/raw/passN-DB-LOOKUP.jsonl`.
Running it again on the same directory resumes.

    agent_scripts/bench/compare-tables.sh OUTDIR [PASSES] [ITERS]    # 6 passes, --iters 9 by default
    agent_scripts/bench/compare-tables.sh /tmp/cmp 6 9
    perl agent_scripts/bench/compare-report.pl /tmp/cmp
    perl agent_scripts/bench/compare-report.pl --format pod --head 2 /tmp/cmp > /tmp/cmp/tables.pod

`compare-report.pl` writes two tables per database, each cell the median
ops/s over the passes:

- Writes: one row per write and `read_back` entry ("insert one, load-txn"),
  with the contexts (autocommit, in txn, own txn, own savepoint) as column
  groups, and DBIx::Class, Identity, Scoped and Unchecked under each. Updates
  have no own txn or own savepoint scenario, so those groups show `n/a`.
- Reads: every scenario that takes no `read_back`, including `insert many`,
  `bulk update` and the deletes.

The best figure is marked within each context group (`*` in text, bold in
HTML and POD). A `-`, where DBIx::Class has no form of the entry, is never
best. Rows the database lacks are left out: no `returning` on MySQL or for
MariaDB updates, and no `batch` outside the MySQL family. DBIx::Class's
figure comes from the `Identity` process. The other two processes' figures,
and every cell whose passes spread more than ±12% (half the min-max range),
are in the noise list under each database. With `--format pod`, the noise
list goes to standard error.

`--format text` (the default) prints aligned columns for a terminal.
`--format html` prints a table with a two-level header. `--format pod` prints,
per database, a `=headN` section and one `=headN+1` per context plus Reads
(`--head N`, default 2), each table in a `=begin html` block, the way
DBIx::QuickORM::Manual::Optimizations shows its tables.
