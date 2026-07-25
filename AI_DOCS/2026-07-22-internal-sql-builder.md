# Maintained Internal SQL builder

## Trigger

SQLAbstractPlus depended on SQL::Abstract as QuickORM's default language and
renderer. SQL::Abstract remains useful and compatible, but it is no longer a
good sole foundation for features QuickORM must maintain, extend across
dialects, and optimize. The producer-boundary work also made it possible to
add a complete in-tree engine without defining one universal language for
custom producers.

## Decisions

### Preserve a precise upstream core contract

Internal derives from SQL::Abstract 2.000001 and its ExtraClauses plugin. The
source archive, checksum, mechanical namespace changes, original license, and
imported files are retained with the distribution. Upstream tests were copied
before cleanup and augmented with differential cases for SQL, bind order,
exceptions, constructor options, and input immutability.

The derived Engine and ExtraClauses modules retain compact, section-level POD
instead of documenting every copied private method individually. This keeps
the upstream relationship reviewable; the public Internal facade and SQL
builder manual carry the supported user contract.

The promise is documented SQL::Abstract core compatibility, not compatibility
with its entire extension ecosystem. External plugin loading, lazy statement
parts, DBIx::Class-private helpers, SQL::Abstract 1.x subclass-hook rewiring,
and undocumented object layout are excluded. ExtraClauses behavior is absorbed
into the engine so its statement structures remain available without a public
plugin registry.

### Keep the public facade separate from the derived engine

`DBIx::QuickORM::SQLBuilder::Internal::Engine` retains the recognizable
upstream rendering core and provenance. `DBIx::QuickORM::SQLBuilder::Internal`
is the supported facade and composes the connection dialect, mandatory
criteria, structural sources, derived sources, count, upsert, literal-write,
and JSON contracts. The split makes upstream comparison straightforward while
keeping QuickORM-specific behavior locally owned.

The common SQL::Abstract-to-QuickORM adapter became a role shared by Internal,
SQLAbstract, and SQLAbstractPlus. SQLAbstract remains deliberately native and
narrow; SQLAbstractPlus retains the already-defined QuickORM extension
language. Internal owns both its core and extensions, so it can evolve without
pretending those additions are native SQL::Abstract behavior.

Direct facade and adapter calls preserve SQL::Abstract's flat-bind default,
including the engine's native LIMIT and OFFSET structures. The shared
integration role invokes the engine through a narrow shim that temporarily
requests columns-shaped binds for `qorm_*` envelopes. Internal supplies the
role's native-select hook for DISTINCT; the shared QuickORM integration appends
placeholder LIMIT and OFFSET clauses after normalizing engine binds.

### Bind builders to connection dialects

Builder instances are query-stateless but connection-owned. Class
configuration is resolved from short, prefixed, or leading-plus names and
cached once per connection. A supplied instance may be adopted only when it is
unbound or already has the connection's exact dialect; cross-connection reuse
is rejected. Reconnect rebinds every owned builder, including instances held by
long-lived Handles.

Ownership is represented by an opaque token retained by both connection and
builder. It does not retain the connection and cannot be confused with a later
object whose memory address was recycled.

An attribute was chosen over repeated dialect parameters because most builder
methods do not need dialect context, while the ones that do must not receive a
contradictory value. A process-global cache was rejected because dialect and
connection ownership would become ambiguous.

### Add unambiguous literals and semantic JSON

Structured literal-write expressions are immutable blessed values owned by
the builder that created them. Their plain nested bind structures are copied
at construction and access boundaries, while opaque values retain identity.
They preserve trusted SQL and independently typed binds without confusing a
hashref expression with ordinary data. The pure SQLAbstract builder
deliberately does not adopt the extension.

Internal adds canonical JSON binds plus structured extraction, text
extraction, and path-existence nodes. Object keys and array indexes remain
distinct in the structured path, including digit-only object keys. Dialects
render each operation or reject it before producing SQL. Containment is
enabled only where cross-dialect fixtures establish usable native semantics.
Mutation and construction beyond that portable set remain expressible through
structured literal SQL. Mojo values and APIs are not part of the contract.

### Keep prior-art syntax only when it composes safely

SQL::Abstract::Pg, SQL::Abstract::mysql, SQL::Abstract::More, and
SQL::Abstract::Complete were inspected for established capabilities and edge
cases. Syntax that would reinterpret valid SQL::Abstract 2 structures was not
adopted. Internal accepts a structural conflict clause as part of its
full-statement language and renders it through the maintained engine.
Producer-neutral builders retain the smaller mechanical upsert role because a
shared role cannot assume an opaque producer language. Selected
full-statement behavior is likewise represented structurally, without regex
surgery over rendered SQL. Dedicated More and Complete wrapper builders were
deferred because they did not justify another public compatibility surface.

Maximum-IN splitting, tuple/multi-column IN, and page-number pagination from
SQL::Abstract::More were also omitted: none can be accepted silently without a
new public capability contract, and current QuickORM operations do not require
them.

The complete upstream condition-language reference is deliberately not copied
into shipped POD. The SQL-builder manual documents the QuickORM-facing grammar
and boundaries; direct Internal users can use the maintained compatibility
promise together with SQL::Abstract's language documentation.

### Make the default change independently reversible

Internal becomes the connection default only after the imported,
differential, conformance, dialect, JSON, and full QuickORM suites pass. The
default switch is an isolated commit; SQLAbstract, SQLAbstractPlus, and
LiteralSQL remain explicitly selectable. Reverting the default therefore does
not require removing the engine.

## Consequences

QuickORM gains a maintained default renderer whose feature set can grow with
the ORM while retaining familiar SQL::Abstract core input. The in-tree scope
also permits focused simplification and future optional XS acceleration after
profiling, without making XS necessary for correctness.

The compatibility promise is narrower than arbitrary SQL::Abstract
subclassing. Applications depending on an upstream object or plugin must
select SQLAbstract or SQLAbstractPlus explicitly. Custom producers remain free
to define unrelated languages and may adopt only the reusable QuickORM roles
whose semantics they support.

Projection, subquery, and correlation work must be reconciled with Internal as
the primary complete producer. Internal may lower those features through its
absorbed statement structures, but those structures do not become a universal
Handle-side AST.
