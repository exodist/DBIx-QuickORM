# Restricted and incremental connection schemas

## Trigger

The foundational architecture work needed a way for focused tools and tests
to avoid eagerly constructing every database relation, while still supporting
applications that create temporary tables or views after connecting. The
design also needed to preserve the database-canonical model: omitted metadata
could not become invented metadata, and an old Row or Handle could not silently
attach to a newly constructed source with the same name.

## Decisions

- `only_tables` restricts initial introspection across the DSL, `quick()`, and
  per-connect configuration. `no_tables` is the explicit empty DSL spelling.
- Exact and pattern selection share one physical/ORM spelling map. Patterns
  are snapshot-bounded and may match nothing; exact post-snapshot names are
  live-probed.
- Each physical relation has exactly one ORM Table declaration. Schema
  construction and later table addition reject duplicate `db_name` ownership,
  so an exact selector may use either the unique ORM name or physical name
  without ambiguity.
- A declaration's Schema hash key is its authoritative ORM name independently
  of the Table object's `name` attribute. Restricted construction, unload, and
  later exact loading preserve that key.
- Restricted schemas retain only catalog relation facts, deferred
  declarations, persistent direct-link definitions, and pending endpoints.
  They do not cache unloaded column metadata.
- `load_tables` is explicit and non-recursive. `autoload_links` reuses it only
  at the direct-link resolution chokepoint, for one catalog-known target, with
  an opt-out.
- Link definitions are retained independently of resolved Link objects.
  Schema mutation rebuilds links and mirrors from those definitions, and
  generated Row accessors resolve the current Link by its full two-sided
  relationship signature rather than closing over a stale instance. Distinct
  foreign keys are not collapsed merely because their local columns match.
- Unload retires the exact old Table object and purges its native Row
  identities from every live scope. This is structural, not a transaction
  effect that rollback can discard. A complete retirement batch is validated
  against a candidate Schema before any live Table is removed or retired.
- Growth is additive. Metadata for an already loaded relation is never
  replaced in place. Schema changes normally require matching Perl-code
  changes and a process restart; temporary relations use distinct names.
- Managed transactions allow only exact additive loading. Explicit additions
  always retire at outer completion; traversal additions survive commit but
  retire on rollback. The first policy wins. Rollback also discards
  post-snapshot discovery and source-owned link facts learned only inside the
  failed boundary. Successful completion retains database-learned
  relationships as deferred facts. Post-boundary bookkeeping failures report
  the already confirmed database outcome.
- Reconnect preserves initial permanent metadata but removes temporary and
  post-snapshot sources conservatively. Application declarations survive as
  deferred facts, and make the Schema restricted only when a surviving
  relationship needs the missing endpoint. Reconnect establishment, schema
  cleanup, and SQL-builder rebinding are one guarded transition; a failure
  removes the replacement handle and quarantines the Connection for explicit
  retry.

## Alternatives rejected

- Rebuilding a second complete Schema for every incremental load would repeat
  introspection and make object identity replacement implicit.
- Automatically loading a relationship closure would make a single traversal
  perform unbounded and surprising catalog work.
- Treating unload as ordinary scoped Row invalidation would let a
  rollback resurrect stale identity state after the source object had already
  been removed.
- Automatically reloading all metadata after DDL would be unsafe in Perl
  processes whose application modules and generated namespaces generally
  require a process restart. Migration code instead starts a fresh application
  lifecycle after DDL; distinctly named temporary relations are the important
  in-process exception.

## Architecture introduced

Dialect subclasses expose relation catalogs and subset construction. A
connection-local Schema retains canonical link definitions and can rebuild
resolved links after a source set changes. Connection owns public
load/load-all/unload operations, transaction source ownership, source
retirement, and reconnect cleanup. Retirement preflights the entire metadata
batch while publishing against the original live Table identities.
IdentityMap and RowScope expose a non-scoped source purge used only by
structural metadata retirement.
