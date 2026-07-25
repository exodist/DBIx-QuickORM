# SQL producer and language boundary

## Trigger

Projection and correlated-subquery planning exposed an architectural mismatch.
QuickORM originally treated SQL builders as interchangeable producers whose
input language belonged to each producer, but implementation conveniences had
gradually made SQL::Abstract structures and source-rendered SQL into a de facto
QuickORM-wide language. Adding more features on that foundation would have
required every producer to parse QuickORM's chosen structures.

This change restores the intended boundary before projection work continues.
It also adds two deliberately different public producers so that the boundary
is exercised rather than remaining theoretical.

## Decisions

### Producers own caller-authored languages

Handle treats conditions, ordering, and expressions as opaque. It selects one
producer by explicit Handle configuration, a top-level blessed language
value's advertisement, or the connection default, in that order. It does not
recursively inspect arbitrary structures. Conflicting advertisements fail
unless an explicit producer resolves them.

The base SQLBuilder role defines every operation with a stable unsupported
croak, but requires no universal minimum operation set. Capability reporting is
descriptive; direct method dispatch and the returned envelope remain the
authority. This permits coherent read-only and otherwise partial producers.
The role deliberately does not provide `new`: concrete producers own
construction through Object::HashBase or their constructor-bearing engine or
base class, avoiding a role method that could mask an inherited constructor.

### QuickORM correctness constraints are a separate carrier

Primary-key identity, relationship keys, and other equality constraints which
QuickORM itself must enforce no longer share the producer's condition value.
They use an immutable Criteria value. Every supporting producer renders these
constraints outside the opaque condition under a mandatory `AND`. A producer
which cannot render criteria must reject them; the base role provides a
uniform helper for partial producers to enforce that boundary.

CAS guard inspection is likewise producer-owned. A producer can report only
equality facts necessarily implied by its language value. QuickORM uses those
facts for diagnostics and row-state synchronization, never to rewrite or
replace the actual guard. LiteralSQL reports no facts.

### One extensible execution transport

Every statement producer returns a hash envelope with SQL, structured bind
specifications, and the source. Handle validates and structurally copies the
envelope before execution. The envelope, bind list, bind hashes, and DBI
argument arrays are isolated. Unknown envelope and bind keys are retained, and
their extension values are opaque and may remain shared by reference. Bind
positions must be unique positive integers. Result-name translation is a
producer method with collision detection.

### Sources expose facts instead of composite SQL

Tables retain a database identifier. Join exposes ordered components, aliases,
join kinds, and link columns. LiteralSource exposes trusted text, whether it is
a complete statement, and an optional alias. A Handle source exposes its inner
semantic request. The consuming producer renders or rejects each shape.

Derived Handles must use the exact connection-owned producer instance as the
outer query. Merely using the same producer class is insufficient because two
instances can have different ownership, dialect, or extension state. Implicit
cross-producer translation was rejected because it cannot preserve the
meaning of two unrelated languages reliably.

### Four shipped builders

`SQLAbstract` and `SQLAbstractPlus` are public siblings over a private shared
adapter. SQLAbstract accepts native SQL::Abstract structures for ordinary
single-table CRUD and rejects QuickORM extensions. SQLAbstractPlus adds the
stable QuickORM feature set and was the first connection default established
by this boundary. Keeping the narrow public class allows future native
SQL::Abstract capabilities to be adopted without silently changing the
established Plus language.

LiteralSQL accepts trusted SQL fragments and optional structured binds. It
performs mechanical composition and generated-identifier quoting but does not
parse or rewrite caller SQL. Depending on a general SQL parser for diagnostics
was rejected: available parsers cannot promise complete, dialect-correct
analysis, and such a dependency would undermine the literal contract.

Generated identifiers are quoted even on a builder constructed outside a
Connection. Composed LiteralSQL fragments convert internal bind metadata back
to the public structured-bind vocabulary, preserving raw values without a
second field deflation.

Internal is the maintained in-tree producer. It preserves SQL::Abstract
2.000001's documented core language, absorbs ExtraClauses full-statement
structures, and implements QuickORM's stable extensions and semantic JSON
nodes. Its compatibility contract deliberately excludes external plugins,
lazy parts, legacy subclass-hook rewiring, and undocumented object layout.

Small roles implement structural Join/LiteralSource rendering, same-producer
derived Handles, semantic count, and dialect-assisted upsert. An umbrella role
composes them for SQLAbstractPlus and LiteralSQL. These roles provide stable
QuickORM semantics without dictating the producer's opaque language.

Builder instances remain query-stateless and reusable across Handles, but are
owned by one connection and retain that connection's dialect. A connection
constructs and caches one instance per selected class. It may adopt an unbound
instance or one already bound to its exact dialect; it rejects reuse across
connections. Reconnect rebinds every retained builder before it is used again.
Prototype configuration is copied structurally when an owned builder is
created: plain hash and array containers are independent, while blessed or
otherwise opaque extension values retain their identity. This avoids repeated
construction while giving dialect-dependent methods one authoritative context.

## Consequences

Internal later became the default while retaining familiar SQL::Abstract core
query syntax. Code which explicitly chooses SQLAbstract receives the narrower
contract and clear unsupported-operation errors for extensions;
SQLAbstractPlus remains the external-engine migration choice. LiteralSQL makes
direct SQL fragment use possible without teaching Handle an SQL grammar.

Future projection and subquery work must enter the producer as semantic
operation data or producer-owned language values. It must not add a universal
condition/expression AST to Handle accidentally. A feature which is not common
to all producers can be an optional role, producer-specific behavior, or an
unsupported operation.
