# Foundational extension architecture

## Trigger and scope

The remaining experimental reimplementations need a stable foundation before
their feature-specific work begins. Review of the experiment worktrees found
several generally useful architectural pieces mixed with experimental APIs and
compatibility behavior. This work extracted only the pieces that belong in the
core:

- raw values under the normal Type namespace;
- explicit generated-SELECT Projection metadata;
- separate query-source and Row-materialization-source identities;
- Mixin-composed runtime subclasses and canonical Row identity cells;
- ordered connection lifecycle and query hooks; and
- restricted, incrementally managed connection schemas.

The work intentionally did not copy an experimental branch wholesale. Each
piece was reconciled with the current SQL-producer boundary, RowScope identity
model, native error model, and database-canonical schema contract.

## Selected architecture

### Type, projection, and Row-source boundaries

`DBIx::QuickORM::Type::Raw` is the normal raw-value Type. Type resolution may
use any application namespace; a package name is not behavioral metadata. A
Type instead declares whether it is valid as a Row column type.

Generated SELECT result shape is represented explicitly by an immutable
Projection. The Projection records stable output names and known source/type
facts without pretending that caller expressions form a producer-neutral SQL
AST. Opaque producer output remains honestly incomplete.

Query sources and Row materialization sources are separate. The query source
owns SQL, writeability, Projection, and diagnostics. `row_source` owns Row
class construction, field types, identity, and cache placement. A distinct
Row source is accepted only when a complete compatible Projection proves the
mapping.

### Runtime Mixins and generated subclasses

Runtime plugins provide conventional per-kind Mixin packages rather than
Role::Tiny roles or plugin instances:

```
My::Audit::Connection
My::Audit::Handle
My::Audit::Row
My::Audit::Iterator
My::Audit::JoinRow
```

`DBIx::QuickORM::PluginMixin` deliberately exposes only attribute,
`inject`, `override`, and lifecycle declarations. The process-global plugin
factory composes the applicable Mixins into a generated subclass rooted at
the application's configured native base. The result is a real Connection,
Handle, Row, Iterator, or JoinRow subclass; there is no generic delegate
wrapper, plugin-local state hash, `AUTOLOAD`, or `unwrap` boundary.

Mixin attributes become ordinary Object::HashBase storage on the generated
class. `inject` applies only when the target method was absent at that point
in ordered composition. `override` applies only when it was present and
receives the previous implementation as its first argument. A leading
composition hash installs deliberate methods before Mixins and resolves
special integrations explicitly.

The factory caches classes from their base, kind, ordered normalized plugin
prefixes, resolved Mixins, and composition identity. It also records immutable
metadata for inspection and Mixin-aware `DOES`. Generated classes are
published only after their complete construction. Schema autofill rejects a
new application-base accessor that would be masked by an already published
generated descendant. Cache entries and namespaces live for the process
lifetime. Reused coderefs reuse the same composition, while each fresh
anonymous closure deliberately creates a distinct generated class.

Additive table loading plans and validates the complete autorow batch against
a candidate Schema before changing the live Schema or installing package
methods.

Lifecycle callbacks have separate purposes:

- `init` runs after a freshly constructed object is fully usable;
- `recompose` runs after instance `P()` changes a Handle or Row class; and
- `reinit` runs after an immutable Handle successor has copied and reset its
  ordinary object state.

Callback return values are ignored. Common behavior is shared explicitly by
the Mixin author rather than making construction pretend to be recomposition.

Build-time DSL plugin objects remain independent. Their `munge` methods modify
build frames and may contribute lifecycle/query configuration, but they do not
implicitly activate runtime Mixins. Runtime `P()` does not construct a plugin
instance, invoke `munge`, or replay connection lifecycle.

### Object-class selection

Application base classes are configured independently for Connection, Handle,
Iterator, and each table's Row. A Mixin composition base must subclass the
corresponding native QuickORM class. An Iterator class satisfying
`Role::Iterator` may be selected exactly without subclassing when no Mixins
need to be applied.

