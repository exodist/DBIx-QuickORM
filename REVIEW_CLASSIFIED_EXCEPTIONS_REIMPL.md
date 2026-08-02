# Classified exceptions reimplementation review guide

Date: 2026-07-20

## Scope and base

Branch: `classified-exceptions-reimpl`

Base branch: `txn-row-scope-rewrite`

Base commit: `67de638bb12ea2565d9ed0ba05c62e49a9706f3a`

This branch reimplements portable database exceptions and category-gated retry
on the connection-owned RowScope transaction controller. It does not redesign
RowScope, add backoff or logging policy, or classify arbitrary calls made
directly through the raw public DBI handle.

## Commit map

1. `ec3c6bf8` — native exception, database exception, and aggregate values.
2. `17bf2628` — SQLSTATE and driver-code classification in the dialect layer.
3. `044fed58` — synchronous runtime boundaries and the explicit `dbh_call` API.
4. `46fab52f` — async, aside, and versioned fork error propagation.
5. `763e45b6` — managed boundary classification, exact propagation, and
   provenance-based aggregation.
6. `8e070c08` — category policy, transaction provenance, recovery, and final
   retry enrichment.
7. The final commit documents the complete public and architectural contract.

Each behavior commit contains its own `Changes` entry and focused tests. The
commits are intended to be reviewed in order because the retry policy depends
on the value, boundary, and transaction-propagation layers beneath it.

## Core invariants to review

- Database category and transaction outcome remain separate facts.
- DBI metadata is captured before any cleanup, callback, ping, or other DBI
  call can overwrite it.
- Only plain errors caught directly around a database call are promoted;
  reference errors and non-database failures retain exact identity.
- Bind values are never stored or sent through the fork protocol.
- One transaction failure propagates exactly. Multiple independent failures
  preserve every exact value and choose a primary from phase/operation tags.
- `auto_retry_txn` proves a clean, complete rollback before consulting category
  policy, and consults the original `txn->exception`.
- `retry_if` may replace category policy but cannot bypass transaction
  provenance or the open-transaction prohibition.
- Recovery begins only after retry approval and preserves both errors if it
  fails.
- Native retry enrichment mutates only retry count and append-only context,
  after the final policy decision.
- `dbh_call` is one exact DBI call, retains transaction guards, rejects
  lifecycle control, conservatively marks work, and does not perform cache
  invalidation.

## High-risk review paths

The smallest useful review funnels are:

- `Dialect::_dbi_call` and `Dialect::classify_db_error` for capture timing,
  context preservation, classifier-failure fallback, and metadata ownership;
- `Handle::_execute` and `_fetch_dbi` for keeping deflation and inflation
  outside the DBI boundary;
- `STH::Async::result`/`cancel`, `STH::Aside`, and `STH::Fork` for delayed
  errors, cleanup, and native-only structured transport;
- `Connection::_txn_dialect_call` and `_txn_resolve_boundary` for managed
  control operations and recovery aggregation;
- `Connection::Transaction::_build_finalizer` and its tagged-error helpers for
  chronological exact values, primary selection, and one-error identity;
- `Connection::auto_retry`, `auto_retry_txn`, and their private policy/recovery
  helpers for the provenance-first ordering.

Pay particular attention to DuckDB joined transactions: `dbh_call` marks even
local-looking DBI methods as work, so a later child failure can doom the root.
This is intentional conservatism for arbitrary vendor methods.

## Review findings resolved

- MySQL-family classification now tries the exact dialect name and then its
  leading family name. Tests exercise the shipped Community, MariaDB, and
  Percona dialect subclasses instead of only the literal `MySQL` name.
- Native exceptions are true even when their message is empty or `0`, and
  aggregate stringification retains a parsed source location.
- Blank statement-handle error metadata no longer masks non-blank metadata on
  the database handle.
- Deferred result and cancellation failures now finalize the async object,
  release its connection slot, retain the exact failure, and rethrow it from
  later `result` or `ready` calls without polling the driver again.
- The unused dialect message-classification wrapper, a dead transaction
  fallback, and an inconsistent handle context guard were removed or tightened.

Three reported details are intentional. `last_insert_id` and `rows` are
classified as fetch operations because both read result state. Reference-valued
errors abandoned during destruction retain exact identity instead of receiving
a textual destruction annotation. The fork decoder's second unknown-error
guard covers the structured-record path after the generic-frame guard.

## Focused tests

- `t/unit/Exception_values.t` — constructors, predicates, exact values, and
  aggregates.
- `t/unit/Util/DBError_classification.t` — generic and flavor classification plus
  immediate metadata capture.
- `t/integration/ExceptionRuntimeBoundaries.t` — sync prepare/execute/fetch and `dbh_call`.
- `t/integration/ExceptionDeferredQueries.t` — async, aside, fork records, malformed frames,
  and generic child failures.
- `t/integration/ExceptionTransactions.t` — begin/savepoint/commit/rollback,
  pre-facade cleanup, callbacks, identity, and aggregate primary selection.
- `t/regression/exceptions_retry.t` — defaults, overrides, provenance, recovery,
  exhaustion, enrichment, and alias visibility.

Suggested commands:

```sh
prove --timer -Ilib -v t/unit/Exception_values.t t/unit/Util/DBError_classification.t t/integration/ExceptionRuntimeBoundaries.t t/integration/ExceptionDeferredQueries.t t/integration/ExceptionTransactions.t t/regression/exceptions_retry.t
prove --timer -Ilib -j16 -r t/
QORM_PARANOID=1 prove --timer -Ilib -j16 -r t/
```

## Verification status

The normal and `QORM_PARANOID=1` full suites pass, each with 166 files and 1,874
tests. The normal suite also passed after every behavior commit. MySQL-family
ephemeral instances emit pre-existing `mysql.event` setup noise in this
environment while their tests still pass.

Perltidy, podchecker, the named-method audit, the long-subroutine audit, and
diff whitespace checks pass across every touched file. Perlcritic is not
installed in this environment, so that optional scanner could not run.

The module-size tripwire needs human review. `Connection.pm` was exactly 1,000
code lines at the base and is now 1,282; the classified DBI boundary,
transaction-control classification, and retry policy account for the increase.
`Handle.pm` was already over the limit at 2,265 and is now 2,347. No silent
module split was made because the style guide reserves the seam decision for a
human reviewer.
