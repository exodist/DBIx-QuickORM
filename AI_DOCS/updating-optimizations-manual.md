# Updating Manual::Optimizations

`lib/DBIx/QuickORM/Manual/Optimizations.pm` quotes timings measured on one
commit. Refresh them when the code they describe changes, or when the owner
asks. Everything here is dev-only: `agent_scripts/` and `AI_DOCS/` are left
out of the CPAN dist.

## Measure

Check out the commit to measure in its own worktree, and run the tools from
the checkout that holds them (`agent_scripts/bench/`). They load `lib` from
the current directory, so the code measured is the worktree's.

1. Wait for a quiet machine: the one-minute load under 1.5, no test runs or
   other benchmarks. Busy machines move the numbers more than most changes do.
2. Run both benchmarks under the shared test lock, so other agents' test runs
   wait instead of disturbing the timings. Pass `--timeout 0`: the lock kills
   anything still running after 300 seconds by default, and a full run takes
   about 45 minutes on six databases.

        ~/projects/Agents/bin/agent-test-lock --timeout 0 --jobs 16 --no-author --memory-max 32G -- \
            sh -ec 'TOOLS/run_all OUT/ops 9 5 && for db in $(perl -ITOOLS -MBenchLib=db_names -e "print join q{ }, db_names"); do
                case $db in
                mysql-*) perl -Ilib TOOLS/boot/boot.pl --db $db --sizes 10,100 --runs 5 > OUT/boot-$db.jsonl
                         perl -Ilib TOOLS/boot/boot.pl --db $db --sizes 1000 --runs 5 \
                             --only dbi,qorm_scan,qorm_scan_raw,qorm_classes,dbic_plain,dbic_inflate >> OUT/boot-$db.jsonl ;;
                *)       perl -Ilib TOOLS/boot/boot.pl --db $db --sizes 10,100,1000 --runs 5 > OUT/boot-$db.jsonl ;;
                esac; done'

   The databases are `db_names` in `TOOLS/BenchLib.pm`: MariaDB 12.3 and 13.1,
   MySQL 8.4 and 26.10, PostgreSQL 18, and SQLite, from `~/dbs`. The startup
   run's Schema::Loader config reaches MySQL and MariaDB through DBD::mysql,
   which must be built against a MySQL client library (see `~/dbs/README`).

   On MySQL, Schema::Loader at 1000 tables takes over 8 minutes a run, so the
   command leaves it out there. Say on the page that it is left out.

   Put `OUT` in a scratch directory, not in the repository. Results are not
   committed.
3. Record the load at the start and end. If it went above about 2, run again.

## What produces what

| Tool | Output |
|---|---|
| `run_all OUT/ops ITERS PASSES` | `OUT/ops/passN-DB.jsonl`, one line per player per scenario, and `OUT/ops/env.txt` with versions and the commit |
| `report.pl OUT/ops` | Markdown tables of the operation run, each figure the median of the passes |
| `page_data.pl OUT/ops OUT/boot-*.jsonl` | the operation run, and the startup runs given after it, as JSON for the HTML results page |
| `boot/boot.pl --db DB` | one JSON line per startup config and table count |
| `boot/boot_report.pl FILES` | Markdown tables of the startup runs |

## Turn results into the page's figures

- Use the median of the five passes for each player, not the mean, so one
  disturbed pass does not move a figure. `report.pl` gives it. Shown to two
decimals, so for finer figures take the median of the `per_op` values in
  `OUT/ops/passN-DB.jsonl`.
- Give a range across the databases, or a small table, MariaDB first. Say
  where MySQL and MariaDB differ. Reads of many rows are per row.
- `rebuild_in_process` is not like for like: QuickORM reuses the process's
  scan (`qorm_rescan` scans again), DBIx::Class clones compiled classes.
  Startup in a fresh process is the boot benchmark.
- Compare each faster form with QuickORM's default form and with DBIx::Class
  (objects, and HashRefInflator where it applies). Raw DBI is a baseline, not always the fastest.
- DBIx::Class's own times show the run's noise. Do not claim a difference
  smaller than how much DBIx::Class moved.
- Every player in a scenario returns a check value, and the harness stops when
  they disagree. A run that finished is a run where they agreed.
- No version numbers. The page describes the code as it is.

## Recheck

- Every figure on the page, against the new results.
- The date and the commit SHA in "THE NUMBERS".
- The canonical-copy caveat in "LEAVING FIELDS OUT", which must not call the
  stale-row case rare (owner ruling, see RULINGS.md).
- The links to and from the page: the Manual index, the main module's
  QUICKSTART, Caching, DBIC, and BulkInsert.

Then run `~/projects/Agents/bin/agent-test-lock -- prove -Ilib -It/lib
t/acceptance/Manual/Optimizations.t t/acceptance/Examples.t`, and have an independent reviewer recompute every
figure from the results before committing.
