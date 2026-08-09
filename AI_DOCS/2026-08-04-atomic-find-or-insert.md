# Atomic find-or-insert attempt

## Trigger

The Connection convenience method previously performed `one() // insert()`
without a common transaction. The implementation also lived at the wrong
layer: Handle owns the query state, execution mode, and private internal
transaction helper used by other multi-statement writes.

## Decision

`Handle->find_or_insert($data)` now owns the operation. It rejects async,
aside, forked, and data-only Handles before lookup, then runs the lookup and
possible insert through the mandatory managed internal transaction path. An
existing caller transaction gains the dialect's normal nested managed boundary
(a savepoint where supported, a joined logical child where required, or
rejection before SQL when nesting is unsupported). The Connection method is a
thin configured-Handle proxy. Insert-incompatible source, query, or
relationship state is rejected before lookup so hit and miss paths cannot
disagree about whether the Handle is usable.

The method requires one row-data hashref. It deflates each ordinary value once
before lookup, then uses the frozen database representation as a mandatory
equality outside the selected producer's public query grammar and as the value
for insertion after a miss. This also freezes mutable blessed typed carriers,
which a plain container copy cannot isolate. Literal SQL values, keys naming
database-generated columns, and undefined identity values are rejected before
opening the transaction because their lookup and insert meanings cannot be
made identical. Input keys canonicalize to ORM field names before
relationship/insert-state validation;
supplying ORM and physical spellings for the same field is rejected rather
than left for a producer to collapse.

The method always returns a Row and never silently retries. Its transaction
narrows the find-then-insert race but does not promise cross-session
serialization under every database isolation level. A unique constraint on
the identifying data remains the final authority; when another writer wins,
the losing insert's database error propagates and the internal boundary rolls
back.

## Alternatives rejected

- Keeping the composition on Connection would split Handle state and its
  private transaction mechanism across layers.
- Allowing deferred execution modes would make an unresolved lookup proxy
  indistinguishable from a real hit while the transaction tried to close.
- Returning a hashref on data-only hits and a Row on misses would create a
  path-dependent return contract.
- Reusing public query grammar for the lookup would let operator-shaped values
  mean a condition on a hit but row data on a miss. Restricting all references
  would avoid that ambiguity but unnecessarily exclude typed JSON and other
  exact application values.
- Separate lookup and insert hashes would be more expressive but would discard
  this method's useful same-data contract and add a broader API.
- An internal-transaction opt-out or implicit retry would weaken the settled
  atomicity and error-replay contracts.
