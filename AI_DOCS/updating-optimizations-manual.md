# Updating Manual::Optimizations

`lib/DBIx/QuickORM/Manual/Optimizations.pm` quotes timings measured on one
commit. Refresh them when the code they describe changes, or when the owner
asks. Everything here is dev-only: `agent_scripts/` and `AI_DOCS/` are left
out of the CPAN dist.

## Measure

Check out the commit to measure in its own worktree, and run the tools from
the checkout that holds them (`agent_scripts/bench/`). They load `lib` from
the current directory, so the code measured is the worktree's.

Run benchmarks on the dedicated benchmark host (odin), never on the
development machine (owner, 2026-12-12). `agent_scripts/bench/README.md`
lists what a fresh machine needs.

A routine refresh runs the operations benchmark only. The page keeps its
startup and Schema::Loader figures, each labelled with the date and commit
of the run it came from. Re-measure startup only when the owner asks, or
when DBIx::Class::Schema::Loader ships a real update (owner, 2026-12-12).

1. Do not wait for a quiet machine. Its idle load sits near 4, and the owner
   retired the rule to wait for a low load (2026-12-10). Instead, interleave
   what you compare, log the load for every pass, and rerun any pass taken
   under unusual load. `run_all` logs it to `OUT/ops/progress.txt`. To rerun
   pass N on one database, run
   `perl -Ilib TOOLS/bench.pl --db DB --iters 9 --pass N > OUT/ops/passN-DB.jsonl`
   under the lock.
2. Run the benchmark under the shared test lock, so other agents' test runs
   wait instead of disturbing the timings. Pass `--timeout 0`: the lock kills
   anything still running after 300 seconds by default, and a run takes
   about 30 minutes on the four default databases (an estimate, scaled from
   45 minutes on six).

        ~/projects/Agents/bin/agent-test-lock --timeout 0 --jobs 16 --no-author --memory-max 32G -- \
            TOOLS/run_all OUT/ops 9 5

   The databases are the default servers in `TOOLS/BenchLib.pm`: MariaDB
   12.3, MySQL 8.4, PostgreSQL 18, and SQLite, from `~/dbs`. That is one
   long-term release of each MySQL-family server (owner, 2026-12-13). In the
   run at f15a406b4, MariaDB 13.1 measured within noise of 12.3, and MySQL
   26.10 was faster than 8.4 for both ORMs alike. Bring a second MariaDB
   version back once MDEV-41113 is fixed and `UPDATE ... RETURNING` turns on
   by server version. Without `DBS`, the pages show only these servers.

   Put `OUT` in a scratch directory, not in the repository. Results are not
   committed.

### Startup, only when asked

When the owner asks for startup figures, run the boot benchmark after the
operations, under the same lock. It runs the databases `db_list` gives: `DBS`
if set, else the defaults. The DBIC page still has startup figures for
MariaDB 13.1 and MySQL 26.10, so a re-measure that keeps them sets
`DBS="mariadb-12.3 mariadb-13.1 mysql-8.4 mysql-26.10 pg sqlite"`.

    ~/projects/Agents/bin/agent-test-lock --timeout 0 --jobs 16 --no-author --memory-max 32G -- \
        sh -ec 'for db in $(perl -ITOOLS -MBenchLib=db_list -e "print join q{ }, db_list"); do
            case $db in
            mysql-*) perl -Ilib TOOLS/boot/boot.pl --db $db --sizes 10,100 --runs 5 > OUT/boot-$db.jsonl
                     perl -Ilib TOOLS/boot/boot.pl --db $db --sizes 1000 --runs 5 \
                         --only dbi,qorm_scan,qorm_scan_raw,qorm_classes,dbic_plain,dbic_inflate >> OUT/boot-$db.jsonl ;;
            *)       perl -Ilib TOOLS/boot/boot.pl --db $db --sizes 10,100,1000 --runs 5 > OUT/boot-$db.jsonl ;;
            esac; done'

The Schema::Loader config reaches MySQL and MariaDB through DBD::mysql,
which must be built against a MySQL client library (see `~/dbs/README`). On
MySQL, Schema::Loader at 1000 tables takes over 8 minutes a run, so the
command leaves it out there. Say on the page that it is left out.

## Compare the lookup tables

The page's operation figures come from the default lookup table, `Identity`.
Its lookup table section compares `Identity`, `Scoped`, and `Unchecked`
against DBIx::Class. `TOOLS/compare-tables.sh` runs that comparison: one
`bench.pl` process per scenario, lookup table, database, and pass, each under
the test lock with `--timeout 0`. One process cannot host two lookup tables,
and a fresh process keeps one scenario's heap from changing the next one's
timings. The lookup tables take turns going first. The driver logs the load
before each process to `OUT/cmp/progress.txt`, and never waits for it.

    TOOLS/compare-tables.sh OUT/cmp 6 9

