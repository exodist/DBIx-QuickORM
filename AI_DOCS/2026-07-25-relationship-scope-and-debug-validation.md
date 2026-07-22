# Relationship scope and observational producer validation

Date: 2026-07-25

## Trigger

The SQL-producer boundary made QuickORM-owned equality criteria impossible for
an INSERT to ignore. That correctly stopped `follow()->insert()` from silently
creating an unlinked row, but it also rejected a useful operation for which
QuickORM already had sufficient relationship information. The same review
found that execution-envelope validation, defensive copying, and a fieldhash
validation cache imposed repeated work on every query while proving only a
trusted producer extension contract.

## Relationship decision

`Row->follow($link)` now attaches private relationship provenance to its
Handle. The scope strongly retains the source Row and resolved Link and
freezes:

- the ordered local/target column pairs;
- ordinary values used by relationship reads; and
- raw stored values used by a possible relationship insert.

Read and write snapshots are distinct. Reads retain the relationship as it
existed at `follow()` time. Insert is permitted only when the Row was stored
with no pending link values at that time and its current confirmed RowState
still agrees with the frozen raw snapshot. The comparison uses RowState's
canonical field comparison and performs no database refresh. A later pending
value or conflicting observation rejects; discard or rollback may restore
insertability when the scope was originally safe and the confirmed value
again agrees.

The target link fields are merged before Perl defaults. Caller-supplied or
database-generated target link fields reject. Unrelated mandatory criteria and
ordinary WHERE state also reject at the Handle boundary. Relationship upsert
remains unsupported because its conflict semantics are ambiguous.

`insert_related` delegates to `follow($link)->insert($data)` and no longer
modifies the caller's hash. `by_id` and `by_ids` explicitly clear relationship
scope. Moving the scope to another connection or unrelated source rejects; a
compatible unstored target Row may retain it.

Alternatives rejected:

- Continuing to reject every relationship insert was safe but unnecessarily
  discarded unambiguous information already held by `follow`.
- Delegating Handle insertion back to the old `insert_related` implementation
  would lose builder and Handle configuration.
- Inferring a relationship from ordinary Criteria would make unrelated
  constraints writable and could not distinguish multiple links.
- Rereading the Link at insert time would let later mutation retarget an
  immutable Handle.

## Debug and envelope decision

ORM and Connection now expose a boolean `debug` setting. An explicit value
always wins. When omitted, ORM construction resolves it once as:

```text
AUTHOR_TESTING && TEST_ACTIVE && !AUTOMATED_TESTING
```

Connection reconnect preserves its value. ORM reconnect rebuilds from the
ORM's frozen value. `ORM->connect(debug => ...)` creates an independent,
unmanaged Connection with a per-connection override. Builder prototypes have
debug binding state removed before copying; Connection adoption and rebind
install the owning value.

Debug is observational. For valid work it may add scrutiny and diagnostics,
but it does not select another implementation, repeat producer or database
operations, mutate or copy inspected data, populate caches or lazy state,
retain references, enable Internal-engine tracing, or imply timing output.
Experimental fast/stock constructor equivalence remains test-only and must not
be selected by this flag.

SQL producers now contractually return a fresh envelope hash, bind array, and
bind-spec hashes for every invocation. Normal execution consumes those exact
containers. Debug invokes a fully-qualified, non-overridable central
validator, which returns the exact reference and rejects malformed or magical
containers without annotating or retaining them. The public
`qorm_validate_envelope` method remains a producer-test and conformance-tool
convenience. `sent_value` is reserved for executor bookkeeping and detects the
common reused-bind-container error in debug.

Alternatives rejected:

- Always-on validation and copying used a fieldhash ownership cache and still
  could not guarantee semantically correct SQL.
- Dispatching validation through the producer allowed an override to weaken
  the execution boundary.
- Folding experimental paranoid/timing behavior into debug would change the
  production path or add side effects, violating the observational contract.