`P()` is a class operation for all five runtime kinds. Instance `P()` is also
supported for immutable Handles and Row facades. A Handle recomposition clones
its Object::HashBase state and runs `recompose`; a Row recomposition creates a
new facade over the same canonical identity cell. Connection, Iterator, and
JoinRow instances must select their composed class before construction.

A Handle selects its exact result classes with `rows_as` and `iterators_as`.
These choices are immutable Handle state and travel through normal
immucessors. They do not infer cross-kind plugin propagation: a Handle Mixin
does not activate a Row Mixin, and a Row Mixin does not apply to JoinRow
unless the same plugin explicitly provides `JoinRow`.

Methods supplied by Mixins remain subject to the native class contract. Core
dispatch uses the actual configured subclass, so overrides participate in
ordinary Perl polymorphism. QuickORM does not inspect or transform arbitrary
return values. Contract-breaking compatibility methods use new names instead
of replacing native behavior.

### Canonical Row identity cells and public facades

Deduplication and transaction scope no longer make one public Row object
canonical. They retain one internal `DBIx::QuickORM::RowIdentity` cell per
live database identity in a connection epoch. Any number of public Row
facades, including different generated subclasses, may reference that cell.

The cell owns the connection/source/lineage coordinates and an opaque
comparison token. RowScope owns the mutable RowState. Facade-local Mixin
attributes stay on the facade and never enter either shared structure.
`$row->row_identity` returns the opaque token, so two facades can compare
their underlying database identity without relying on facade reference
equality.

Row-bound statements retain the exact identity cell and raw primary-key tuple
used to build their SQL criteria. Deferred materialization uses that immutable
snapshot and rejects an identity that became invalid or rekeyed after launch,
rather than combining an old query result with later mutable Row state.

Detached snapshots also use an identity cell, but the cell owns their
immutable RowState rather than a managed lineage. Recomposition and cloning
preserve the correct cell or deliberately create a fresh detached identity
according to the Row operation's existing semantics.

This separation resolves the reason wrappers were originally considered:
two Handles may request different Row subclasses for the same database row
without duplicating the database observation or mutating a cached object's
class.

### Hook and DBH lifecycle boundaries

Database and ORM definitions contribute ordered connect, disconnect, and query
hooks. These observe native database activity, not Mixin dispatch. Native
driver-async and aside successes release their owned execution resource before
delivering a terminal query event; fork children return transport-safe data
through the existing result pipe and the parent invokes callbacks.
Queries issued recursively by an `on_query` callback on the same Connection
do not produce another query event. Hook-failure warnings are protected from
fatal warning handlers so diagnostics cannot replace query outcomes, stop
later hooks, or interrupt owned-handle cleanup.

Public `aside_dbh` is intentionally different from ORM-owned aside and fork
execution. It is a convenience for obtaining an independent raw DBI handle:
the caller owns it, no connect/disconnect/query hooks fire, and it is not
registered with the Connection. Private ORM aside and fork paths remain owned
and retain their lifecycle hooks and parent-side query observation.

Configured Connection Mixin initialization occurs only after the primary
handle and core state are usable. If it fails, QuickORM runs the owned
disconnect lifecycle and closes that handle before propagating the original
initialization error. Generated Iterator classes similarly own the stable
`from_generator` lifecycle seam, so an application constructor override still
runs Mixin `init` exactly once.

### Schema lifecycle boundaries

Autofill may restrict its initial table set while retaining a catalog,
deferred declarations, and unresolved direct-link facts. Connection methods
then load or unload metadata explicitly. Exact loading may discover
new permanent or session-local tables/views; patterns remain bounded to the
initial catalog. Direct relationship traversal may opt into one bounded,
catalog-known target load.

Exact schema growth retains declaration identity through physical
introspection. Each physical relation has one ORM Table declaration, enforced
during Schema construction and later table addition; exact loading accepts
either that declaration's ORM name or its unique physical name.