Each process runs only the main QuickORM and DBIx::Class players
(`--main-only`), and the write scenarios once per `read_back` entry that
applies (`--read-back as_given,returning,batch,load,load_txn`). DBIx::Class
players run in every process. Its figure comes from the `Identity` process,
and the other two serve as a check on the noise. The README in `TOOLS` lists
DBIx::Class's form of each entry. When a player changes, check what it sends
with `bench.pl --db DB --trace-sql --main-only --read-back ... --only ...`.

A run that is stopped can be started again on the same directory, and it
skips the processes that finished. To rerun one process taken under unusual
load, delete its `OUT/cmp/parts/passN-DB-LOOKUP/NN-SCENARIO.jsonl` and the
joined `OUT/cmp/raw/passN-DB-LOOKUP.jsonl`, then start the driver again.

Then turn the results into tables:

    perl TOOLS/compare-report.pl OUT/cmp                              # terminal text
    perl TOOLS/compare-report.pl --format html OUT/cmp > OUT/cmp/tables.html
    perl TOOLS/compare-report.pl --format pod --head 2 OUT/cmp > OUT/cmp/tables.pod

Each database gets a writes table and a reads table, each cell the median
ops/s over the passes. Writes have one row per write and `read_back` entry
("insert one, load-txn"), with the contexts (autocommit, in txn, own txn, own
savepoint) as column groups and DBIC, Identity, Scoped and Unchecked under
each. Reads have one row per scenario that takes no `read_back`. The best
figure in each group is marked, and a `-` (DBIx::Class has no form of that
entry) is never best. Rows the database lacks are left out. The POD format
puts each table in a `=begin html` block, as the page already does, under
`=headN` per database and `=headN+1` per context, with a `Reads` table last.
The text and HTML formats add a noise list per database: cells whose passes
spread more than ±12%, and rows where DBIx::Class moved that much across the
three processes. The POD format sends that list to standard error. Do not
claim a difference smaller than that noise.

## Lay out the lookup table section

The lookup table section of Optimizations (owner, 2026-12-13):

- Paste the POD format with `--head 2`: one `=head2` per database, one
  `=head3` per context (Autocommit, In TXN, Own TXN, Own savepoint), and a
  reads table. Put the section's NOTES above the first `=head2`, or they land
  under the last database.
- Leave the noise lists off the page. Say in one sentence how big the noise
  was (differences under about 10% in the 2026-12-13 run) and which database
  was noisiest.
- State the commit measured, the number of passes, that rates are ops/s and
  bold is the best in its group, that `-` means DBIx::Class has no form of
  that entry, and that rows a database does not support are left out.
- List DBIx::Class's form of each `read_back` entry (from the README in
  `TOOLS`), say that `rebuild in process` is not like for like, and that
  startup is not measured there.
- Say the run came from a dedicated machine. Do not name it or the host.
- Recompute the summary ranges above the tables (Scoped and Unchecked against
  Identity) from the text report.

The DBIC page's PERFORMANCE COMPARISONS gives no operation tables. It sums up
Identity against DBIx::Class in ranges, computed from the same text report,
and links to the lookup table section.

## What produces what

| Tool | Output |
|---|---|
| `run_all OUT/ops ITERS PASSES` | `OUT/ops/passN-DB.jsonl`, one line per player per scenario, and `OUT/ops/env.txt` with versions and the commit |
| `report.pl OUT/ops` | Markdown tables of the operation run, each figure the median of the passes |
| `compare-tables.sh OUT/cmp PASSES ITERS` | `OUT/cmp/raw/passN-DB-LOOKUP.jsonl`, the main players of every scenario per lookup table, joined from `OUT/cmp/parts`, with `OUT/cmp/progress.txt` and `OUT/cmp/env.txt` |
| `compare-report.pl OUT/cmp` | the comparison tables per database, as text, HTML (`--format html`) or POD (`--format pod`) |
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
- The lookup table comparison quotes `compare-report.pl`. Compare the lookup
  tables with each other, and use its noise list as the measure of noise.
- In the HTML rate tables, the highest rate in a row is bold. A rate of at
  least 0.98 times the highest in its row is a tie, and every tied rate is in
  italics with none in bold. Compare the unrounded rates.

## Recheck

- Every figure on the page, against the new results.
- The date and the commit SHA in "THE NUMBERS", for operations and for
  startup when they come from different runs.
- The lookup table section of Optimizations, and the DBIC page's summary
  ranges and its note that they use `Identity`.
- The canonical-copy caveat in "LEAVING FIELDS OUT", which must not call the
  stale-row case rare (owner ruling, see RULINGS.md).
- The links to and from the page: the Manual index, the main module's
  QUICKSTART, Caching, DBIC, and BulkInsert.

Then run `~/projects/Agents/bin/agent-test-lock -- prove -Ilib -It/lib
t/acceptance/Manual/Optimizations.t t/acceptance/Examples.t`, and have an independent reviewer recompute every
figure from the results before committing.
