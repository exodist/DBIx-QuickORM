# Transaction and RowScope rewrite

## Trigger

The former transaction model split authority between transaction objects,
per-row frame stacks, and a replaceable RowManager. It was difficult to state
which object owned a row observation, especially when a row or iterator crossed
a transaction boundary. Earlier experimental fixes added coordination without
removing that ambiguity.

This rewrite makes the connection's transaction/savepoint stack the single
owner of mutable row state. Backward compatibility with the experimental
RowManager and RowData APIs was intentionally not preserved.

## Decisions

### Stable identities with scoped state

A managed Row facade now references a canonical RowIdentity cell identified by
connection epoch, source, and lineage. A RowScope owns the RowState for that
cell at one base, root, savepoint, or joined boundary. Any number of public
facades, including different subclasses, may share it. Existing Row references
work naturally inside a transaction; no `for_txn` conversion exists.

The first ordinary use of an existing lineage in a root transaction queries the
database. Savepoint and joined children copy the nearest safe ancestor state.
Successful children replace the parent's corresponding state exactly after
database success; rollback and unknown outcomes discard the child.

Stored inflated values use a sparse field cache. Observations evict only
affected fields; there is no row-state generation counter.

The main alternative was one Row identity/state instance per scope. That made
transaction ownership visually explicit, but made common operations such as
carrying a row into a transaction or performing CAS surprising and required
conversion APIs. A stable identity cell keeps the public model simple while
RowScope keeps mutable observations isolated.

### Primary-key-less results

A result without a complete primary key is an immutable detached snapshot. It
owns its data directly because the connection cannot locate or deduplicate it
reliably. It may be read and cloned for insertion, but cannot be refreshed or
mutated as a stored row.

### Identity and caching

The replaceable RowManager hierarchy was removed. One concrete, weak identity
map lives in RowScope. Its binary-safe keys include the connection epoch, source
identity, and every length-prefixed primary-key value. It distinguishes dead
weak entries from transaction tombstones and preflights identity changes so
rekeys and swaps apply atomically.

Identity reuse and query skipping are separate policies:

- `dedup => 1, cache => 1` is the default;
- `dedup => 1, cache => 0` reuses identity/state but always queries;
- `dedup => 0, cache => 0` returns independent identity/state cells;
- caching without deduplication is rejected.

Defining a replaceable RowScope role was deferred. There is no known alternate
implementation contract yet, and publishing one now would freeze the wrong
extension points. Per-table Row subclasses remain supported for domain methods.

### Transaction controller

The dialect reports whether nested transactions use a savepoint, a joined
logical child that dooms its parent after work, or are unsupported. DuckDB uses
the joined fallback. Joined child failure before database work is recoverable;
failure after work makes the root rollback-only.

Boundary completion validates and preflights state before requesting commit,
but applies the merge only after the database confirms success. An unknown
outcome never merges. Unknown nested outcomes doom the root; an unknown root
quarantines the connection epoch.

Manual transactions close strictly last-in, first-out. Destructor cleanup
attempts rollback and warns. ORM multi-statement maintenance always uses a full
managed internal boundary instead of a per-handle opt-out switch.

### Callbacks and retry

Local `on_success`, `on_failure`, and `on_completion` callbacks run after their
own boundary resolves. Durable `after_commit`, `after_rollback`, and
`after_completion` callbacks promote only through successful children and run
at the root outcome. Relative parent/root callback parameters were removed.

`auto_retry_txn` normally retries only an action-body failure whose boundary is
confirmed rolled back without another boundary or callback error. It also
admits a classified transaction-start failure when no transaction facade
exists and a follow-up alignment probe confirms that the database transaction
never began. Commit, rollback, callback, and unknown-outcome failures are not
replayed.

### Statements and external control

Every statement and iterator records a weak birth scope and epoch. Results
materialize there even if another scope is current when they are consumed.
Aside and forked queries are base-born and may coexist with transactions;
primary-connection async work still blocks transaction start and close. A
rollback-only root blocks all result consumption, including base-born streams,
until the root is rolled back. This keeps poisoned-transaction handling
fail-fast and avoids a split where fetching succeeds but a managed Row still
cannot resolve transaction-scoped state.

Raw DBI transaction control is unsupported. Alignment is checked at managed
boundary, database-operation, and result-materialization points. Raw writes
remain an escape hatch and require explicit row, identity, source, or global
invalidation.

## Module changes

- `DBIx::QuickORM::RowState` is flat and scope-owned.
- `DBIx::QuickORM::IdentityMap` owns collision-safe weak RowIdentity entries.
- `DBIx::QuickORM::RowScope` owns state, identity effects, invalidation, and
  commit preflight/merge.
- `DBIx::QuickORM::Connection::Rows` constructs stable/detached Rows and routes
  database observations.
- `DBIx::QuickORM::Connection::Transaction` classifies and finalizes boundaries
  and owns local/durable callback queues.
- `DBIx::QuickORM::RowManager`, `DBIx::QuickORM::RowManager::Cached`, and
  `DBIx::QuickORM::Connection::RowData` were removed.

The authoritative behavioral contract is recorded in the connection-owned
RowScope addendum at the end of `ARCHITECTURE.md`.