Schema lifecycle is connection-local. Unloaded sources are retired
permanently, and existing Rows/Handles do not migrate to a later Table object
with the same name. Growth is additive: loaded metadata is not replaced
in-process. Transaction-local additions and reconnect cleanup follow explicit
policies so temporary and failed-transaction facts do not leak into long-lived
metadata. Retirement batches preflight link rebuilding and autorow growth
before changing live Table identities. Committed relationship facts and
application declarations may remain as known deferred endpoints; rollback-only
and former-session discoveries do not. In-place reconnect treats replacement
establishment, schema cleanup, and SQL-builder rebinding as one guarded
transition. Managed database operations remain unavailable until it completes,
beginning before old-handle disconnect hooks run, so lifecycle hooks use their
supplied DBH and context. Pure object construction does not access the database
and need not participate in the guard. Any failure, including a
false-overloaded exception object, quarantines the Connection until explicit
retry succeeds.

## Alternatives rejected

### Generic runtime wrappers

The first implementation wrapped every public object in one delegate shape,
stored plugin state separately, forwarded type checks and methods, and tried
to preserve wrapper policy across immutable builders and returned objects.
Row caching was the only concrete reason native objects could not always be
reblessed, but the generic solution imposed the same machinery on Handle and
Iterator as well.

Return propagation then required context tracking, classification heuristics,
special `can` coderefs, autowrap declarations, immutable-continuation rules,
and escape semantics. Configured plugins could disappear and reappear
depending on whether an internal path happened to unwrap an object. The
machinery was a house of cards: substantial complexity attempted to infer
application intent while still failing to provide ordinary polymorphism.

The value did not justify the complication. The final design uses real
subclasses wherever objects are not canonical, and moves only canonical Row
identity/state behind public Row facades. Return values are never guessed or
rewritten. A Mixin that overrides a native method must preserve its contract,
and specialized behavior is implemented as an explicit method.

### Role::Tiny for plugin composition

Role::Tiny remains the right tool for genuine behavioral contracts in
QuickORM. Plugin composition has different requirements: ordered override
semantics, different code for absent and present methods, application-base
attributes, and three exact lifecycle phases. Building enough policy around
Role::Tiny obscured both systems.

`PluginMixin` is intentionally smaller. It copies only declared behavior and
uses Role::Tiny for none of its composition semantics. This keeps ordinary
roles honest and makes generated-class behavior explicit.

### Reusing the experimental action dispatcher

The experimental action dispatcher, action priorities, `via()` bypass, and
Connection decomposition solve a different problem: selecting named actions
across extension providers. They were not pulled into the runtime Mixin API.
If later work still needs an action dispatcher, it can be designed as a
separate feature against the stable subclass and hook boundaries.

### Loaded-source metadata replacement

Schema changes generally accompany application code changes, and Perl package
reload is not a reliable general application-lifecycle mechanism. Automatic
or explicit replacement of already loaded metadata would add invalidation
complexity for little value. Additive growth supports the concrete important
cases: delayed loading and dynamically named temporary tables or views.

## Experiment deferrals

This foundation enables later experiments without preselecting their feature
designs:

- projection/subquery work can consume Projection and `row_source`;
- compatibility layers and optional policies can use runtime Mixins;
- tunnel-like or restricted-discovery features can use deferred schema facts
  and explicit loading;
- diagnostics and instrumentation can use debug validation or query hooks; and
- temporary-relation workflows can grow and retire connection-local metadata.

Still deferred are the experimental action-dispatch API, `via()` bypass,
Connection decomposition, relation-prefetch/cache design, arbitrary recursive
return rewriting, and feature-specific compatibility behavior. Those belong in
their own reimplementation discussions. Missing capabilities may be added to
the foundation when a concrete experiment demonstrates the need, rather than
preserving experimental APIs speculatively.
