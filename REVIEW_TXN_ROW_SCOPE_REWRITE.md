# Transaction and RowScope rewrite: reviewer context

## Review target

- Branch: `txn-row-scope-rewrite`
- Worktree: `worktrees/txn-row-scope-rewrite`
- Base: master at `05edc7dd8e5454fbac3625f61ef528479e17e0de`
- Do not expect compatibility with RowManager, RowData frame APIs, `for_txn`,
  relative transaction callbacks, or per-handle internal-transaction switches.

The authoritative contract is the `Connection-owned RowScope transaction
model` addendum at the end of `ARCHITECTURE.md`. The decision history and
rejected alternatives are summarized in
`AI_DOCS/2026-07-20-transaction-row-scope-rewrite.md`.

## Mental model

There is one stable managed Row facade per live database identity when dedup is
enabled. The facade does not own mutable database state. Its connection has a
permanent base RowScope and pushes a child RowScope for every root transaction,
savepoint, joined nested transaction, and internal atomic operation.

A root's first ordinary use of an existing Row queries the database. A
savepoint/joined child copies safe parent state. A confirmed commit replaces
the parent's corresponding state exactly; rollback or unknown outcome discards
the child. CAS deliberately uses the closest materialized trusted raw
observation without querying just because a boundary was crossed.

Rows without complete primary keys are immutable detached snapshots. Statements
and iterators materialize into their weakly retained birth scope, not the scope
that happens to be current when they are consumed. A rollback-only root blocks
all result consumption until it is rolled back, including base-born streams.

## Suggested review order

1. `RowState.pm`, then `IdentityMap.pm`.
2. `RowScope.pm`, especially merge preflight, invalidation, and deterministic
   identity effects.
3. `Connection/Rows.pm` and `Row.pm` for facade construction and resolution.
4. `Connection.pm` and `Connection/Transaction.pm` for boundary ordering,
   unknown outcomes, callback timing, and retry provenance.
5. `Handle.pm`, `Role/STH.pm`, and the STH variants for write routing and birth
   scopes.
6. Join handling, deleted legacy modules, tests, manuals, and architecture.

## High-value invariants to challenge

- No child state or identity mutation reaches the parent before confirmed
  database success.
- Merge preflight cannot partially apply a rekey collision or identity swap.
- A root first-use query cannot be bypassed by stale base cache data or pending
  base changes.
- Joined child failure after any database work dooms the root, even when the
  inner exception is caught or work occurred in a nested joined descendant.
- Unknown outcomes never merge and are never marked retryable.
- Internal SELECT-then-write operations materialize and finish inside their
  internal child before it closes.
- Source/key/global invalidation reaches inherited identities and rolls back
  cleanly.
- An iterator cannot materialize into a closed scope or obsolete epoch.
- A rollback-only root rejects transaction-born and base-born result
  consumption alike; surviving base streams resume after rollback.
- Weak indexes do not retain Rows or grow indefinitely under high-cardinality
  churn.

## Deliberate API changes

- `quick(dedup => ..., cache => ...)` replaces `row_manager` selection.
- Connection `manager`, Row `row_data`, state-cache/frame accessors, and
  `for_txn` are gone.
- PK-less query results are immutable detached snapshots.
- `on_parent_*`, `on_root_*`, `force`, `ignore_aside`, and `ignore_forks`
  transaction parameters are rejected.
- Durable callbacks use `after_commit`, `after_rollback`, and
  `after_completion`.
- Aside and forked queries no longer block managed transactions; they remain
  base-scoped.
- Raw DBI transaction control is rejected at database-operation and result
  materialization boundaries.

## Test entry points

The full required suite is:

```text
prove --timer -Ilib -j16 -r t/
```

Focused new coverage is in:

- `t/unit/IdentityMap.t`
- `t/regression/join_row_subrows.t`
- `t/unit/RowState_scope.t`
- `t/unit/RowScope.t`
- `t/integration/RowScopeTransactions.t`
- `t/regression/row_identity_fixes.t`
- `t/unit/Connection/Rows.t`
- `t/regression/transaction_audit.t`
- `t/acceptance/Caching.t`
- `t/regression/cache_fixes.t`
- `t/integration/DuckDB.t`

The multi-database suite may print known MySQL/MariaDB fixture warnings about a
missing `mysql.event` table and slow test-server shutdown. Those warnings are
environmental; rely on the final prove result and per-file status.

## Verification at handoff

- `prove --timer -Ilib -j16 -r t/`: PASS, 160 files and 1,842 tests.
- `podchecker`: clean for every touched module.
- `audit-methods-not-functions`: clean.
- `find-long-subs`: clean for every touched module.
- `git diff --check`: clean.
- `perlcritic` could not be run because neither the executable nor
  `Perl::Critic` module is installed in this environment.

## Structural note

`DBIx::QuickORM.pm` and `Handle.pm` were already over the repository's
1,000-code-line review tripwire on master. This branch does not introduce that
condition and does not split those broad pre-existing modules. It does split
all touched methods reported above the 75-line method limit, and keeps
`Connection.pm` below 1,000 code lines.
