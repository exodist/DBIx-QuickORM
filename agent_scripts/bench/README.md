# Benchmarks

Dev-only. Not shipped (`dist.ini` excludes `agent_scripts/`). Compares
DBIx::QuickORM with DBIx::Class and raw DBI on common operations, on SQLite,
PostgreSQL, and MariaDB.

| File | What it does |
|---|---|
| `bench.pl` | Runs every scenario on one database (`--db sqlite\|pg\|mariadb`, `--iters N`, `--only a,b`), one JSON line per implementation. |
| `BenchLib.pm` | Starts the database (DBIx::QuickDB from `~/dbs` for PostgreSQL and MariaDB, a temp file for SQLite), creates and seeds the schema, holds the DBIx::Class schema and the timing helper. |
| `run_all` | Every database, one at a time, for several passes, into a results directory. |
| `report.pl` | Turns a results directory into Markdown tables. |
| `page_data.pl`, `page_template.html` | Turn a results directory into the HTML results page (the data JSON is pasted into the template). |
| `results/<date>/` | A run's raw results, its tables, and a written report. |

Every implementation in a scenario returns a check value, and the run aborts
when they disagree. Each timing is one untimed warmup, then the median of N
runs, with setup outside the timed part. The order of the players rotates
each pass (`--pass`), so state one leaves behind is spread evenly.

    agent_scripts/bench/run_all /tmp/bench 15 5
    perl agent_scripts/bench/report.pl /tmp/bench > /tmp/bench/tables.md
