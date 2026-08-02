# Testing

This document is the canonical source for the test-suite structure and
contributor testing policy. Test-code formatting and Perl conventions remain
in `STYLE_GUIDE.md`.

## Test categories and layout

All ordinary tests run during CPAN installation and live in one of four
categories:

```text
t/
    00-report.t
    01-test-support.t
    unit/
    acceptance/
    regression/
    integration/
    lib/
    fixtures/
    scripts/ (when used)
```

Only suite-wide diagnostics, harness/meta tests, and other explicitly approved
special tests live directly under `t/`. A numeric prefix does not by itself
make a feature test special. Numbered component suites remain nested with the
component and must not depend on serial execution.

Classify a test according to why it exists, using this precedence when more
than one category appears applicable:

1. `regression` reproduces a particular fixed defect.
2. `acceptance` proves a published API, promise, or documented workflow.
3. `integration` proves that multiple units or operations interact correctly
   when the behavior is not primarily a published contract or bug reproducer.
4. `unit` directly exercises one implementation module or unit, including
   private behavior where useful.

Independently motivated sections in one test should be split when they belong
to different categories. Do not split tests merely to disguise their total
runtime.

`t/lib/` contains importable Perl test helpers. `t/scripts/` is reserved for
programs invoked by tests and is not created while empty. Neither location
contains `.t` files. There are no category-local helper, fixture, or script
directories.

## Naming and mirrors

Unit tests omit the fixed `lib/DBIx/QuickORM` prefix and mirror the remaining
case-sensitive implementation path. For example:

```text
lib/DBIx/QuickORM.pm                  -> t/unit/QuickORM.t
lib/DBIx/QuickORM/Row.pm              -> t/unit/Row.t
lib/DBIx/QuickORM/Schema/Table.pm     -> t/unit/Schema/Table.t
```

A module may instead have multiple suffixed tests such as `Row_fetch.t` and
`Row_store.t`. Every implementation module must have an exact or suffixed
mirror with meaningful coverage. POD-only modules below
`lib/DBIx/QuickORM/Manual/` are excluded from the unit mirror.

Manual acceptance tests mirror the path below `DBIx::QuickORM`:

```text
lib/DBIx/QuickORM/Manual.pm           -> t/acceptance/Manual.t
lib/DBIx/QuickORM/Manual/Types.pm     -> t/acceptance/Manual/Types.t
```

Other acceptance paths follow the public surface where useful. Regression and
integration tests use concise descriptive names below their category.

Test basenames should generally remain at roughly 100 characters or fewer.
Long filenames are supported; there is no 8.3 compatibility target. Paths must
not differ only by capitalization because supported platforms may use
case-insensitive filesystems.

## Fixtures

Test-owned fixtures stay beside the owning test in a directory formed by
replacing `.t` with `.fixtures`:

```text
t/acceptance/Aside.t
t/acceptance/Aside.fixtures/sqlite.sql
```

The suffix prevents a fixture directory from colliding with a directory of
mirrored module tests. No directory may both contain `.t` files and serve as a
fixture directory.

Fixtures used by multiple tests live under `t/fixtures/`. Consumers specify
that shared path explicitly with `SCHEMA_DIR`. An explicit `SCHEMA_DIR` is
always exact; the test helper does not rewrite it.

## Test origin

Every `.t` file has one of these headers as its first substantive line:

```perl
# Test origin: human
# Test origin: AI
# Test origin: mixed
```

Tests copied from an `old*/` reference tree remain human-origin even when an
AI performs the copy. In upstream-derived tests, the origin header precedes the
retained source and licensing header.

In a mixed file, a substantial coherent section created by AI is marked at its
section or subtest boundary:

```perl
# Test origin: AI
```

An AI-created section of 15 or more source lines must be marked. Edits and
small additions inside an existing section inherit that section and do not
need markers. Unmarked sections added later are presumed human-origin; humans
are not required to add section markers. When existing human and AI material
is combined, human material stays above AI material.

Origin records meaningful section provenance, not individual assertions or
the identity of the last editor.

## Running tests

All four categories run by default. Agent-run `prove` commands always enable
per-file timing:

```text
prove --timer -Ilib -j16 -r t/
AUTHOR_TESTING=1 AUTOMATED_TESTING=0 prove --timer -Ilib -j16 -r t/
```

`make test` also runs the complete ordinary suite. A category may be run alone
as a development subset; categories are not execution tiers. Tests for
unavailable non-default database flavors skip themselves.

When the optional local `yath` program is available, use `-T` to display job
timing. `Test2::Harness` is not a project dependency.

Use direct `DBD::SQLite` for the default backend. Non-default flavors and
ephemeral setups use `DBIx::QuickDB` through `Test2::Tools::QuickDB`, including
the installations under `~/dbs/` when available. Tests create the schema they
need; this distribution ships no schema.

## Runtime investigation

If a concurrent suite reports a test file taking over 60 seconds, consult the
git-ignored `TEST_TIMING.md`. If it has no recent comparable investigation, or
the concurrent duration changed by more than 15 seconds, rerun that test alone
with harness and database concurrency removed:

```text
DBIXQORM_TEST_CONCURRENCY=1 DBIXQORM_TEST_TIMING=1 \
    prove --timer -Ilib path/to/test.t
```

Schedule isolated and full-suite timing runs when no other agent is running a
test harness or database-heavy diagnostic. Editing may continue during that
window. `DBIXQORM_TEST_TIMING` causes `do_for_all_dbs` to diagnose the elapsed
time of each complete database-install/DBD-driver subtest, including database
startup, fixture loading, the test body, and any deliberate end delay. It is
silent by default and never makes a slow test fail.

Record timing history at one-second granularity. Each `TEST_TIMING.md` entry
includes:

- date and commit;
- command and external/internal concurrency;
- concurrent file duration;
- available database sets and DBD drivers, including skips;
- host identity, active-agent count, and other suite activity;
- isolated per-flavor times where applicable; and
- the investigation disposition.

Only entries with comparable host, inventory, concurrency, agent load, and
test load may avoid a repeated investigation. Losing the ignored ledger is not
serious; regenerate it by timing and reinvestigating the slow files.

For a genuinely slow flavor or whole-file test, first look for straightforward
acceleration such as replacing sleeps with IPC, avoiding redundant database
setup, or removing unnecessary polling. Do not game the threshold by
mechanically splitting the same workload. Escalate unresolved cases for a
project decision. Splitting an essential test is considered only when its work
is genuinely independent and harness concurrency reduces total wall time.

## Correct failing tests and deferred decisions

When a correct new test exposes a runtime defect, use the narrowest useful
Test2 TODO scope and record the defect for follow-up rather than weakening the
assertion. Do the same for ambiguous published promises, architecture
conflicts, and coverage that cannot be written without a significant ruling.
Continue unrelated work.

During a multi-phase test effort, unresolved items live in its tracked
deferral ledger. A TODO may remain in the final tree only after an explicit
user ruling, recorded beside it in a dated durable comment using this form:

```perl
# Phase-5 disposition (YYYY-MM-DD): reason the TODO remains
```

## Author-only tests

Source `xt/` is reserved for future author/release gates which are too slow or
too fragile for ordinary CPAN installation testing. No fixed duration moves a
test there automatically, and moving one requires an explicit project
decision. Such tests use `AUTHOR_TESTING` only. Dist::Zilla currently generates
`xt/author/pod-syntax.t` in built distributions; that generated file is not a
source-tree author test.

## Layout auditor

Run the development-only layout auditor from the repository root:

```text
perl agent_scripts/audit-test-layout --mode report
perl agent_scripts/audit-test-layout --mode structure
perl agent_scripts/audit-test-layout --mode unit
perl agent_scripts/audit-test-layout --mode manual
perl agent_scripts/audit-test-layout --mode combined
perl agent_scripts/audit-test-layout --mode strict
```

`report` inventories an incomplete migration without failing for layout debt.
The later modes progressively enforce structure, implementation-unit mirrors,
Manual acceptance mirrors, their combination, and the final no-exception
state. While work is incomplete, `--deferrals TEST_REORG_DEFERRALS.md` allows
the auditor to display the tracked exceptions that remain for follow-up.
