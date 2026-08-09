# Testing

The shared policy in `~/projects/Agents/TESTING.md` governs general test
execution, resource protection, layout, provenance, timing, TODO disposition,
and author-only tests. This file contains only DBIx-QuickORM-specific details.

This project also opts into the database-test operations in
`~/projects/Agents/DATABASES.md`.

## Routine suite

The routine agent and pre-review command is:

```text
AUTOMATED_TESTING=0 ~/projects/Agents/bin/agent-test-lock -- \
    prove --timer -Ilib -j16 -r t/
```

The wrapper supplies `AUTHOR_TESTING=1`, the shared lock, and the timeout. A
non-author run is used only when deliberately checking non-author behavior.
All four test categories run in the ordinary suite; they are not execution
tiers.

## Project layout details

The test-layout declaration and exact strict audit command are recorded in
`AGENTS_OVERRIDE.md`.

Unit tests omit the fixed `lib/DBIx/QuickORM` prefix and mirror the remaining
case-sensitive path:

```text
lib/DBIx/QuickORM.pm                  -> t/unit/QuickORM.t
lib/DBIx/QuickORM/Row.pm              -> t/unit/Row.t
lib/DBIx/QuickORM/Schema/Table.pm     -> t/unit/Schema/Table.t
```

A module may instead use meaningful suffixed tests such as `Row_fetch.t` and
`Row_store.t`. POD-only modules below `lib/DBIx/QuickORM/Manual/` are excluded
from the unit mirror. Their acceptance tests mirror the Manual path:

```text
lib/DBIx/QuickORM/Manual.pm           -> t/acceptance/Manual.t
lib/DBIx/QuickORM/Manual/Types.pm     -> t/acceptance/Manual/Types.t
```

The root-level `t/00-report.t` and `t/01-test-support.t` are approved
suite-wide special tests. Upstream SQL-builder tests below
`t/unit/SQLBuilder/Internal/Engine/upstream/` are an approved unit-mirror
special prefix.

An explicit `SCHEMA_DIR` is exact; the test helper does not rewrite it.
Shared fixtures named by several tests live below `t/fixtures/`.

## Database test details

SQLite uses `DBD::SQLite` directly. Non-default flavors and ephemeral setups
use `DBIx::QuickDB` through `Test2::Tools::QuickDB`, including live discovery
of applicable installations below `~/dbs/`. Tests create their own schemas;
the distribution ships none.

When a concurrent suite reports a file over the shared slow-test threshold,
the isolated project diagnostic is:

```text
AUTOMATED_TESTING=0 DBIXQORM_TEST_CONCURRENCY=1 DBIXQORM_TEST_TIMING=1 \
    ~/projects/Agents/bin/agent-test-lock --jobs 1 -- \
    prove --timer -Ilib path/to/test.t
```

`DBIXQORM_TEST_TIMING` reports the elapsed time of each complete
database-install and driver subtest, including database startup, fixture
loading, the test body, and any deliberate end delay. It is silent by default
and never turns slowness into a test failure.
