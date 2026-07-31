# Classified database errors and retry provenance

Date: 2026-07-20

## Task and trigger

Database failures previously escaped as driver-specific strings, while
`auto_retry` repeated every exception and transaction retry knew only whether
rollback was safe. An experiment demonstrated portable error classification,
but its exception role, transaction propagation, and retry loop predated the
connection-owned RowScope transaction model.

This work reimplemented classified errors on the new transaction controller.
The goal was a portable catch API without weakening the rule that database
outcomes and RowScope publication must be correct before a transaction can be
replayed.

## Native value model

The public hierarchy has three classes:

- `DBIx::QuickORM::Exception`, a usable common base;
- `DBIx::QuickORM::Exception::DB`, one database-error class for all categories;
- `DBIx::QuickORM::Exception::Aggregate`, a sibling for independent failures.

The database class uses predicates and nine portable category strings rather
than per-category subclasses. Optional constants and one-true-selector
construction support callers that construct values directly. A public
exception role was rejected: there is no current third-party implementation to
support, and publishing an abstract protocol would freeze extension points
before their requirements are known.

The base value separates the original message and trailing Perl location. It
also owns retry count and append-only context. Core failure fields do not
change, but retry exhaustion enriches the same native reference so class,
category, and identity survive. Wrapping every final error was rejected because
it would force callers to unwrap the value they intended to catch. Non-native
errors remain untouched and receive no synthetic retry metadata.

An aggregate retains exact error values in chronological order and identifies
a provenance-selected primary. It is deliberately not a database exception or
transient condition. A one-error operation never creates an aggregate.

## Classification boundaries

Classification happens only immediately around actual database calls. The
dialect snapshots error string, SQLSTATE, and native code before any cleanup or
other DBI operation. References are rethrown unchanged; only plain driver
errors are promoted. This keeps type failures, validation, application
callbacks, and programmer errors out of the database hierarchy even when their
messages resemble driver text.

The generic dialect maps SQLSTATE classes and exact codes. SQLite maps extended
result codes, enabled by default through `sqlite_extended_result_codes`.
MySQL-family dialects add native error-number mappings. PostgreSQL and DuckDB
currently need no empty override because their useful metadata is handled by
the generic and SQLite-derived paths respectively.

Prepare, execute, fetch, async, aside, managed transaction-control, and
rollback-recovery operations use the common boundary. Forked work transports a
versioned JSON record only for native database exceptions; arbitrary child
exceptions remain generic. This avoids guessing from a string after the
original DBI metadata and exception type have been lost.

`Connection->dbh_call` was added as the explicit classified escape hatch for a
single DBI call. A callback wrapper and convenience methods such as `do` were
rejected because they either blur which operation is classified or create an
ever-growing shadow DBI API. The transaction facade delegates to the same
method only while active and innermost. Lifecycle and transaction-control
methods are rejected, all accepted calls conservatively count as transaction
work, and raw writes retain the existing explicit-invalidation requirement.

## Transaction propagation

Transaction finalization now records internal entries containing exact values
plus phase and operation provenance. Public `errors` returns only the exact
chronological values. `exception` retains the original body error.

A sole error is thrown with `die $error`, retaining reference identity.
Independent body, boundary, recovery, or callback failures become an aggregate.
Primary selection uses the internal provenance instead of list position or
message text. Begin failures and pre-facade cleanup faults follow the same rule,
so the contract also covers the narrow paths where no public transaction object
was created.

## Retry policy

Error policy and transaction replay safety are independent gates.
`auto_retry_txn` normally asks the completed transaction whether the
action-body failure ended in a clean, confirmed rollback, then applies policy
to the original `txn->exception`, never the propagated aggregate or annotated
string. A classified transaction-start failure is also eligible when no
transaction facade exists and a follow-up alignment probe confirms that the
database transaction never began; that caught begin exception is the policy
candidate. If the probe fails or finds a transaction, no pre-facade replay is
allowed. A caller-supplied `retry_if` may replace category policy but cannot
override either provenance gate.

The generic helper defaults to deadlock, serialization failure, and lock
timeout. It excludes connection loss because an arbitrary callback may have
performed work before the connection failed. The transaction helper accepts
all native transient categories after provenance approval. Both reject use
inside an existing transaction.

Recovery is delayed until policy approves another attempt. A native
connection-loss value reconnects without first pinging the failed session;
other approved failures use a throw-safe health check. Recovery failure
produces an aggregate so the trigger is not hidden. Final native failures are
enriched only after the last policy decision, and retry warnings identify the
next and maximum attempt.

## Module changes

- `DBIx::QuickORM::Exception`, `Exception::DB`, and `Exception::Aggregate`
  define the value model.
- `DBIx::QuickORM::Util::DBError` normalizes DBI error capture.
- dialects classify captured metadata and provide the shared database-call
  boundary.
- `Handle` and statement-handle implementations classify synchronous,
  deferred, aside, and forked execution surfaces.
- `Connection` and `Connection::Transaction` classify transaction control,
  retain propagation provenance, expose `dbh_call`, and enforce retry policy.
- `DBIx::QuickORM::Manual::Errors` documents the complete user-facing error
  and retry contract.

The authoritative behavioral contract is recorded in the classified database
errors and retry provenance addendum at the end of `ARCHITECTURE.md`.
