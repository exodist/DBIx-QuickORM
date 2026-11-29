# Benchmarks

Dev-only. Not shipped (`dist.ini` excludes `agent_scripts/`). Compares
DBIx::QuickORM with DBIx::Class and raw DBI on common operations, on MariaDB
12.3 and 13.1, MySQL 8.4 and 26.10, PostgreSQL 18, and SQLite. The list, and
the order reports use (MariaDB first), is `db_names` in `BenchLib.pm`.

| File | What it does |
|---|---|
| `bench.pl` | Runs every scenario on one database (`--db NAME`, `--iters N`, `--only a,b`), one JSON line per implementation. |
| `BenchLib.pm` | The database list (`db_names`, `db_info`). Starts a database (DBIx::QuickDB from `~/dbs` for the servers, connecting to MySQL and MariaDB through DBD::MariaDB, a temp file for SQLite), creates and seeds the schema, holds the DBIx::Class schema and the timing helper. |
| `run_all` | Every database, one at a time, for several passes, into a results directory. `DBS="pg sqlite"` runs fewer. |
| `report.pl` | Turns a results directory into Markdown tables. It and `page_data.pl` share `BenchLib`'s `summarize`, so both quote the same figures. |
| `page_data.pl`, `page_template.html` | Turn a results directory (and startup results, given after it) into the HTML results page (the data JSON is pasted into the template). |
| `boot/` | The startup benchmark: `boot.pl` builds 10, 100 and 1000 table databases and times fresh processes, `boot_report.pl` makes tables. Schema::Loader reaches MySQL and MariaDB through DBD::mysql, which has to be built against a MySQL client library. |

Results are not committed. Run into a scratch directory.
`AI_DOCS/updating-optimizations-manual.md` says how to refresh
DBIx::QuickORM::Manual::Optimizations from a run.

Every implementation in a scenario returns a check value, and the run aborts
when they disagree. Each timing is one untimed warmup, then the median of N
runs, with setup outside the timed part. The order of the players rotates
each pass (`--pass`), so state one leaves behind is spread evenly.

    agent_scripts/bench/run_all /tmp/bench 15 5
    perl agent_scripts/bench/report.pl /tmp/bench > /tmp/bench/tables.md
