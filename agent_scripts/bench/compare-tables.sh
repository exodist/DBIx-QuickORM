#!/bin/sh
# Agent Note: dev-only. Runs bench.pl for the like-for-like comparison tables (compare-report.pl): every database,
# every scenario, every lookup table, PASSES passes, into OUTDIR. Each scenario runs in its own bench.pl process, so no
# scenario's timings depend on the heap an earlier one left behind. The database setup in each process is not timed.
# Each process takes the shared test lock on its own, so other runs fit between processes but never during one. Set
# AGENT_TEST_LOCK to the lock's path on another host. When it is not there, the processes run without it. The driver
# never waits for the load, only logs it. Run it from the checkout to measure, since bench.pl loads lib from the
# current directory. Results already in OUTDIR are kept, so running it again resumes.
# Usage: agent_scripts/bench/compare-tables.sh OUTDIR [PASSES] [ITERS]   (DBS="pg sqlite" runs fewer databases, and
# SCENARIOS="find_pk count" fewer scenarios)
set -e
out=${1:?usage: compare-tables.sh OUTDIR [PASSES] [ITERS]}
passes=${2:-6}
iters=${3:-9}
here=$(cd "$(dirname "$0")" && pwd)
lock=${AGENT_TEST_LOCK:-$HOME/projects/Agents/bin/agent-test-lock}
DBS=$(perl -I"$here" -MBenchLib=db_list -e 'print join " ", db_list')
LOOKUPS="Identity Scoped Unchecked"
mkdir -p "$out/raw" "$out/parts"
if [ -x "$lock" ]; then
    run_locked() { "$lock" --timeout 0 --jobs 16 --no-author --memory-max 32G --quiet -- "$@"; }
else
    echo "compare-tables.sh: no test lock at $lock, running without it" >&2
    run_locked() { "$@"; }
fi
{
    echo "started: $(date -Iseconds)"
    echo "host: $(hostname), $(nproc) cpus, $(sed -n 's/^model name\s*: //p' /proc/cpuinfo | head -1)"
    echo "perl: $(perl -e 'print $^V')"
    perl -e 'for (qw/DBI DBD::SQLite DBD::Pg DBD::MariaDB DBIx::Class DBIx::QuickDB SQL::Abstract/) { my $v = eval "require $_; \$${_}::VERSION"; print "$_ $v\n" }'
    echo "git: $(git rev-parse --short HEAD)"
    echo "passes: $passes, iters: $iters, dbs: $DBS"
} >> "$out/env.txt"

# The scenario names in run order. SQLite needs no server, so listing them costs little.
scenarios=${SCENARIOS:-$(perl -Ilib "$here/bench.pl" --db sqlite --list)}

for pass in $(seq 1 "$passes"); do
    # The lookup tables take turns going first, one step per pass.
    set -- $LOOKUPS
    i=1
    while [ $i -lt $(( (pass - 1) % 3 + 1 )) ]; do set -- "$@" "$1"; shift; i=$((i + 1)); done
    order="$*"
    for db in $DBS; do
        # Each scenario runs for every lookup table before the next scenario starts. A part that exists is done, even
        # when empty, since a database can lack every player of a scenario.
        n=0
        for sc in $scenarios; do
            n=$((n + 1))
            for lk in $order; do
                dir="$out/parts/pass$pass-$db-$lk"
                f="$dir/$(printf %02d $n)-$sc"
                [ -e "$f.jsonl" ] && continue
                mkdir -p "$dir"
                echo "pass $pass $db $lk $sc $(date -Iseconds) load $(cut -d' ' -f1-3 /proc/loadavg)" >> "$out/progress.txt"
                run_locked perl -Ilib "$here/bench.pl" --db "$db" --iters "$iters" --pass "$pass" --lookup "$lk" --main-only \
                    --only "$sc" --read-back as_given,returning,batch,load,load_txn > "$f.tmp" 2> "$f.err"
                mv "$f.tmp" "$f.jsonl"
            done
        done
        # One file per lookup table, its scenarios in run order, as compare-report.pl reads them.
        for lk in $order; do
            f="$out/raw/pass$pass-$db-$lk.jsonl"
            [ -s "$f" ] && continue
            cat "$out/parts/pass$pass-$db-$lk"/*.jsonl > "$f.tmp"
            mv "$f.tmp" "$f"
        done
        echo "    done pass $pass $db $(date -Iseconds) load $(cut -d' ' -f1-3 /proc/loadavg)" >> "$out/progress.txt"
    done
done
echo "finished: $(date -Iseconds)" >> "$out/env.txt"
