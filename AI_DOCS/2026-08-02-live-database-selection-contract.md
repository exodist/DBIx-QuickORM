# Live database selection contract

## Trigger

The PostgreSQL and MySQL-family introspection fix changed catalog predicates
to ask each live handle for its selected database. Review identified two
remaining lifecycle failures: a configured name could disagree with that
selection, and MySQL could have no database selected at all. Either case could
make canonical metadata diverge from the unqualified DML sent through the
same handle or silently produce an empty catalog.

The owner ruled that database-level `db_name` is the asserted real target,
while a separately configured name is only an alias. The public Quick
interface and every handle-acquisition path therefore needed one shared
contract.

## Decisions

- DSL definitions keep `db ALIAS => sub { db_name REAL; ... }`.
- Quick accepts `db_name => REAL` and an exact `db_name => [REAL, ALIAS]`
  pair. Both entries must be defined non-reference nonempty strings, and the
  values are copied out of caller-owned storage.
- A usable name inferred from a Quick DSN or probe handle is an assertion. The
  legacy `quickorm` fallback remains synthetic when no usable physical name is
  available, so it is never passed to MySQL `USE`.
- PostgreSQL verifies `current_database()` exactly and rejects a mismatch.
- The MySQL family verifies `DATABASE()`. A NULL selection requires an
  asserted real name; the dialect quotes that name as an identifier, executes
  `USE`, and verifies `DATABASE()` again. A mismatch or failed selection
  croaks. Comparison remains exact, and the configured name must use the
  spelling returned by `DATABASE()` because the server may normalize case.
- Verification runs after a dialect is built or cloned but before application
  connect hooks and introspection. This covers primary construction,
  reconnect, managed aside/fork handles, and public `Connection->aside_dbh`.
- Public `aside_dbh` remains caller-owned and hook-free, but it is still a
  Connection entry point and must return a correctly selected handle. A
  failed assertion disconnects the unusable handle before propagating.
- `DB->new_dbh` remains the raw constructor. It applies DBI attributes but no
  lifecycle hooks or database assertion because it owns no Connection or
  dialect lifecycle and cannot interpret a synthetic Quick identity.
- PostgreSQL and MySQL-family catalog predicates continue to use
  `current_database()` and `DATABASE()` after verification.
- Connection assertion is unconditional, including behind proxies or poolers;
  there is no supported opt-out. `_db_name_asserted` is reserved internal
  Quick provenance, not a public bypass.

## Alternatives rejected

Allowing a configured mismatch and treating the live selection as the winner
would make `db_name` unreliable as a real target and conceal configuration
errors. Falling back to cross-database catalog predicates would be worse:
generated DML uses unqualified table names and therefore always writes through
the live selection, so metadata from another database could describe the wrong
tables.

Running selection inside `DB->new_dbh` was also rejected. That method is a raw
handle factory used for dialect detection and direct caller escapes. Moving
Connection policy there would either turn the synthetic Quick fallback into a
physical target or require DB to duplicate dialect-specific lifecycle logic.

Probing MySQL's `lower_case_table_names` or adding an insensitive comparison
mode was rejected. Exact comparison keeps one predictable assertion contract;
diagnostics direct callers to use the spelling reported by `DATABASE()`.

An opt-out for proxied or pooled sessions was rejected. A Connection must not
silently introspect or write through a session whose reported database differs
from its asserted physical target; routing must be corrected at the proxy,
pooler, or configuration boundary.

## Compatibility and defense in depth

Generated-DSN configurations derive the physical target from `db_name`, so
they cannot create an A/B mismatch. An explicit DSN or custom `connect`
callback can reach database A while `db_name` asserts B. Before this work,
that mismatch either produced an empty catalog and failed schema merge when B
was absent or invisible, or could appear to work while introspection described
visible database B and unqualified DML wrote to A. Both unsafe explicit-target
mismatches now croak intentionally before hooks or introspection.

Once Connection assertion succeeds, configured-name and live-handle catalog
predicates are equivalent for Connection-owned handles. The separate catalog
commit remains defense in depth for the documented direct-Dialect construction
path, where no Connection assertion runs: introspection follows the actual
handle even there.

## Architectural result

Database identity now has two explicit layers: the DB definition's `name` is
its alias, and `db_name` is its asserted real target. Connection lifecycle owns
verification. Once it succeeds, both introspection and unqualified DML follow
the same selected database, preserving the database-canonical model across
primary and secondary handles.
