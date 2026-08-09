# ARCHITECTURE.md

Authoritative specification of the current `DBIx::QuickORM` implementation
under `lib/`. This document is normative: where it states a rule, the code is
expected to obey it, and a deviation is a defect in the code unless this
document is amended in the same change.

Maintenance rules:

- When a change deviates from this document, update this document in the same
  change. Per `AGENTS.md`, a deviation decision is recorded as an addendum
  appended at the end.
- An addendum that supersedes body text must be integrated: rewrite the body
  section it contradicts (or stamp the superseded text with an inline
  "Superseded by" marker) in the same change. Superseded prose must never
  remain in the normal reading path — a reader consulting any single section
  must get the current answer.
- Code-style and language-feature rules live in `STYLE_GUIDE.md`; this file
  covers structure and behavior only.

Everything ships in one distribution (`DBIx-QuickORM`) under the
`DBIx::QuickORM` namespace. There is no compatibility contract with any
earlier experimental iteration.

## Testing

Test taxonomy, layout, provenance, fixtures, and execution policy are defined
in `TESTING.md`. This document specifies runtime architecture rather than
duplicating contributor test policy.

## 1. Purpose and guiding principles

### 1.1 What this is

`DBIx::QuickORM` is a Perl ORM built directly on `DBI`. It provides:

- a declarative build-time DSL for describing databases, schemas, and ORMs;
- a `Connection` that owns one primary `DBI` handle and its lifecycle;
- introspected schema metadata (tables, views, columns, keys, indexes,
  links), grown additively and connection-locally;
- an immutable, composable query `Handle`;
- `Row` facades over canonical identity cells, with explicit
  stored / pending / inflated value views and full transaction and savepoint
  scoping;
- a pluggable SQL producer boundary with a maintained in-tree default;
- a type system for inflating and deflating column values;
- classified database exceptions and provenance-checked retry; and
- a runtime extension system that composes real generated subclasses.

### 1.2 The database is canonical

The live database is the source of truth for schema metadata. Columns,
primary keys, unique constraints, indexes, foreign keys, generated columns,
triggers, and temporary-relation status are introspected from the database.
Application declarations fill gaps the database cannot express (ORM-facing
names, type classes, link aliases, `omit`/write-effect markers) and win where
they explicitly conflict, but they never invent a relation or column the
database does not have.

Two load-bearing consequences:

- **Omitted metadata never becomes invented metadata.** A restricted schema
  knows that it does not know about a relation; it does not guess.
- **Written values are not trusted over read values.** After a write, the
  ORM's cached view of a row reflects what the database confirmed (via a
  trusted `RETURNING`, a follow-up read, or an explicit distrust marker),
  not merely what was sent.

### 1.3 Explicit declared behavior over inference

The system prefers explicit declarations, exact metadata, and stated
contracts over heuristics, ambient state, and return-value inspection.

Standing negative guarantees:

- **No automatic return-value wrapping or classification.** QuickORM never
  inspects an arbitrary return value to decide whether to transform it,
  never walks containers looking for objects to re-bless, and never uses
  dynamically scoped ambient state to infer caller intent. A method returns
  exactly what its implementation returns, in the caller's original context.
- **No generic delegate wrapper.** There is no universal proxy object, no
  plugin-local state hash beside the real object, no `AUTOLOAD` forwarding
  layer for extensions, and no `unwrap` boundary. Extensions are real
  subclasses (§15).
- **No behavior inferred from package names.** A type's package does not
  encode behavior; the type declares its own capabilities (§14). A plugin
  prefix selects Mixins by an explicit naming convention only.
- **No hot metadata reload** (§7.10).
- **Failure fidelity.** A diagnostic must never replace a real outcome. Hook
  failures, warning handlers, classification failures, and bookkeeping
  failures may add information but must not hide a confirmed database result
  or replace the original error.

The one deliberate exception to "never inspect a value" is a small,
documented, shape-based classification of write values (§12.3): an unblessed
scalar reference, an arrayref whose first element is a scalar reference, or a
producer-owned literal expression object is a SQL literal; everything else is
data. This is a fixed, enumerable rule with no fallbacks, and ambiguous cases
croak and demand an explicit accessor rather than guessing.

### 1.4 Implementation conventions

- `Object::HashBase` for objects; `Role::Tiny` for roles. They compose.
- `parent`, not `base`, for inheritance.
- No `DBIx::Class` anywhere in the stack.
- `DBD::SQLite` is the default backend and a hard dependency; every other
  `DBD::*` and flavor-specific helper is optional and loaded only when a
  caller points the ORM at a matching database.
- `croak`/`confess` for caller-facing and internal errors respectively;
  native database failures are classified exception objects (§18).
- Every `eval` checks its own success flag and captures `$@` under
  `local $@`. Nothing tests an error value for truthiness (§18.5).
- User-facing diagnostics never reference internal documentation files.

## 2. Terminology and naming authority

Three distinct identifiers exist for a table, and they are not
interchangeable:

| Identifier | Meaning | Validity |
|---|---|---|
| **Schema key** | The hash key a declaration is stored under in `Schema->{tables}`. The authoritative ORM name. | Defined, nonempty string. Tested by length, never truthiness. |
| **`Table->name`** | The Table object's own name attribute. Display, diagnostics, and source-local metadata. | Defined, nonempty string. |
| **`Table->db_name`** | The physical database relation name. What SQL emits. | Defined, nonempty string; unique per Schema (§2.3). |

### 2.1 The Schema key is authoritative

> **The Schema hash key is the authoritative ORM name for a declaration.**
> It is independent of the Table object's own `name` attribute and may
> legitimately differ from it. Every lifecycle operation — selection, merge,
> preflight, installation, retirement, deferral, spelling maps, link
> definitions and origins, join component addressing, and reconnect
> cleanup — must carry that key explicitly alongside the Table object, and
> must never re-derive an ORM identifier from `$table->name`. Internal seams
> that install or defer a declaration (`_install_table`,
> `_defer_declared_table`) require the explicit key. `$table->name` /
> `source_orm_name` are legitimate only as display and diagnostic text and
> as source-local metadata; they are never a Schema lookup key.

### 2.2 Schema-key validity

> **A Schema key is any defined, nonempty string.** Keys are tested for
> defined-ness and length, never truthiness. A falsey key such as `"0"` is a
> valid ORM name and must be usable everywhere a key is usable — selection,
> `only_tables`, `load_tables`, link endpoints, join component addressing, and
> retirement. A truthiness test on a Schema key is a defect.

The empty string (`""`) is rejected at every declaration boundary with one
diagnostic. Schema construction, `add_table`, `_install_table`, and
`_defer_declared_table` all funnel through `_assert_unique_table_db_names`,
which validates every declaration pair it sees. Selector normalization
(`Util::TableSelector`) rejects `''` for the same reason, so the rule is
uniform rather than an outlier.

An empty relation name is illegal DDL in PostgreSQL, MySQL, MariaDB, and
DuckDB; SQLite alone accepts the degenerate `CREATE TABLE "" (...)`. The rule
splits by build shape (`_table_catalog_for_build`): an eager full build
enumerates the whole database, so a relation with an empty name there croaks,
naming the problem and pointing at `only_tables` as the escape. Every
restricted flow instead treats such a relation as **unselectable** — no exact
name (selector normalization rejects `''`), no pattern, and no `load_all`
enumeration can choose it, and a selected catalog handed to a subset build
drops it. `load_all` therefore skips it the way it skips an autoskipped
relation and completes, rather than croaking forever while advising an escape
the caller already used. The entry is retained as a relation fact, and it is
never installed under key `""`.

**Physical names follow the same rule.** A `Schema::Table` or
`Schema::Table::Column` `name`/`db_name` is a **defined, nonempty string**,
not a truthy one. `CREATE TABLE "0"` and a column named `"0"` are legal quoted
DDL in every supported flavor, so introspecting such a relation produces the
ordinary Schema key `"0"`, a Table whose `db_name` is `"0"`, and a column
addressed as `field('0')`; declaring one through the DSL (`table '0' => sub
{...}`, `column '0' => sub {...}`) works the same way. Every producer names
such a relation and such a field in generated SQL, including a `returning`
list given as the bare string `'0'`. The one place a falsey name cannot be
carried is a generated method: autorow installs accessors only for names that
are legal Perl method names, so a column named `"0"` gets no generated
accessor and stays reachable through `field('0')`.

Digit-only Schema keys are valid, and `handle()`-style positional parsing
always reads a digit-only string as a LIMIT (§11.1). The parse is never
schema-aware, so such keys are addressed explicitly: `source => '2024'`, or a
resolved source object (`$con->source('0')`). A source-less positional
construction that consumed a digit croaks demanding one of those spellings
rather than guessing.

### 2.3 One declaration per physical relation

> **Each physical database relation has exactly one ORM Table declaration
> within a Schema.** Two Schema keys must not name Tables whose `db_name`
> resolves to the same physical relation. This is enforced at Schema
> construction and on every later table addition or deferral
> (`_assert_unique_table_db_names`, which compares recorded declarations with
> `exists` so falsey keys are included). This deliberately removes the
> ability to create multiple ORM aliases for one physical relation. Because
> the mapping is one-to-one, an exact table selector may use either the
> authoritative ORM name or the unique physical name without ambiguity.
> Column aliasing remains fully supported.

### 2.4 Column names

A column carries an ORM `name` and a physical `db_name`, each defaulting to
the other; both are defined, nonempty strings under the rule in §2.2. The
ORM name is the in-memory key and user-facing identity; the db name is what
SQL emits. Within one table: no two columns may share a
`db_name`, and no column's `db_name` may equal a *different* column's ORM
name — the crossed namespace is rejected at Table construction because the
raw and write-returning paths need a bidirectional mapper that cannot be
idempotent across a crossed namespace.

## 3. Layer map and class inventory

```
  build time        DBIx::QuickORM (DSL, frames, variants, build-time plugins)
      |  compile
      v
  definitions       ORM ── DB ── Dialect (class)      Schema declarations
      |  ->connection
      v
  live connection   Connection ── dbh ── Dialect (instance)
                       |    \── RowScope stack + Transaction facade stack
                       |    \── SQL-producer registry, hook lists
                       v
  metadata          Schema ── Table/View ── Column    (+ Autofill, Link)
      |
  sources           Table | View | Join | LiteralSource | Handle (derived)
      |
  query             Handle ── Projection ── SQL producer ── STH (sync/Async/Aside/Fork)
      |                                                        |
      v                                                        v
  results           Connection::Rows ── RowIdentity ── scoped RowState ── Row facade
                    RowScope + IdentityMap (identity, cache, transactions)
                    Iterator / Row::Async / Join::Row
      |
  values            Affinity + Role::Type (JSON, UUID, DateTime, Raw)
```

Class inventory by layer:

| Layer | Classes |
|---|---|
| DSL / build | `DBIx::QuickORM` (exporter + builder engine), `DBIx::QuickORM::TableDSL` (compile-time standalone-table helper), `DBIx::QuickORM::Plugin` (build-time plugin base) |
| Definitions | `DBIx::QuickORM::ORM`, `DBIx::QuickORM::DB` |
| Connection | `DBIx::QuickORM::Connection`, `::Connection::Transaction`, `::Connection::Rows` (row materializer), `::Util::Hooks` |
| Schema | `DBIx::QuickORM::Schema`, `::Schema::Table`, `::Schema::View`, `::Schema::Table::Column`, `::Schema::Autofill`, `::Link`, `::Util::TableSelector` |
| Dialects | `DBIx::QuickORM::Dialect` + `::Dialect::SQLite`, `::PostgreSQL`, `::DuckDB`, `::MySQL` (+ `::MySQL::MariaDB`, `::Percona`, `::Community`) |
| SQL producers | `DBIx::QuickORM::Role::SQLBuilder` (+ focused `Role::SQLBuilder::*` sub-roles), `::SQLBuilder::Internal` (+ `Internal::Engine`, `Internal::Engine::ExtraClauses`, `Internal::Adapter`, `Internal::SemanticBind`), `::SQLBuilder::SQLAbstract` (+ `SQLAbstract::Adapter`), `::SQLBuilder::SQLAbstractPlus`, `::SQLBuilder::LiteralSQL`, `::SQLBuilder::Base`, `::SQLBuilder::Criteria`, `::SQLBuilder::CriterionBind`, `::SQLBuilder::EmbeddedBind`, `::SQLBuilder::LiteralExpression` |
| Sources | `DBIx::QuickORM::Role::Source`, `::LiteralSource`, `::Join`, Handle-as-derived-source |
| Query | `DBIx::QuickORM::Handle`, `::Projection`, `::Role::Handle` |
| Statements | `DBIx::QuickORM::STH`, `::STH::Async`, `::STH::Aside`, `::STH::Fork`, `::Role::STH`, `::Role::Async` |
| Rows | `DBIx::QuickORM::Row`, `::Role::Row`, `::Row::Async`, `::RowIdentity`, `::RowState`, `::RowScope`, `::IdentityMap`, `::Join::Row`, `::Role::JoinRow` |
| Iteration | `DBIx::QuickORM::Iterator`, `::Role::Iterator` |
| Types | `DBIx::QuickORM::Role::Type`, `::Type::Raw`, `::Type::JSON`, `::Type::UUID`, `::Type::DateTime`, `::Util::Type`, `::Affinity`, `::Util::Mask`, `::Role::RawValueFactory` |
| Extensions | `DBIx::QuickORM::PluginMixin`, `::Plugin::Factory` |
| Errors | `DBIx::QuickORM::Exception`, `::Exception::DB`, `::Exception::Aggregate`, `::Util::DBError` |
| Misc | `DBIx::QuickORM::Util`, `::CAS::Result`, `::Role::Linked` |

`DBIx::QuickORM::Manual::*` is shipped user documentation, not
implementation.

## 4. The build layer

### 4.1 Exporter and build frames

`use DBIx::QuickORM;` installs the DSL into the calling package, each
function closing over one builder object owned by that package. The export
list is fixed; there is no `@EXPORT_OK`. Import options: `type`
(`orm`, the default, or `table`), `rename => \%map`, `skip => \%names`,
`only => \@names`. Two names install outside the filterable list: `builder`
(always) and `import` (only for `type => 'orm'`). `no DBIx::QuickORM`
removes an installed CODE slot only while it is still the exact wrapper owned
by that import (including renames), preserving every non-CODE slot in the
glob. A pre-import CODE slot overwritten with the usual Perl redefine warning
is not captured or restored; a later replacement is not removed.

A `type => 'orm'` package becomes importable: downstream `use My::ORM`
installs a `qorm` entry point (renameable). Called with no arguments it
returns the builder; with `orm`/`db`/`schema` plus a name it fetches that
compiled object; with any other signature it builds an ORM and returns its
connection. A `type => 'table'` package defines one table in its own row
class: the frame compiles, the DSL is uninstalled, the package gains a
`qorm_table` method returning a deep clone of the declaration, and the
package becomes its own `row_class` (inheriting the configured row base).

`DBIx::QuickORM::TableDSL` is the preferred spelling for that standalone
table declaration. After `use DBIx::QuickORM type => 'table'`,
`use DBIx::QuickORM::TableDSL NAME => sub { ... };` invokes the same table
builder during compilation. Finalization therefore removes the temporary DSL
before subsequent row methods compile, preventing an imported DSL name from
remaining as a row method. A custom row base must already be loadable at that
BEGIN-time boundary; the ordinary runtime `table(...)` form remains available
for circular class-loading arrangements. Both forms load a row class with
`require`, so a row base declared in the same file needs its own `%INC` entry.

Build state is a stack of frames. Each frame records its context tag
(`ORM`, `DB`, `SERVER`, `SCHEMA`, `TABLE`, `COLUMN`, `AUTOFILL`), the class
to construct, the metadata hash that becomes constructor arguments, the
plugins registered at that level, provenance, a name, and declared variants.
Every DSL builder funnels through one engine: arguments parse positionally
(first bare scalar = name, coderef = body, hashref = meta); a
`name:variant` suffix selects a variant; a pure-name call fetches and
compiles from the registry; otherwise a frame is pushed, the body runs,
every in-scope build-time plugin's `munge($frame)` runs (innermost
registration first), and the frame is stored. Redefining a name croaks
unless it is literally the same frame. Compilation is lazy and cached per
variant, walking a fixed recursion map (ORM → schema/db/autofill; schema →
tables; table → columns).

`alt NAME => sub` declares a named variant whose meta merges over the base:
the three ordered hook lists (`on_connect`, `on_disconnect`, `on_query`)
concatenate base-then-variant; every other value is replaced by the variant,
with hashes shallow-merged and reference-type mismatches an error. Variants
are selected with `name:variant`, and a variant name sits on the same
defined-and-nonempty footing as a Schema key (§2.2): `name:0` selects a
variant literally named `0`, and selecting a variant that was never declared
croaks whether or not the requested name is truthy. `build_class` swaps the
class a frame compiles into; `meta` reads/extends the current frame's meta.

Inline `db`/`schema` definitions nested in an `orm` frame deliberately skip
registry registration so two ORMs may define same-named components without
redefinition conflicts. Three exported names shadow Perl builtins
(`connect`, `index`, `socket`); each wrapper croaks for argument shapes that
unambiguously look like the builtin call. `server` frames are declaration
containers only: they do not compile to an object, and their hook/connection
metadata reaches a `DB` through the frame copy a nested `db` performs.

### 4.2 DSL vocabulary (by scope)

- **Anywhere:** `plugin` / `plugins` (register build-time plugin instances
  or class names — short names under `DBIx::QuickORM::Plugin::`, `+` for
  exact; `plugins` with no args lists active plugins outer-first), `meta`,
  `alt`, `build_class`.
- **Top level:** `orm`, `server`, `db`, `schema`, `autofill`.
- **orm scope:** `db`, `schema`, `autofill`; `connection_class`,
  `handle_class`, `iterator_class` (short names resolve under the native
  class namespace, `+` for exact; each resolved through a load-for-method
  probe — `new`, except Iterator which probes `from_generator`);
  `default_sql_builder`; `row_plugins`, `handle_plugins`,
  `connection_plugins`, `iterator_plugins` (optional leading composition
  hashref then prefixes; repeated calls append preserving first-seen order
  and merge composition maps later-wins); `only_tables` / `no_tables`;
  `autoload_links`; `qorm_debug`.
- **orm/db/server scope:** `on_connect` / `on_disconnect` (coderefs or raw
  SQL strings) and `on_query` (coderefs only).
- **autofill sub-DSL:** `autotype` (load a Type class, validate it as a
  column type, let it register into the type/affinity maps), `autorow`
  (base namespace + optional name-to-class callback), `autoname`
  (`field_accessor`, `link_accessor`, `table`, `link` naming hooks; a
  falsey return means no opinion), `autohook` (validated hook names),
  `autoskip` (`table => @names`, `column => $table, $column` — the column
  form is one table/column pair, never a name list).
- **server/db scope:** `driver` (under `DBD::`), `dialect` (under
  `DBIx::QuickORM::Dialect::`), `connect` (coderef), `attributes`, `creds`
  (coderef returning a credentials hash; keys are required by defined-ness,
  so a `'0'` user and an empty password are valid), `dsn`, `host`/`hostname`, `port`,
  `socket`, `user`/`username`, `pass`/`password`, `db_name` (the asserted real
  database name; the `db` frame's own name is its alias). `db` supports
  dotted `server.db` lookup and `db 'name:variant'` (selecting a variant
  while binding a db to an orm croaks). A `server` is a settings container
  for the `db` definitions nested inside it, not a compilable object, so it
  is defined in void context only and asking for one as a value croaks.
- **schema scope:** `row_class` (also table scope; short names under
  `DBIx::QuickORM::Row::`), `tables` (bulk-load table-typed classes
  discovered by module search, each supplying `qorm_table`), `table` /
  `view` (name+sub, name+class, or class forms; a class-based table croaks
  on a table/view kind mismatch), `link` (two `[table, columns, alias?]`
  nodes).
- **table scope:** `db_name`, `mutates_on_write`, `column` / `columns`
  (attribute tokens: type object or class name, scalar-ref raw SQL type,
  `id`/`identity`, `not_null`, `nullable`, `omit`, `fills_on_insert`,
  `sql_default`/`perl_default`, affinity name), `primary_key`
  (redefinition croaks unless `{override => 1}`, which also arms the
  merge-conflict override), `unique` (also records a unique index),
  `index`, `link` (column-scope form infers the local side).
- **column scope:** `omit`, `fills_on_insert`, `identity`, `nullable`, `not_null`
  (dual-mode: in non-void context these return meta tokens for the inline
  `column NAME => (...)` form), `affinity`, `type`, `default` (scalar-ref =
  SQL default, coderef = Perl default), `on_update` (coderef or recognized
  literal-write value normalized to `perl_on_update`), `touch_on_update`
  (`CURRENT_TIMESTAMP` update-literal sugar), `db_name`, `primary_key`,
  `unique`, `link`. The update declarations assign normalized callback
  metadata in void context and return the usual metadata pair/final value in
  list/scalar context.

A `view` block builds in the same context as a `table` block.

### 4.3 Build-time plugins

A build-time plugin (conventionally subclassing `DBIx::QuickORM::Plugin`,
whose `munge` is a no-op) receives every build frame compiled at or below
its registration nesting level. It may inspect or mutate frame metadata,
including appending ordered connect/disconnect/query hook entries and
configured defaults.

Build-time plugins are entirely independent of the runtime Mixin system
(§15). Registering one does not activate any Mixin; activating a Mixin does
not construct a plugin instance, invoke `munge`, or replay connection
lifecycle.

### 4.4 quick()

`DBIx::QuickORM->quick(%params)` builds an anonymous DB + autofilled ORM and
returns its **connection**. It accepts exactly one of `credentials` (a
hashref restricted to `dsn`, `user`, `pass`, `attrs`, `dbd`) or `connect`
(a coderef returning a fresh handle), plus: `dialect` (explicit, derived
from the driver prefix, or detected by probing the connect callback once
and disconnecting — detection probes run no hooks); `auto_types`;
`default_sql_builder`; `handle_class`, `connection_class`,
`iterator_class`; the four `*_plugins` lists; the three hook lists;
`only_tables`; `autoload_links`; `debug`; `db_name` (a real-name scalar or an
exact `[REAL, ALIAS]` pair of defined non-reference nonempty strings, copied
out of caller storage); `dedup`/`cache` (cache without dedup croaks; `cache` defaults to
`dedup`); and `autorow` (false, `1` for a generated namespace, or a
class-name prefix). Unknown parameters croak.

The Quick scalar and the pair's first element are the asserted real database;
the pair's second element is configuration/diagnostic identity only. When the
parameter is omitted, a usable name parsed from the DSN or probe handle becomes
the assertion. The existing `quickorm` fallback remains only a synthetic
identity when no usable name is detectable; it is never permission to select a
physical database.

Quick autorow synthesizes per-table row classes (camel-casing physical
names); a genuinely broken existing base or per-table class rethrows its
load error rather than being masked.

### 4.5 The ORM object

`DBIx::QuickORM::ORM` pairs a `DB` with a declared Schema, Autofill
configuration, **or both** — `init` requires at least one. With both, live
introspection supplies database metadata and the declaration supplies names
and overrides (§7.4). The ORM owns: the configured default classes and the
four runtime plugin lists; one `Plugin::Factory` instance carrying its
per-kind default composition specs; the three ordered hook lists;
`only_tables` and `autoload_links` defaults; `dedup`/`cache` policy
defaults; `debug`; and the lazily created, cached primary `connection`.

- `debug` enables extra extension-contract and envelope validation (§10.7).
  When omitted it resolves once, true only when `AUTHOR_TESTING` and
  `TEST_ACTIVE` are true and `AUTOMATED_TESTING` is false; an explicit `0`
  or `1` always wins.
- `connect(%opts)` builds a **new, unmanaged** Connection on every call; the
  ORM does not retain it. Per-connect overrides are exactly `debug`,
  `only_tables`, and `autoload_links`; unknown keys croak.
- `connection` lazily creates and caches one managed Connection;
  `disconnect` drops and disconnects it; ORM-level `reconnect` is
  **replacement** (drop + fresh Connection) — distinct from the
  Connection's in-place `reconnect` (§5.4). ORM reconnect does not affect
  independent connections previously returned by `connect`.
- A SQL-producer instance configured at ORM level is a prototype: each
  connection receives its own copy, unbound, its plain data deep-copied
  while blessed values stay shared (§10.4).
- The connection class is `factory->configured_class(Connection => $base)`.
  Connection Mixin `init` runs after construction; if it fails, the primary
  handle is released through the owned disconnect lifecycle and the original
  error propagates.
- `only_tables` requires an autofilled ORM at every entry point.

### 4.6 The DB object

`DBIx::QuickORM::DB` is connection configuration, not a live handle. It
requires a dialect (a Dialect *class*), holds DSN or host/port/socket plus
user/pass credentials or a `connect`/`creds` callback, DBI attributes, and
the three ordered hook lists. Its `name` is the configuration alias and its
defined non-reference nonempty `db_name` is the asserted real target,
defaulting from `name`. `host` and `socket` are mutually exclusive.

Default DBI attributes enable `RaiseError`, `AutoCommit`, and
`AutoInactiveDestroy`, while `PrintError` defaults off. They merge under
dialect defaults with explicit settings winning, except that an explicitly
false `RaiseError` is rejected because QuickORM's error handling is
exception-based. `new_dbh` prefers the `connect` callback over
`DBI->connect` with the resolved DSN and croaks when no blessed handle
results. `RaiseError` on a callback-produced handle is then *enforced, not
repaired*: the croak happens before anything is copied onto the handle, so a
non-raising handle is rejected rather than silently upgraded. DBI leaves
`RaiseError` defined-and-false unless the caller asks for it, so a `connect`
callback must set it itself. Only after that check does `new_dbh` copy every
configured defined attribute onto callback-produced handles, so the remaining
error/commit semantics hold on both paths — a callback does not bypass the
attribute contract. `new_dbh` returns a raw handle; no lifecycle hooks have
run on it, no live-database assertion has been applied, and the `DB` retains
nothing. Assertion belongs to the Connection because only it owns the dialect
and knows whether Quick supplied a synthetic name. DB-level hooks run before
ORM-level hooks.

The `_db_name_asserted` DB slot is reserved internal Quick provenance. It is
not a supported constructor parameter or an assertion opt-out; callers express
the physical target only through `db_name`.

## 5. Connection lifecycle

### 5.1 Construction

`DBIx::QuickORM::Connection` construction runs, in order:

1. Resolve the plugin factory and `debug` policy; build the effective
   ordered hook lists (§5.6).
2. Establish the primary handle: `new_dbh`, then construct the dialect
   (which performs all required session setup), assert/establish its live
   database selection (Section 6.2), then run the ordered `on_connect` hooks with a
   context of dialect/db/purpose/pid. On failure the handle is best-effort
   disconnected and the error rethrown.
3. Initialize connected state: fresh aside/fork registries; the default
   Handle and Iterator classes (connection parameter, else ORM default,
   else native class — each passed through `factory->configured_class`, the
   iterator eagerly validated); a fresh SQL-producer cache and
   per-connection owner token; the default producer (connection setting,
   else ORM setting, else `Internal`), resolved and bound; an empty
   transaction stack; the connection-local Schema (full or restricted
   introspection per `only_tables`, merged with declarations); the
   **initial-relations snapshot** (used by retirement bookkeeping);
   `autoload_links` (defaulting on only for restricted schemas); `dedup`
   (default on) and `cache` (defaults to dedup; cache without dedup
   croaks); and row-scope state (epoch 1, base RowScope).

If step 3 throws, the primary handle is released (running its disconnect
lifecycle) before the original error propagates. Configured Connection
Mixin `init` runs after construction returns; on failure the owned
disconnect lifecycle runs before the initialization error propagates.

### 5.2 Handle access and fork safety

There is **no implicit ping or reconnect-on-demand**: `dbh` is a
pid-guarded slot read, and reconnection happens only through explicit
`reconnect` or the retry helpers' recovery (§18.6). `pid_check` confesses
on cross-process use, croaks during an in-progress reconnect transition,
and croaks while quarantined. `async_check` refuses new work while a native
async statement is unfinished.

A Connection is owned by the process that created it. A forked child must
create its own Connection. An inherited handle in a non-owner process is
marked `InactiveDestroy` and detached **without an explicit disconnect** —
an explicit disconnect would tear down the parent's server session over the
shared socket (`InactiveDestroy` suppresses only the implicit
destruction-time disconnect). Inherited transaction facades are discarded
without finalizing the parent's transaction. Parent-owned fork pipes and
deferred statements also enforce process ownership.

### 5.3 Disconnect

`disconnect` refuses during a reconnect transition and (in the owner
process) with active managed transactions. Releasing the primary handle
runs disconnect hooks then disconnects (a hook failure is recorded first; a
disconnect failure is a warn-safe secondary), invalidates any surviving
native async statement, clears the aside/fork registries (their private
connections survive independently but belong to the pre-release state), and
advances the Row epoch: the old base scope finishes with an unknown outcome
and a fresh base scope replaces it, so prior-epoch rows and statements can
never observe through a later handle.

Once disconnected the Connection reports `connected` false and rejects work
that needs a handle — `dbh_call` and transaction start both croak with a
plain "not connected" error before touching the driver, so simple misuse is
never reported as an unknown transaction outcome. An explicit `reconnect`
restores normal use.

### 5.4 Reconnect and quarantine

In-place `reconnect` refuses during active managed transactions, releases
the old primary epoch, then performs **one guarded transition**:
replacement-handle establishment → connection-local schema cleanup (§7.9) →
SQL-builder rebinding (§10.4). Managed database operations are rejected
from before the old handle's disconnect hooks run until the transition
completes; lifecycle hooks use their supplied handle and context, not the
mid-transition Connection. Pure object construction (e.g. building a
Handle) does not touch the database and is not guarded. Releasing the old
handle always ends its Row epoch, even when a disconnect hook or driver
teardown fails. Any in-progress native async query is abandoned (it ran on
the dead handle).

Replacement-handle establishment includes the same selected-database
assertion as initial construction, before reconnect hooks or schema cleanup.

If any step of the transition fails — including a failure whose exception
object overloads boolean false — the Connection is **quarantined**: it
retains the primary error, releases any replacement handle (warn-safe on
secondary failure), discards dialect state, and rejects all managed use
until a later explicit `reconnect` succeeds. Quarantine is explicitly
retryable: `reconnect` itself is not blocked by the stored error, and only
a fully successful transition clears it. The rebuilt dialect preserves
vendor-specific promotion (§6.2), and `debug` is preserved and propagated
on rebind.

### 5.5 Raw escapes

- `$con->dbh` hands out the primary handle (pid-guarded).
- `$con->dbh_call($method, @args)` invokes exactly one method on the
  primary handle and promotes a plain driver failure to a classified
  exception (§18.3). Return context and values are preserved; arguments and
  bind values are never retained. Connection-lifecycle methods and
  recognizable transaction-control SQL passed to `do` are rejected — use
  `txn`. Every accepted call is conservatively treated as database work for
  transaction-alignment purposes. A statement handle returned this way
  stays raw; its later calls are not promoted. These calls are **not**
  observed by `on_query`, and QuickORM cannot know which cached rows a raw
  write affected — callers must invalidate explicitly (§13.4).
- `$con->aside_dbh` returns a completely new, independent DBI handle. **The
  caller owns it and must disconnect it.** It is not registered with the
  Connection and receives no connect, disconnect, or query hooks. This is
  deliberately different from ORM-managed aside execution (§16.3), which is
  owned and retains lifecycle hooks and parent-side observation. It does use a
  hook-free dialect clone to apply the same selected-database assertion before
  return; failure closes the unusable handle. Calling `DB->new_dbh` directly
  remains the lower-level raw escape and applies no assertion.

### 5.6 Ordered lifecycle and query hooks

Three hook lists exist, and only three. They are ordinary ordered metadata,
not an event system. DB, ORM, and direct Connection entries merge in that
order; the Connection holds private copies, so `add_query_hook` (the only
mutable operation — it appends one coderef to the Connection's private
list) never mutates the ORM or DB definition. A scalar entry is treated as
a one-element list; repeated DSL declarations append without mutating a
caller's array; build-time plugins may append the same normalized metadata.
Runtime `P()` composition never alters hook lists.

- `on_connect` — runs for every Connection-owned database handle (primary,
  reconnect-replacement, aside-private, fork-child) after its DBI
  attributes and selected-database assertion are applied. A primary or
  replacement handle also has its
  dialect built, and therefore its dialect session setup performed, before
  hooks see it. A private aside or fork-child handle runs no per-handle
  dialect setup; its hook context instead carries a hook-scoped shallow
  dialect clone bound to that private handle, with connection-local trigger
  metadata/catalog status and subclass-declared per-session state removed.
  Fork children build that clone around the child's handle. Entries are
  coderefs (`$dbh, $context` — a plain hash of
  dialect, DB definition, purpose tag, pid) or nonempty SQL strings run
  through `$dbh->do`. A failure croaks naming the entry's list position and
  provenance, and the handle is closed before it can become observable.
  Dialect-detection probes and `aside_dbh` handles run no hooks.
- `on_disconnect` — runs in deterministic order before an owned live handle
  is closed, same entry forms. Every hook runs; a failure warns and the
  list continues; the actual disconnect still happens. Skipped for an
  inactive or dead handle, an inherited handle in the wrong process, and
  global destruction. Private aside/fork handles are explicitly finalized
  in their owning process so their disconnect lifecycle does not depend on
  destruction timing.
- `on_query` — coderef-only observers of generated data statements. Each
  callback receives exactly `statement`, `binds`, `duration`, `source`,
  `connection`, `pid`, and `error`. **Bind values are sensitive application
  data and are not redacted by this layer.** Callback failures warn and
  never replace the database result or classified exception.

Query-event delivery rules:

- Every generated data statement emits at most one terminal query event.
  Synchronous queries deliver on return or failure. Native-async and aside
  events deliver at terminal statement finalization, after releasing the
  primary async slot or private handle (§16.2, §16.3). Forked metadata is
  transported from the child and delivered in the parent (§16.4).
- Duration measures executor work; time the caller spends before collecting
  a deferred result is excluded (the timer pauses and resumes at
  poll/await).
- A query issued recursively by an `on_query` callback on the same
  Connection executes but produces no nested event; other Connections
  remain observable. Hook-list iteration uses a stable snapshot.
- Destruction delivers an event only when it successfully obtains a result;
  cancellation, invalidation, and non-owner destruction do not manufacture
  one. Dropping an unread ORM-owned aside handle drains its query so the
  terminal event is delivered (§16.3) — as long as the handle is destroyed
  while its Connection still exists. Perl does not honor references during
  global destruction, so a handle still uncollected at process exit may
  outlive the Connection every finalization step goes through; it then
  degrades silently rather than delivering (§16.6). Collect or drop aside
  work in ordinary scope if the observation matters.
- When no query hooks exist, the execution path allocates neither timing
  state nor an event payload.
- Transaction control, connection liveness probes, schema introspection,
  lifecycle SQL, and raw `dbh`/`dbh_call` work are outside the observation
  boundary.
- Hook-failure warnings are emitted through a warning-safe path
  (`warn_safely`), so a fatal `__WARN__` handler cannot replace a query
  outcome, stop later hooks, or interrupt owned-handle cleanup.

### 5.7 Source resolution and convenience methods

`$con->source($in)` passes blessed `Role::Source` objects through, wraps
scalar refs as `LiteralSource`, and otherwise resolves either spelling
(Schema key or physical name) through the schema — a deferred name croaks
with a `load_tables` suggestion, an unknown name croaks, and `no_fatal`
returns undef.

`$con->handle(...)` constructs Handles of the configured default handle
class. Connection-level convenience methods (`all`, `one`, `first`, `any`,
`count`, `iterator`, `iterate`, `by_id`, `by_ids`, `insert`, `update`,
`delete`, `vivify`, `update_or_insert`, `find_or_insert`, `async`, `aside`,
`forked`) build a handle and delegate. `update_or_insert` delegates to the
Handle's `upsert`; `find_or_insert` delegates to the Handle method described in
§11.3. `Role::Handle` supplies the shared `any`/`handle` plumbing.

## 6. Dialects

### 6.1 The dialect contract

A `Dialect` instance is constructed per connection, bound to that
connection's handle, and rebuilt on reconnect so it never operates on a
dead handle. The `DB` holds the dialect **class**; the Connection holds the
**instance**. Dialects own all flavor-specific knowledge:

| Group | Members |
|---|---|
| Identity | `dialect_name`, `dbi_driver`, `db_version` (and MySQL-branch `db_vendor`). |
| DSN | `dsn`, database-name and socket field hooks. |
| Quoting and binds | `identifier_quote_char`, `identifier_name_separator`, `quote_binary_data`. |
| Feature flags | `supports_returning_insert`/`_update`/`_delete`, `supports_on_conflict`, `supports_writable_views`, `source_write_is_trigger_handled($source[, $operation])`, `source_affected_count_trustworthy($source[, $operation])`, `failed_call_ended_transaction_by_rollback(%params)`, `returning_reflects_write($source[, $operation])`, `supports_type`, `supports_json_operation`, `cas_count_reliable`, `nested_txn_mode`, `default_dbi_attributes`, `datetime_formatter`, `async_supported`, `async_cancel_supported`. |
| JSON rendering | Bind, path, and containment expression builders (consumed by the Internal producer, §10.5). |
| Upsert | Conflict-clause statement and the no-op assignment form. |
| Transactions | `start_txn`, `commit_txn`, `rollback_txn`, `reconcile_ended_txn`, `create_savepoint`, `commit_savepoint`, `rollback_savepoint`, `in_txn`. |
| Async | `async_prepare_args`, `async_ready`, `async_result`, `async_cancel`. |
| Errors | `error_category`, `db_exception`, `throw_db_exception`, and the single-call boundary `_dbi_call` (§18.3). |
| Live database | `_assert_database_selection`, specialized by PostgreSQL and the MySQL family. |
| Introspection | `build_schema_from_db` (full build), `table_catalog_from_db` (relation names plus build facts: at least `{db_name, type, is_temp}`, where `type` is the normalized `'table'`/`'view'` vocabulary), `build_table_subset_from_db` (replays the normal table-construction path over a caller-selected catalog subset — restricted loading never builds a second parallel schema), table/column/key/index builders, `triggers_for_table`, `column_write_effects_by_metadata`, affinity resolution, `clear_schema_cache` (drops only memoized introspection facts). |

Every dialect's relation catalog speaks one **normalized relation-type
vocabulary**: each entry's `type` is `'table'` or `'view'`, whatever the engine
calls it (`BASE TABLE`, `LOCAL TEMPORARY`, `TEMPORARY`, …), and the entry's
`is_temp` carries the temporariness the engine reports, wherever it reports it
(DuckDB spells a temporary view plain `VIEW` and records its temporariness only
in the catalog the relation lives in, so that column is read too). Catalog facts
are compared, forgotten, and remembered by `{db_name, type, is_temp}`
(§7.1, §7.9), so a flavor-specific vocabulary would silently never match.

`supports_writable_views` is graded rather than boolean: `'native'`
(PostgreSQL, MySQL family), `'trigger'` (SQLite needs an `INSTEAD OF` trigger
on the view), or false (DuckDB, and the conservative base default). It reports
only whether the flavor has any path; the database still decides each
individual view (§7.2).

`source_affected_count_trustworthy` is positive by default. For a requested
operation, PostgreSQL returns false for a visible view carrying a matching
`INSTEAD OF` trigger: the trigger may change base rows and then return no row,
making the statement report zero. Omitting the operation asks about any write
event. PostgreSQL also returns false for views while its trigger catalog has
not been read on the connection, since a catalog it has not read cannot prove
the trigger is absent. That covers both a failed catalog query and a session
whose search path resolves to no schemas, where there is nothing to query (the
failed query warns once per connection; an empty search path is silent).
Trigger metadata follows PostgreSQL's search-path visibility, so a hidden
same-named relation cannot grade the visible source, and trigger timing is
decoded independently of DBD::Pg's boolean-string mode. The capability affects
only classification of a zero CAS count; PostgreSQL's working `RETURNING` and
insert paths remain unchanged.

`nested_txn_mode` is the single decision point for transaction nesting:
`savepoint` (the base default), `join_doom_parent` (a joined logical child
whose failure after work dooms the root), or `unsupported` (nesting
rejected before SQL). §13.1.

A concrete subclass must implement its driver name, version probe, table,
key, column, and index builders, and its relation catalog; the base raises
for each. `returning_reflects_write` is false whenever the source
`mutates_on_write`, including an explicit assertion used when trigger metadata
is unavailable, which prevents the write from trusting `RETURNING` as a final
observation (§7.3).

### 6.2 Selection

The dialect class is chosen explicitly (`dialect 'Name'`, resolved under
`DBIx::QuickORM::Dialect::`, `+` for exact) or detected from the driver
name — an explicit driver, a DSN parse, or one throwaway handle when only a
`connect` callback exists. When a `MySQL` dialect instance is constructed,
its `init` probes the server (`@@version_comment`, `version()`,
`SHOW VARIABLES`) and **reblesses** itself into the matching
`MySQL::MariaDB`/`Percona`/`Community` subclass, re-running `init` for
validation; an unresolvable vendor warns and runs as base `MySQL`.

Before any application connect hook or schema introspection, PostgreSQL reads
`current_database()` and croaks if it differs from the asserted real
`db_name`. It cannot switch databases in-place. The MySQL family reads
`DATABASE()`: a different selection croaks; a NULL selection requires an
asserted real name, executes an identifier-quoted `USE`, and re-reads
`DATABASE()` to verify the result. The rule is applied to initial primary,
reconnect replacement, managed aside/fork, and public `aside_dbh` handles.
Private handles validate through their dialect clone without rerunning dialect
session setup. A synthetic Quick name is passed as no assertion, so it can
never become `USE quickorm`.

MySQL-family comparison is exact. The configured `db_name` must use the
spelling returned by `DATABASE()` because the server may normalize
database-name case. Selection assertion is unconditional and has no supported
opt-out, including for proxy or pooler sessions; those sessions must expose the
configured real database.

After validation, PostgreSQL `information_schema` catalog predicates use
`current_database()` and MySQL-family predicates use `DATABASE()`; configured
names are not bound into those predicates. Generated DML does not database-
qualify table names, so it always targets the live selection. The assertion
and live-scoped predicates therefore keep introspection and DML aligned on the
same physical database instead of allowing metadata from one database to
describe writes sent to another.

Live-scoped predicates are also defense in depth for callers constructing a
Dialect directly without a Connection: introspection still follows the
Dialect's actual handle rather than trusting separate configured identity.

### 6.3 Flavor notes

- **SQLite:** full RETURNING (requires `DBD::SQLite` 1.70+, the enforced
  minimum); no native async; standard savepoints, but transactions are
  issued as explicit SQL instead of through the driver's `begin_work`,
  which only defers `BEGIN` until the next ordinary statement and would
  let a savepoint own the engine transaction — and releasing the outermost
  savepoint of a savepoint-owned transaction commits it durably. `in_txn`
  therefore trusts the engine's own autocommit state for a transaction the
  dialect started, and DBI's flags otherwise, so an external transaction
  the driver has so far only recorded in its flags is still detected. One
  consequence is deliberate and worth stating: when SQLite itself discards
  the whole transaction (a `SELECT RAISE(ROLLBACK, ...)` trigger, an
  `... ON CONFLICT ROLLBACK` constraint, an `INSERT OR ROLLBACK`), the
  driver leaves DBI's flags claiming a transaction while the engine has
  none. When the transaction already intends to roll back, that exact
  alignment loss is reconciled by restoring the driver's flags, then warned
  and classified as a confirmed rollback: the original trigger/constraint
  error surfaces, and the Connection and Row epoch remain usable (§13.2).
  The same physical handle continues — its temporary tables, pragmas,
  attached databases and in-memory data all survive — while ordinary
  Connection use is blocked until the boundary finishes.
  Failure to reconcile the driver state leaves the outcome unknown and
  quarantines the Connection. If the body swallows the database error and
  instead reaches commit intent, the mismatch remains unknown and quarantines
  the Connection; false commits are never accepted. Statement-level rollbacks
  (`RAISE(ABORT)`, a plain `UNIQUE`) are unaffected. A failed transaction
  *start* is not affected either: the failure path restores the driver's
  flags, so a lock timeout stays an ordinary transient error on a usable
  Connection. A `COMMIT` or `ROLLBACK` the engine rejects also fails the
  boundary in either driver reporting mode, because the statement's own result
  is consulted alongside the exception, so §13.2's recovery and
  classification run instead of a rejected commit being confirmed. A plain
  `INTEGER PRIMARY KEY` column is a rowid alias and is marked identity even
  without `AUTOINCREMENT`; AUTOINCREMENT detection matches the column's own
  DDL, not unrelated `sqlite_master` rows. All metadata is keyed by
  `(is_temp, name)` because a temporary object shadows a same-named
  permanent one at the SQL level — QuickORM itself still refuses to shadow
  a loaded permanent relation with a temporary one (§7.10). Trigger
  discovery batches all triggers in one cached query per catalog.
- **PostgreSQL:** full RETURNING; full native async
  (`pg_async`/`pg_ready`/`pg_result`/`pg_cancel`); native `UUID`; `BYTEA`
  binary; enum types resolved through the dialect-native affinity catalog.
- **DuckDB:** embedded engine; full RETURNING on all DML; no native async;
  no SQL savepoints — `nested_txn_mode` is `join_doom_parent`, so nested
  ORM transactions **are** supported as joined logical children (§13.1).
  Generated columns are detected by parsing stored DDL for
  `GENERATED ALWAYS AS`. It tracks its own in-transaction flag, clearing it
  before issuing COMMIT/ROLLBACK so a rejected statement cannot wedge the
  flag. No triggers, so it always keeps the fast RETURNING path.
- **MySQL (base):** no RETURNING; async prepare/ready but no cancel; socket
  field differs by driver (`mysql_socket`/`mariadb_socket`).
- **MariaDB:** RETURNING on INSERT/DELETE but **not** UPDATE.
- **Percona / Community:** behave as base MySQL (validation only).

`DBIx::QuickDB` is test setup for ephemeral and non-default flavors, never
a runtime abstraction; the default SQLite path uses `DBD::SQLite` directly.

## 7. Schema model

### 7.1 The Schema object

A `Schema` holds `tables` — a hash from **authoritative Schema key** (§2.1)
to `Schema::Table`/`Schema::View` — plus:

| Attribute | Meaning |
|---|---|
| `row_class` | Default Row base for tables that do not name one. |
| `link_definitions` | Canonical retained direct-link definitions with origin sets (§7.5). |
| `restricted` | True when enumeration represents only an explicitly selected subset. |
| `deferred_tables` | Declared Table objects outside the loaded subset, cloned, keyed by their authoritative Schema keys. |
| `table_catalog` | Physical relation-name snapshot: existence and relation facts only, never column metadata. |
| `discovered_tables` | Relations found after the initial snapshot. |
| `pending_links` / `pending_links_by_endpoint` | Direct links waiting on a known but unloaded endpoint. |
| `table_name_map` | Accepted declared and physical spellings mapped to canonical Schema keys (`_remember_table_spelling`; sound because of the one-declaration invariant). |

Lookup surface:

- `tables` returns Table values; `_table_declarations` returns
  `[$schema_key, $table]` pairs (deferred merged under loaded; loaded wins
  at the same key). Lifecycle code iterates declarations, not values
  (§2.1).
- `table($name)` croaks, distinguishing a deferred declaration ("known but
  not loaded", naming the load call that would fix it) from an unknown
  name. `maybe_table($name)` is a plain key lookup returning undef.
  `table_is_deferred($name)` reports a known-but-unloaded declaration or
  catalog entry.
- `_canonical_table_spelling` resolves either spelling to the Schema key:
  loaded/deferred key wins as-is, then a declaration whose `db_name`
  matches, then the shared spelling map, then identity.
- `remove_table` is metadata-only; callers own source retirement and row
  invalidation (§7.8).
### 7.2 Table, View, Column

`Schema::Table` carries `name`/`db_name` (mutually defaulting), a hash of
`Column` objects keyed by ORM name, `primary_key` (+
`primary_key_override`), `unique` constraints keyed by sorted column key,
`indexes`, resolved `links`, `row_class`/autofill info, `is_temp`,
`mutates_on_write`, `has_triggers`, and `retired_reason`. Construction validates
the column-namespace rules (§2.4) and that primary-key columns exist and
are not `omit`-marked. `Schema::View` is a `Schema::Table` whose `is_view`
is true.

**Views are writable sources, and the database adjudicates.** A View keeps
`is_writable` true (§8.1), so `insert`/`upsert`/`update`/`delete`/`cas` build
and issue ordinary SQL against it. PostgreSQL and the MySQL family write a
simple view natively; SQLite writes a view only through an `INSTEAD OF`
trigger on it; DuckDB has no path at all. Whether one particular view accepts
one particular write is the engine's decision, reported as the engine's own
classified error (§18.3) — the ORM never preflights where a path exists, and
never replaces or wraps that error. The one exception is categorical: a write
through a View on a flavor whose `supports_writable_views` (§6.1) is false
croaks before SQL, naming the flavor, because that write can never succeed.
Write-readback and trust rules apply to a view exactly as to a table (§7.3,
§11.3): an introspected view usually has no primary key, so it is
not cachable, while a declared `primary_key` on a view makes it both cachable
and writable like any other source. A detected insert/update trigger makes the
whole View `mutates_on_write` unless an explicit false assertion wins (§7.3).

**Trigger-handled writes report nothing about what was stored.** Where the
flavor's `supports_writable_views` is `'trigger'`, the write a view accepts is
performed by an `INSTEAD OF` trigger, and the statement's own results describe
the pseudo-row it was handed: the affected-row count says nothing about the rows
the trigger stored, and `RETURNING` reflects neither generated identity nor
trigger-transformed values.
`Dialect::source_write_is_trigger_handled($source, $operation)` (§6.1) reports
that as explicit per-flavor and per-write-event metadata. PostgreSQL filters
its known `INSTEAD OF` triggers to the requested event so an unrelated trigger
does not distrust a natively handled view write; SQLite classifies every view
write as trigger-handled because a successful view write necessarily used a
matching `INSTEAD OF` trigger. Three rules follow: `returning_reflects_write`
is false regardless of any `mutates_on_write` assertion; a zero affected-row
count is reported as `unknown` rather than a confirmed loss (§11.4); and an
insert must carry a complete declared primary key in plain values the
completing refresh can use, croaking before SQL when a key field is missing or
carries literal SQL the database would compute, then completing as
write-plus-refresh in one internal transaction so a refresh failure cannot
leave a committed write behind (§11.3).

Field lists (`fields_to_fetch`/`fields_to_omit`/`fields_list_all`) are
ordered by each column's `order` slot so generated SELECT/RETURNING column
order is deterministic. Source field methods accept either column spelling;
`field_db_name`/`field_orm_name` are idempotent and pass unknown names
through. Each source caches `source_has_aliases` (true only when some
column's ORM name differs from its db name; a join ORs its components), and
both the outbound and per-row inbound translations short-circuit when it is
false, so an alias-free schema pays nothing.

**Merge (declared over introspected).** The declared side supplies ORM
column names; introspected columns (keyed by db name) are re-keyed db→orm
by matching `db_name` (collisions croak); unique constraints, indexes, and
primary keys are retranslated to ORM names. Before merging,
`Schema::merge` re-keys introspected tables (`_rekey_tables`) so a declared
table that renames a physical table collapses with its introspected twin
into one source; a declared `db_name` pointing at a *different* real
introspected table croaks. Primary keys merge with one-sided wins,
identical passes, and conflict croaks naming both keys unless the
declaration set `primary_key_override` (declarative surface:
`primary_key({override => 1}, @cols)`), in which case the declaration wins.

**Retirement.** `_retire($reason)` marks the Table permanently;
`_assert_source_active` croaks with the stored reason on any later use for
naming or link resolution. A retired source never becomes usable again, and
existing Rows/Handles never migrate to a later Table object with the same
name (§7.8).

`Schema::Table::Column` carries `name`/`db_name` (mutually defaulting),
`order` (required), `omit`, `nullable`, `identity`, `generated`,
`fills_on_insert`, `affinity`, `type`, `sql_type`, `sql_default`, `perl_default`,
`perl_on_update`.
`sql_type` is the concrete database declaration (for example `BINARY(16)` or
`timestamp(6)`), independent of the semantic Type handler. A scalar-ref Type
supplies it unless the direct Column constructor received a `sql_type` key;
supplying that key with undef records honestly unknown metadata and suppresses
derivation. Defined `perl_on_update` metadata must also be a coderef and is
rejected on a database-generated Column, which QuickORM cannot write. The
schema DSL drops `meta(sql_type => undef)` as absent before
Column construction, so a scalar-ref Type still supplies the declaration on
that path. Defined `perl_default` metadata must be a coderef. A column
type is a scalar-ref raw SQL type name or a type class/object satisfying
`Role::Type` and declaring itself valid as a column type (§14.3). Affinity
derives lazily from the type and dialect, is cached, and croaks when
underivable. `generated` columns (stored/virtual `GENERATED ALWAYS AS`)
participate in fetches and RETURNING but are never writable: the Handle
silently drops them from write data (§11.3) and the Row `field` setter and
`update` croak.

Introspection preserves the fullest stable declaration each catalog exposes:
SQLite and DuckDB keep the unstripped declared type, the MySQL family prefers
`COLUMN_TYPE` and falls back to `DATA_TYPE`, and PostgreSQL records `udt_name`
(which does not include timestamp precision). Normalized Type and affinity
lookup metadata remains separate.

### 7.3 Database write effects and trusted observations

The metadata records two direct operational effects:

- Column `fills_on_insert` means an omitted final insert field may receive a
  database value. Identity, generated, and real server-default columns derive
  true. A bare `NULL` default is not real.
- Table `mutates_on_write` means submitted or previously stored
  non-primary-key values cannot prove the final stored row after a write.
  Generated columns, database-side `ON UPDATE`, and detected insert/update
  triggers derive true for the whole Table.

`column_write_effects_by_metadata` is the one classifier for column catalog
signals and returns only those two effects; no cause flags are persisted.
Generated sets both, identity/default sets `fills_on_insert` only, and
database-side `ON UPDATE` sets `mutates_on_write` only. A view column's default
is ignored because engines may copy or invent an underlying default there.
User-provided true or false values win over introspection through clone/merge
and autofill hooks.

Trigger bodies are arbitrary code. QuickORM deliberately does not parse
assignments or guess individual affected Columns. Every insert/update trigger
reported by PostgreSQL, the MySQL family, or SQLite records factual
`has_triggers` metadata and derives Table `mutates_on_write`; dialects retaining
the base `triggers_for_table` report none. A dialect must classify every event
its catalog can report, because a trigger reported without a classifiable event
counts as a write trigger: an unrecognized trigger is uncertainty, not evidence
that it only deletes or truncates. Trigger lookup uses the physical
relation identity rather than its ORM name. SQLite classifies the target
relation's catalog independently from the catalog containing the trigger
definition because a TEMP trigger may target a permanent Table; an
unqualified TEMP target that SQLite does not identify precisely is applied to
both catalogs conservatively. Its comment-aware event parser accepts SQLite's
valid omitted timing clause as well as explicit `BEFORE`, `AFTER`, and
`INSTEAD OF` forms, every SQLite-compatible quoted identifier form, and
non-ASCII characters in unquoted identifiers. A permanent trigger cannot
affect a same-named shadowing temporary Table. Trigger/Table association folds
ASCII case as SQLite does while preserving non-ASCII name distinctions.
Explicit `mutates_on_write => 0` asserts that a known ordinary trigger does not
alter the written row. It does not erase `has_triggers`. A known PostgreSQL
`INSTEAD OF` trigger remains trigger-handled for its declared write event under
that assertion: its `RETURNING` pseudo-row and affected count do not prove the
stored base row, and insert identity guards still apply to an INSERT trigger.

Omission for `fills_on_insert` is decided from the final insert payload after
relationship values, `perl_default`, and generated-field filtering. Key
existence is authoritative for writable fields: explicit `undef` is supplied
SQL NULL, while supplied generated fields are removed before SQL. An omitted
fillable non-primary-key field is published only from trusted `RETURNING` or a
follow-up `SELECT`; otherwise it remains or becomes absent from stored state.
Ordinary insert/upsert does not add every fillable field to `RETURNING` or
force immediate reads. The explicit `insert_and_refresh` and
`upsert_and_refresh` variants, and a Handle with public `auto_refresh` enabled,
are the exceptions: they request every source field regardless of the Handle
projection and complete from trusted `RETURNING`, a synchronous follow-up
fetch, or deferred materialization. These refresh paths require a primary key;
a primary-key-free source returns only a detached snapshot and rejects an
explicit or automatic refresh.
Primary-key identity acquisition remains separate and a fillable marker never
clears or relocates a key.

Database triggers and other server-side machinery must not rewrite a primary
key after insert, upsert, or update unless that exact write path receives the
final key through a trusted observation. `mutates_on_write` governs
non-primary-key trust and does not imply a defensive identity lookup. QuickORM
does not pay for a confirmation query on every such write; violating this
unsupported-schema restriction may leave a Row associated with the old key
until a later refresh finds that identity missing and invalidates it.

When `mutates_on_write` is false, a submitted plain value remains trusted only
when the SQL producer proves the exact sent assignment (`write_assignment =>
1`) or a trusted database observation returns it. A literal SQL expression is
always unknown because the expression is not its database result. When
`mutates_on_write` is true, only a trusted database observation may repopulate
non-primary-key stored state; without one every such field is explicitly
cleared from affected cached Rows (`stored_clear`, §12.2), including Row-bound,
cached bulk, async/forked, CAS, and upsert completion. `omit` remains
selection-only metadata and has no write-trust effect.

`RETURNING` is computed before AFTER triggers run on every engine that supports
it. `Dialect::returning_reflects_write($source)` is therefore false whenever
`mutates_on_write` is true, whether derived or explicitly declared because
introspection cannot see the database behavior. Explicit false asserts that
ordinary database behavior does not alter the written row and permits trust.
It is always false for an INSTEAD-OF-trigger-handled source because that result
describes a pseudo-row, not the stored base row.

### 7.4 Introspection and Autofill

`Schema::Autofill` holds the SQL-type→type-class map, per-affinity matcher
callbacks, the hook pipeline, and nested `skip` rules. The introspected schema
is merged with the declared schema; the
declared side wins on explicit conflict (§7.2).

**Hooks form a pipeline** at fixed points: `tables`, `pre_table`, `table`,
`post_table`, `columns`, `pre_column`, `column`, `post_column`,
`primary_key`, `unique_keys`, `index`, `indexes`, `links`,
`field_accessor`, `link_accessor`. Each hook threads one seed value through
its registered callbacks in order — each callback receives the previous
callback's result.

**Autotyping:** scalar-ref SQL type names resolve through the registered
type map (exact, then uc, then lc); only on a miss, the per-affinity
matcher callbacks run (first truthy result wins). A resolved type is
re-validated as a column type and overrides the introspected affinity. An
exact SQL type always beats a name-based matcher; matchers are scoped to
one affinity.

**Autorow generation** creates row classes and accessors in two phases: a
**plan** phase validates the complete batch against a candidate Schema
without touching any package or claim registry; an **install** phase
commits a fully validated plan atomically. Rules:

- An accessor the Row class already provides or inherits is left alone (a
  skipped relationship stays reachable through `follow`/`obtain`).
- Collisions croak at build time naming both claimants and are never
  auto-disambiguated or silently dropped: column vs column, link vs column,
  link vs link, and an accessor that an already-published generated
  subclass would mask (`Plugin::Factory->assert_method_growth`, §15.4). The
  remedy is an explicit alias or a naming hook.
- `P` and `RAW` are reserved and cannot be generated.
- Lowercase native Row method names are not reserved. Inherited methods such
  as `touch` and `touch_cas` prevent default same-named accessor generation;
  the field remains available through `field($name)`, and skipped
  relationships remain available through the generic link APIs. A same-named
  accessor supplied by a Row class instead masks the native method. Prefer an
  explicit `autoname` alias for either confusing interface; a caller may reach
  the native operation as `$row->DBIx::QuickORM::Row::touch()` or
  `$row->DBIx::QuickORM::Row::touch_cas($input)`.
- Row classes derive from the table name (underscore segments,
  `ucfirst(lc)` each) under the autorow base namespace. An existing class
  on disk is loaded and used; only a "not found in `@INC`" failure falls
  through to autovivification — a genuine compile error rethrows.
- Link accessors default to the target table name (unique links) or its
  plural (non-unique).
- A generated relationship accessor resolves the current `Link` by its full
  two-sided relationship signature at call time rather than closing over an
  instance (§7.5).

### 7.5 Links

Link knowledge is retained in two forms:

- **Link definitions** — durable normalized facts (declared tuples or
  concrete directional definitions), each with an `origins` set recording
  which declaration contributed it (a distinguished origin marks
  application declarations). Definitions survive schema mutation and are
  exactly deduplicated, combining origin sets.
- **Resolved `Link` objects** — directional (`local_table`,
  `local_columns`, `other_table`, `other_columns`, `unique`, `aliases`),
  rebuilt from definitions whenever the source set changes
  (`_rebuild_links`). Two links describing the same relationship merge,
  unioning aliases/provenance and OR-ing uniqueness.

Contracts:

- **Link endpoints, definition keys, origin tracking, and `local_name` are
  authoritative Schema keys** (§2.1) — never `Table->name`. Join component
  addressing shares this rule (§11.6). Falsey Schema keys are fully usable
  as link endpoints; endpoint validity checks are defined-ness checks
  (§2.2). Where a Schema-aware `Link::parse` must infer a local endpoint,
  it recovers the key through the Schema's authoritative mapping (or
  requires an explicit `local_table`); it must not copy `$source->name`.
- The full two-sided relationship signature — `(local_table, other_table,
  local column key, other column key)` — identifies a link. Distinct
  foreign keys are never collapsed merely because their local columns
  match.
- Generated accessors and traversal re-resolve the current Link at call
  time by alias or full signature, so schema mutation cannot leave a stale
  Link object in a closure.
- In a restricted schema, a definition whose endpoints are known but
  unloaded is **deferred** (indexed by canonical missing endpoint), not an
  error. A strict rebuild (used by `load_all`) croaks listing unresolved
  endpoints.
- Ambiguous lookups croak with a listing. `resolve_link` (from
  `Role::Linked`) accepts a `Link`, a spec hash/array, or a
  name/alias/table/column lookup; on a miss it may trigger exactly one
  bounded traversal load (§7.7) and retries once.

### 7.6 Restricted initial introspection

`only_tables` restricts the initial autofill scope. Available in the DSL
(`only_tables`; `no_tables` is the explicit empty spelling), on `quick()`,
on the ORM, and per-connect. Selectors are exact names or `qr//` patterns;
a lone `undef` or `'*'` means unrestricted; mixing those with real
selectors croaks; an empty list loads nothing.

Restricted construction:

1. Take one physical relation-catalog snapshot (names and relation facts
   only).
2. Resolve exact and pattern selectors against one shared spelling map
   covering both physical names and declared Schema keys. An exact unknown
   or autoskipped name croaks; a pattern may match nothing and silently
   skips autoskipped relations. Exact names absent from the snapshot are
   probed live, so newly created permanent or session-local relations can
   be selected.
3. Introspect only the selected relations, merge the selected declarations
   over them under their authoritative keys, and retain unselected
   declarations as deferred clones under their authoritative keys.
4. Retain the catalog, the spelling map, unresolved direct-link facts, and
   pending endpoints.

A restricted schema retains relation facts only — never column metadata
for an unloaded relation. Every relation kind treated as a table
participates, including views and dialect-visible temporary tables/views.
Dialects push the subset into fixed metadata sweeps where practical; the
contract promises omission of excluded Table construction, autofill hooks,
link resolution, and validation, not a universal query-count reduction.

Restricted schemas are intended mainly for utility scripts and focused
tests; eager introspection remains preferable for long-lived processes
because it validates the full schema up front.

### 7.7 Additive growth

Schema lifecycle is connection-local and additive.

- `load_tables(@names_or_patterns)` — exact or pattern loading. Exact names
  accept either spelling; names absent from the retained snapshot are
  probed live (newly created tables, views, temporary relations). Patterns
  expand only the retained initial catalog. Already-loaded names are
  idempotent. Exact loading preserves declaration identity: introspection
  is selected by physical `db_name`, merged with the pristine declaration,
  and installed under the declaration's authoritative Schema key.
- `load_all` — loads every remaining non-autoskipped catalog relation,
  requires every direct link to resolve (strict), and makes the schema
  unrestricted. A failure retains restricted state for a later retry.
- Loading never recursively expands a relationship closure.

Loading is **plan-then-publish**: prepared Tables are installed into a
clone of the live schema, links are rebuilt, and the complete autorow batch
is validated there; only after the whole batch validates does the live
Schema change and accessors install.

`autoload_links` permits **one bounded** additional load at the direct-link
resolution chokepoint: when a relationship lookup fails and exactly one
catalog-known deferred endpoint matches, that one target is loaded and the
lookup retried once. It defaults on for restricted connections and off
otherwise, is configurable per ORM and per connection, never probes an
arbitrary unknown spelling, and never loads a closure. An exact autoskipped
target fails explicitly.

### 7.8 Unload, retirement, and transaction-local sources

`unload_tables(@exact_names)` removes connection-local metadata without
DDL. Retirement is **structural**, not a transaction effect:

- The exact old Table object is retired permanently (`retired_reason`);
  every live RowScope purges its identities for that source in one
  non-scoped operation and invalidates retained Rows — a rollback cannot
  resurrect them (§12.4).
- The retirement batch is preflighted in full (link rebuild + autorow
  plans against a candidate Schema) before any live Table is removed.
- Retirement items carry the declaration's authoritative Schema key through
  filtering, the seen-set, diagnostics, Schema removal, deferral, and
  spelling maps (§2.1).
- A retired relation whose application declaration still exists is
  re-retained as a **deferred declaration under its authoritative key**, so
  a later exact load reinstalls it under that same key. Dropped
  source-owned link origins re-retain application-declared definitions.
- Unloading makes the schema restricted if it was not already. It does not
  remove package-global autorow methods already published; unload + load is
  not a hot-refresh mechanism.

Inside an ORM-managed transaction:

- Pattern loading, `load_all`, and unloading a pre-existing source are
  prohibited. One exact missing source may be loaded additively.
- Each transaction-local load records its policy — `explicit` (direct
  `load_tables`) or `traversal` (bounded autoload). The first policy
  recorded for a name wins; savepoint commit promotes it to the parent.
- An `explicit` load is retired at outer completion whether the transaction
  commits or rolls back. A `traversal` load survives outer commit (it may
  have returned Rows) but is retired on rollback.
- Rollback also discards post-snapshot discovery facts and source-owned
  link facts learned only inside the failed boundary. Successful completion
  retains database-learned relationships as deferred facts.
- A post-boundary bookkeeping failure reports the already-confirmed
  database outcome; it never implies the database operation failed.

### 7.9 Reconnect schema cleanup

In-place reconnect preserves ordinary initial permanent metadata and
conservatively retires connection-local facts: every dialect-identified
temporary source, every relation discovered after the initial snapshot, and
temporary catalog entries (so later exact loading probes the new session).

Cleanup enumerates **declaration pairs** and identifies each retired entry
by its authoritative Schema key — the key governs the retirement item, the
seen-set, the diagnostic, Schema removal, origin dropping, and re-deferral
(§2.1). After reconnect, for each retired connection-local declaration:

1. the old source object is retired;
2. its authoritative key is no longer loaded, and is reported deferred when
   an application declaration for it survives (a purely introspected relation
   has no declaration to defer, so its name simply becomes unknown);
3. the Table object's independent `name` has not been substituted as a
   Schema key; and
4. an exact `load_tables` on the authoritative key installs the recreated
   relation back under that key (once the connect callback or application
   has recreated it).

Surviving application declarations remain deferred facts; they make the
Schema restricted only when a surviving relationship needs the missing
endpoint. An unlinked session-local retirement does not make an otherwise
eager Schema restricted; only a successful `load_all` clears restricted
state. ORM-level reconnect instead creates a new Connection from the ORM's
configured initial restriction. Catalog reads use the primary handle and
inherit the database's own transaction-visibility rules.

### 7.10 Negative guarantees

- **No hot metadata reload.** Metadata for an already-loaded relation is
  never replaced in place, automatically or explicitly. There is no
  `reload_table`/`reload_tables`. Schema changes normally accompany
  application-code changes and a process restart; migration scripts
  reconnect.
- **Temporary relations do not shadow loaded permanent relations.** Use
  distinct names.
- **Unload is not scoped invalidation.** Retirement is structural; rollback
  cannot resurrect a removed source.
- **Loading never walks the relationship closure.**

## 8. Sources

### 8.1 `Role::Source`

Anything a query can run against consumes `Role::Source`. Required
methods: `source_orm_name` (abstract kind or display name — never a Schema
lookup key, §2.1), `row_class`, `primary_key`, `field_type`,
`field_affinity`, `has_field`, `field_db_name`/`field_orm_name`
(idempotent; unknown names pass through), `field_is_generated`,
`source_has_aliases`, and the ordered `fields_to_fetch` / `fields_to_omit`
/ `fields_list_all`.

Provided: `cachable` (true when the source has a primary key);
`is_writable` (default true; joins, literal sources, and derived Handles
override to false so writes croak clearly before statement construction —
views deliberately do not override, because engines do support writing to
them, §7.2);
`row_source` (the exact source object materialized Rows carry; defaults to
self — §8.5); `field_sql_type` (concrete declaration metadata, default undef
so opaque sources remain honestly unknown); `retired_reason` /
`_assert_source_active` (retirement seam,
§7.2); and `_projection($fields, $dialect)` (describe the selection
without rendering SQL; the default preserves expressions in order and
marks the shape opaque).

The role deliberately does **not** require one rendered SQL moniker.
Producers distinguish the structural shapes themselves: a table/view
exposes `source_db_moniker` (a database identifier); a Join exposes ordered
components/aliases/kinds/links; a LiteralSource exposes trusted text and
placement facts; a Handle exposes its inner builder arguments and
`subquery_alias`.

### 8.2 Join

A `Join` gives each component an ordered generated alias (`a`, `b`, …).
The first component is the primary source. `join`/`left_join`/
`right_join`/`inner_join`/`full_join`/`cross_join` each return a **clone**
with the new component added (alias lists deep-copied); a Join is never
mutated in place. Only Table and Join sources may be joined; literal and
derived sources are rejected. `'from:link'` strings and resolved Links
describe the ON condition; a link-less `cross_join` takes `table =>`
instead. Join component addressing (construction and lookup) uses
authoritative Schema keys (§2.1), and falsey keys are accepted (§2.2).

Field protos are `alias.field` (first-dot split) or a bare field that must
be unique across components (ambiguity croaks with a qualification hint);
aliased column names translate per component. `fields_to_fetch` returns
structural `alias.field` names; `fields_list_all` croaks (a join has no
meaningful "everything"). A join has no primary key, is not cachable, and
is not writable. A self-join has distinct component aliases even when
source objects repeat. `fracture(\%row)` splits a flat fetched row into
per-alias pieces (dropping all-NULL outer components), each carrying its
source, data, alias, and link.

### 8.3 LiteralSource

A trusted raw-SQL source: `sql`, `complete_statement` (full statement to be
wrapped as a derived table; the `subquery` shorthand sets it), and `alias`
as separate structural facts. The source never interpolates its alias —
capable producers quote it as an identifier. It carries no schema metadata:
no fields (`has_field` is false for every name), no primary key, no Row
class, not cachable, `fields_to_fetch` is `['*']`, opaque projection.

### 8.4 Handle as a derived source

A Handle consumes `Role::Source`, so passing one where a source is expected
embeds it as a derived table (`(<inner query>) AS <alias>`). Its ORM name
is its `subquery_alias` (default `subquery`); it is never writable and has
no primary key. With a complete inner Projection it exposes exact ordered
output names, types, affinities, and concrete SQL types; field probes reject
absent outputs and `omit()` is legal. A literal or computed output makes the
shape incomplete: the source keeps the conservative `['*']` list, accepts any
field probe, rejects `omit()`, and answers type, affinity, and concrete SQL
declaration by asking the inner source about the name — a name the inner source
knows keeps that column's metadata, and one it does not know comes back
untyped, with the default `string` affinity and unknown SQL type. A computed
output is therefore untyped unless its label reuses an inner column's name, in
which case it inherits that column's type, affinity, and concrete SQL
declaration; label computed outputs with names no inner column carries. The
inner Handle must use the exact same connection-owned producer instance as the
consuming builder;
cross-producer and cross-connection embedding croak (§10.4). Unlike
`$con->source`, `handle()` does not accept a scalar reference — build the
`LiteralSource` first.

### 8.5 Query source versus Row source

Every source has `row_source`, defaulting to itself.

- The **query source** owns SQL generation, writability, the Projection,
  and diagnostics.
- The **Row source** owns Row class selection, field types, RowScope
  identity, and cache placement.

A distinct Row source is accepted only when a complete compatible
Projection proves the mapping (§9.3). Row-bound operations always require
exact source-object identity; equal display names are diagnostic text,
never identity.

## 9. Projection

### 9.1 The object

`DBIx::QuickORM::Projection` is an immutable internal value object — one
class, not a public hierarchy, and not a producer-neutral SQL AST. It owns
ordered records with per-aspect knowledge (`name`, `source`,
`source_field`, `expression`, `type`, `affinity`, `sql_type`, `computed`), exact
known-name lookup, and complete/incomplete shape state. Duplicate output
names croak; a record without a `name` is opaque and makes the shape
non-enumerable; a projection claiming completeness with an unnamed output
croaks. `Projection->opaque($fields)` builds an incomplete projection
retaining an ordered field list or one non-array producer-language value.

### 9.2 Construction and consumption

The Handle owns the Projection for its selected fields and supplies it
**only on SELECT-shaped producer requests**. It is not part of the
execution envelope and retains no Row, statement handle, transaction, or
bind value.

- A table/view describes known columns with physical expressions and
  ORM-facing output names; anything unrecognized is opaque.
- A join describes known fields as qualified component expressions with
  stable `alias.orm_field` output names.
- A derived Handle maps outer references onto the inner projection's
  records, rejecting an absent output when the inner shape is complete.
- Any other source is opaque by default.

Projection-aware producers (§10.6) render known fields from physical
expressions with stable ORM-facing aliases; recognized `order_by` fields
use qualified physical expressions so a result alias cannot capture a
different source field. Fetch-time key translation (`qorm_row_to_orm`)
remains an **idempotent compatibility path** for narrow/custom producers
and drivers returning physical labels, and it also accepts the stable
labels projection-aware producers emit. `INSERT`/`UPDATE … RETURNING` are
outside the SELECT-only projection contract and use physical labels plus
fetch-time translation.

Derived-query bind specifications retain the inner source as private
metadata when embedded, so an inner typed condition deflates against its
own source even when the outer shape does not expose that field.

### 9.3 Projections and Row identity safety

The Projection authorizes Row materialization. The effective Row source
and the identity-completeness fact are carried explicitly on every
statement handle, so sync, iterator, async, aside, and forked
materialization never infer Row identity from a producer-owned envelope.

Rules, uniform for every source including the ordinary same-object case:

- A **complete** projection whose outputs are all unambiguous Row-source
  ORM names, with type metadata that agrees (same string or same type
  object by identity), affinity metadata that agrees exactly, and concrete
  SQL types that agree exactly when both sides know them, may
  materialize canonical Rows — including for a distinct Row source.
  Same-spelled source names never establish compatibility. When query
  source and Row source are the same exact object, the cross-source
  field/type/storage compatibility check is intrinsically satisfied; the
  projection-completeness and primary-key rules below still apply.
- Cross-source affinity and SQL-type checks default on and run once during
  materialization preflight, not per Row. The
  `check_row_source_storage` immucessor may disable the complete storage block,
  including missing metadata lookups, when the caller knows the query
  representation is safe for the Row source's Type. This whole-Handle escape
  does not bypass field mapping or Type identity, normalize values, rewrite SQL
  predicates, or suppress bind-time affinity lookup.
- An **unbound** Row-returning SELECT whose complete projection omits any
  effective-Row-source primary-key field is rejected **before execution**
  (unless `data_only`).
- A **Row-bound** partial fetch may use the identity the Row already
  carries (§11.5); its stored observation is exactly the projected fields
  plus the established primary key — unrelated omitted fields are not
  retained as though fetched.
- A genuinely **opaque** projection forces detached snapshots, so a
  coincidentally returned primary-key-looking value cannot create a false
  identity-map entry.
- **Data-only** and no-row operations carry no Row identity at all.

## 10. SQL producer boundary

### 10.1 The contract and the envelope

QuickORM does not own the caller's condition language. A Handle passes
`where`, `order_by`, and `fields` to the selected producer without
interpreting them; the producer parses, renders, or rejects them. QuickORM
owns and passes structurally: the source, mandatory criteria (§10.2),
limit, offset, distinct, the Projection (SELECT-shaped requests only), and
operation semantics (insert/update data, upsert-only `conflict_update`
assignments, `returning` field lists, a count identity).

The ORM dispatches operations by name as `qorm_<operation>`: `select`,
`insert`, `update`, `delete`, `upsert`, `count`. `qorm_where` builds a
standalone condition envelope for callers; `qorm_and`/`qorm_or` compose
two condition values in the producer's own language. The base role
supplies **croaking defaults** for all nine operation methods, so an
unimplemented operation fails with a clear "does not support" message. The
role declares no `requires` and supplies no constructor; capability is
carried by focused sub-roles.

`group_by` and `having` are rejected at every maintained public producer
operation that implements them rather than being silently discarded. The five
core operations retain their producer-local diagnostic families. The reusable
COUNT and UPSERT roles use one shared "is not currently supported" family in
Internal, SQLAbstractPlus, and LiteralSQL; narrow SQLAbstract rejects those two
operations before inspecting clauses. Direct calls to the imported Internal
engine remain outside this public producer contract.

The execution envelope is the single return shape:

```
{ statement => $plain_scalar_sql,
  bind      => [ {param => 1, value => ..., type => ..., field => ..., bind_args => [...]}, ... ],
  source    => $source }
```

Producers return **fresh, exclusively owned** outer, bind, and bind-spec
containers on every invocation; QuickORM may annotate them during
execution and does not copy or validate them on the normal path (§10.7).
Bind positions are unique positive integers. Bind-array order is not semantic;
`param` identifies the DBI placeholder position. Unknown envelope and bind
keys survive transport. The key `sent_value` is reserved for QuickORM's
post-execution bookkeeping and may not appear in a returned bind.
Operations may extend the envelope — `count` attaches its result column's
name.

Bind `type` values are a closed set: `field` (deflate through the source
field's type or affinity), `raw` (already database form), `untyped`,
`limit`, `offset`, or absent (bind as-is). Deflation happens at execution
time in the Handle — a per-value type object on the bind wins, else the
column's type, else the value passes through (§14.4). The bind layer
records the exact value it sent as `sent_value`. A producer-supplied
`write_assignment => 1` says that this bind is the complete plain value
assigned to its `field`; only such binds become stored observations. Repeated
marked assignments for one field prove a stored observation only when their
exact database-format scalar values agree. Differing values or any referential
repetition are unobserved because a conditional statement may execute either
assignment. Predicate and expression binds omit the marker even when `field`
supplies Type/affinity metadata. A custom producer which omits assignment
provenance does not cause QuickORM to publish application-form input as raw
state: unproven non-key fields are cleared for lazy readback, while a changed
or supplied primary key requires an exact marked assignment or a trusted
database-returned identity.
The exact marker `guard_observation => 1` identifies the bind for a necessarily-true
CAS guard equality. A successful CAS uses that bind's database-format
`sent_value` when retaining the value the WHERE clause proved and when deciding
whether a typed assignment advances that guard. If a custom producer analyzes
an ordinary guard without supplying exact bind provenance, QuickORM does not
re-deflate and invent an observation: it warns conservatively when advancement
cannot be proved and clears an untouched guarded field for lazy readback. An
ordinary `undef` equality is itself an exact SQL `IS NULL` observation and
needs no bind marker.
The bind layer appends the dialect's binary bind
argument when the field's affinity is `binary` and the producer supplied
no explicit `bind_args`.

What the producer must NOT own: no Row knowledge (Row source, identity
provability, and identity snapshots travel on the statement handle outside
the envelope); no bind-value execution; and guard analysis
(`qorm_analyze_guard`) is advisory only — it may report necessarily-true
equalities but never changes the SQL sent.

### 10.2 Mandatory criteria

QuickORM-owned equality constraints — Row identity criteria and frozen
relationship keys — are carried separately from `where` as immutable
`SQLBuilder::Criteria` and are never expressed in the producer's condition
language. The producer must render all of them conjoined with the opaque
condition by an outermost `AND`; a producer that cannot must croak rather
than ignore them (the base role provides a uniform assertion helper,
`qorm_assert_no_criteria`). Row identity and relationship correctness
therefore never depend on inspecting a producer's language.

### 10.3 Capabilities

`qorm_capabilities` returns a fresh set of feature names;
`qorm_supports($name)` checks one. Capability reporting is advisory and
diagnostic — the Handle does not preflight against it; unsupported
operations fail at call time through the croaking defaults, role guards, or
the dialect. JSON capability reporting is the only place a producer's
advertisement depends on the dialect.

### 10.4 Selection, ownership, and rebinding

Per-Handle selection precedence:

1. an explicit `$h->sql_builder(...)`;
2. a producer **advertised** by a top-level blessed language value in
   `where`/`order_by`/`fields` (the value is not traversed; only its own
   advertisement is consulted; conflicting advertisements croak);
3. the connection default (`Internal` unless configured).

A structured literal embedded in insert/update/conflict-update data may select
its owning producer only when the Handle would otherwise use the connection
default.
`and`/`or` follow the same advertisement rule.

Producers are **connection-owned and query-stateless**. Class names resolve
under `DBIx::QuickORM::SQLBuilder::` (`+` for exact), must consume the
producer role, and are instantiated once per class per connection and
cached. An instance is adopted only after binding to that connection's
dialect and owner token; an instance owned by another connection or bound
to a stale dialect is rejected. Bound instances are tracked weakly;
builders never retain a strong connection reference. A derived source
requires exact instance identity between inner and outer Handles.

Reconnect rebinds every live producer instance to the rebuilt dialect
inside the guarded transition (§5.4). Rebinding re-derives
dialect-dependent quoting for whatever was not explicitly
constructor-supplied. The per-class cache is deliberately not cleared, so
literal expressions retaining their owning producer survive a reconnect; a
producer still bound to a stale dialect is rejected on next use.

An ORM-level blessed default is a prototype: each connection receives a
copy — unbound, plain data recursively isolated, blessed values shared
(shared values must be immutable unless the producer's connection-copy hook
isolates them).

### 10.5 The producer family

| Producer | Contract |
|---|---|
| **`Internal`** (default) | Maintained in-tree engine derived from SQL::Abstract 2.000001 (exact source/license provenance, upstream core tests, and differential fixtures retained) with ExtraClauses full-statement structures built in, plus the QuickORM extension, projection, literal-expression, and semantic-JSON roles. Compatibility is deliberately limited to documented SQL::Abstract core construction/condition/ordering/quoting/CRUD/value/bind behavior; external SQLA plugins, lazy statement parts, DBIx::Class-private integration, 1.x subclass-hook rewiring, and undocumented object layout are excluded and tested as such. Dispatch tables are private, not an extension API. Owns semantic JSON values/extraction/text-extraction/path-existence — dialects render those nodes or reject them before SQL is returned; JSON path steps distinguish `{key => "0"}` from `{index => 0}` with digit-only shorthand meaning index; containment is enabled only where fixtures establish compatible native semantics. Builds conflict targets, conflict assignments, and RETURNING through its full-statement structures (structural upsert; key-only inserts get a no-op assignment so RETURNING still yields a row). |
| **`SQLAbstractPlus`** | The external SQL::Abstract engine plus the same QuickORM extension and projection roles. The migration choice for existing SQL::Abstract users. |
| **`SQLAbstract`** (narrow) | Native SQL::Abstract condition/ordering for single-table CRUD only. Asserts a plain table source; rejects limit/offset/distinct, literal writes, structural sources, count, upsert, and projection rendering — deliberately, so future native SQL::Abstract capabilities can be adopted without changing SQLAbstractPlus semantics. Siblings with SQLAbstractPlus over a private adapter. |
| **`LiteralSQL`** | Trusted-fragment producer. Caller SQL is never parsed, rewritten, or identifier-translated; placeholder types are never inferred; no injection protection exists for trusted text. Structural writes translate and quote identifiers mechanically; conditions remain trusted text. Composition preserves structured bind provenance so raw values are never reclassified. Supports the structural/derived/count/upsert/literal-expression extensions but deliberately not projections (opaque result shapes) and returns no CAS guard analysis. |

All four maintained producers reject grouping clauses for their public core
operations. Internal, SQLAbstractPlus, and LiteralSQL also reject them at
COUNT/UPSERT entry; narrow SQLAbstract has no such extension entry points.
These SELECT guards are deliberate placeholders: future aggregate work may
replace the three SELECT guards only when it implements the producer,
Projection, and result-shape contracts. Non-SELECT guards remain.

Reusable feature roles implement structural Join/LiteralSource rendering,
same-producer derived Handles, generated SELECT projections, semantic
count, and dialect-assisted upsert (the upsert role may extend an insert
envelope for producers whose contract is mechanical composition). A custom
producer may consume all, a subset, implement equivalents, or croak.

### 10.6 Projection rendering and fetch translation

Producers composing the projection role (Internal, SQLAbstractPlus) render
each known projection record from its physical expression with a stable
ORM-facing alias whenever qualification or renaming requires one; joined
outputs get `alias.orm_field` labels; derived sources qualify with the
subquery alias; opaque records pass through in producer language. Every
fetch then passes through `qorm_row_to_orm` — an idempotent db→ORM key
translation (skipped when the source has no aliases; a collision croaks
rather than dropping a value).

### 10.7 Debug validation

Envelope validation is controlled by the immutable per-Connection `debug`
boolean (§4.5) and is **observational**: for valid work it invokes the same
producer operation once, passes through the exact envelope, executes the
same database path, and adds no lazy work, caches, retained references,
mutation, or alternate implementations — only scrutiny, promised warnings,
and earlier errors. The non-overridable central validator accepts only
plain untied containers, defined scalar SQL, unique positive bind
positions, arrayref `bind_args`, and rejects the reserved `sent_value`
key. The public `qorm_validate_envelope` method serves producer tests and
conformance tools.

### 10.8 Structured literals and bind carriers

- `LiteralExpression` — an immutable producer-owned trusted SQL value
  created by `$builder->literal(sql => ..., binds => ...)`; only the exact
  creating producer instance may render it.
- `CriterionBind` — carries a mandatory criterion's value, representation
  (`ordinary`|`raw`), and bind args through the engine; unwrapped into
  typed binds at normalization.
- `EmbeddedBind` — carries a complete bind spec through the engine while
  embedding derived queries or structured literals, restored verbatim at
  the new placeholder position.
- `SemanticBind` — the Internal engine's marker for JSON-operation binds.

## 11. The query pipeline

### 11.1 Handles are immutable

`new()`, `handle()`, and `clone()` are interchangeable constructors on the
class or an instance. Two families of builder methods return a **new**
Handle, and every one croaks in void context:

- **Immutators:** `sync`, `async`, `aside`, `forked`, `auto_refresh`,
  `no_auto_refresh`, `data_only`, `distinct`, `all_fields`, `and`, `or`,
  and the join constructors.
- **Immucessors** (current value with no args, clone with args):
  `sql_builder`, `connection`, `source`, `row`, `rows_as`, `iterators_as`,
  `fields`, `omit`, `limit`, `offset`, `where`, `target`, `order_by`,
  `subquery_alias`, `check_row_source_storage` (true by default).

The read-only state predicates `is_data_only` and `is_distinct` report the
corresponding query flags without cloning. They do not replace the `data_only`
and `distinct` immutators, whose no-argument forms continue enabling their flag
and returning a Handle.

Construction parses positional arguments by role: Source / SQLBuilder /
Connection / Row objects; hashref = where; arrayref = order_by; integer
string = limit; any other string = table name resolved through the
connection. **A digit-only positional string is always the LIMIT**, before
table-name deferral and without ever consulting the schema — the parse never
reinterprets a digit string because a table happens to carry that name.
Digit-only Schema keys are therefore addressed explicitly: `source => '2024'`
accepts a plain name string and resolves it through the connection (a deferred
name in a restricted schema gets the ordinary "known but not loaded" croak, an
unknown name the ordinary unknown-source croak), and a resolved source object
works as always. A named source string is resolved after the whole argument
list has been parsed, so it may appear before or after a positional Row; the
row/source cross-check runs on the resolved source either way. A construction
that consumed a positional digit-only string and ends with no source is
ambiguous: it croaks naming every consumed value and both escapes
(`source =>` or `limit =>`) instead of reporting only a missing source.
A limit supplied as a named `limit =>` argument is already unambiguous, so a
source-less construction reports the plain missing-source error. Unknown flags
and named arguments croak; constructor keys validate against the nearest
HashBase attribute metadata so subclasses that add only methods keep working.
Fresh construction runs Mixin `init`; cloning runs `reinit` (§15.3).

Normalization: exactly one execution mode may be set; a bound Row must
belong to the same connection and Row source; `row` and `where` clear each
other (a Handle is bound to a Row or to criteria, never both — nothing
ever derives a Row from a WHERE); the default field list and the `all_fields`
list are **copied** out of the source's memoized lists (a join builds a fresh
list per call and needs no copy); `fields` replaces that list when given an
arrayref and appends to it when given bare names, where appending a name the
list already carries is a no-op (first occurrence wins, order preserved);
`omit` reconciles into `fields` (omitting a primary-key field croaks, and
reconciliation adds primary-key fields back to a partial `fields` list;
`omit` on a non-enumerable `['*']` shape croaks). Both `fields` and `omit`
name columns in either spelling: membership and omission compare the
canonical ORM name, so a column's physical name addresses it exactly as its
ORM name does — including the primary-key names reconciliation re-adds. The
hash form of `omit` treats a falsey value as "do not omit", so one hash
argument naming a field under both spellings with disagreeing values croaks
instead of resolving by hash order. Appending to `omit` merges values under the
canonical name and the last instruction for a field wins, so a falsey value
prevents omission only while it is present when the field list is reconciled: a
falsey value appended after the field has already left the list does not
restore it, and the hash `omit` reports is the instructions the Handle carries
rather than its effective field list. An `omit` entry must be a plain name or a
hashref, appended or given to the constructor alike; an undefined name or any
other reference is rejected. A queried field name is a defined nonempty string,
so an empty-string `omit` name croaks in every input form — constructor scalar,
arrayref, hash key, and append alike — rather than naming no column silently,
and an undefined or reference entry in the arrayref form is rejected instead of
being stringified into a key that names no column. A reference used as a hash
key is stringified by Perl before the Handle sees it, so the hash form has only
a name to judge.
`rows_as`/`iterators_as`
are immutable Handle state traveling through immucessors; a Row-bound
Handle's row class is the bound Row's facade class.

Internal per-statement atomicity is not caller-configurable: multi-step
synchronous operations use a non-optional internal managed transaction
(there is no `internal_transactions` knob).

The structured query surface is `where`, `order_by`, `limit`, `offset`,
`distinct`; there is deliberately no GROUP BY or HAVING vocabulary —
aggregate shapes beyond `count` use literal SQL producers/expressions. Direct
producer calls carrying grouping clauses croak. Future aggregate support may
replace the SELECT-only producer guards, but does not add grouping to ordinary
Handles by implication and does not remove the non-SELECT guards.

### 11.2 Reads

- `one` — at most one row; more than one croaks (the statement layer
  finalizes before throwing so execution slots are always released);
  zero → undef.
- `first` / `any` — first row, no arity check; zero → undef.
- `all` — every row as a list; croaks on non-sync handles (use
  `iterator`).
- `iterator` — the only async-capable bulk read (§17). `iterate($cb)` —
  sync only.
- `count` — sync only; requires a producer implementing semantic count.
  For a join, or with `distinct`, counts distinct primary-source primary
  keys so one-to-many joins do not inflate; undef when no row.
- `by_id($id)` / `by_ids(@ids)` — primary-key lookup replacing any
  existing condition, bound Row, or relationship scope. A scalar id
  requires a single-column key; an arrayref must match key arity; a
  hashref must contain every key field — key entries become mandatory
  criteria and extra entries remain producer language (their presence
  bypasses the row cache). A fully cached identity needs no query.
- `vivify(\%data)` — §12.8.

In `data_only` mode every read returns plain hashrefs; it may select an
intentionally partial field list because it constructs and caches nothing.

### 11.3 Writes

`insert` / `insert_and_refresh`, `upsert` / `upsert_and_refresh`,
`find_or_insert`, `update`, `touch`, `delete`, `cas`, `touch_cas` (§11.4).
Common rules:

- Non-writable sources are rejected before SQL, as is a view on a flavor with
  no path for writing to views at all (§7.2). `data_only`, `limit`, `offset`,
  `order_by`, and `distinct` are rejected for writes.
- Except for `find_or_insert`, which rejects them because they cannot be exact
  lookup data, keys naming database-generated columns are silently dropped
  from INSERT column lists, conflict-update clauses, and UPDATE change sets
  (the column stays readable); if filtering leaves nothing to write, the
  operation croaks.
- Write-data hashes canonicalize a Table column's physical database spelling
  to its ORM name before defaults, generated-column filtering, hook
  precedence, or producer selection. Naming one field under both spellings is
  rejected before callbacks or SQL in a single multi-field write instead of
  producing duplicate, order-dependent assignments. Row staging also
  canonicalizes immediately: successive single-field setters under the ORM
  and physical spellings address one pending field, with the later proposal
  winning. Row field access canonicalizes before consulting any view, so a
  read under either spelling answers from the same slot and stored state stays
  keyed by ORM names. Pending Row data used by `touch()` or `touch_cas()` therefore
  crosses the write boundary already ORM-keyed; successful writes clear both
  accepted spellings of every logical field in the unconditional write payload
  from pending state. An upsert does not clear pending values for conflict-only
  hook fields: its portable completion path cannot identify the
  winning arm, and preserving an unsaved proposal takes precedence over
  guessing that the conflict assignment ran.
- `insert` and `upsert` apply declared `perl_default` generators during
  statement preparation. They run in list context: zero results omit the
  field, one result supplies it (including `undef` as SQL NULL), and multiple
  results croak before SQL. Caller fields win by key existence and suppress
  the relevant callback. Plain results use the ordinary Type pipeline and
  recognized literal-write results use the literal pipeline, including its
  immediate readback routing. An initially empty hash is valid when generators
  produce the final payload; the operation rejects the row only if the final
  payload is empty. A callback's result may go unused when a conditional write
  takes another arm, so its side effects prove nothing about execution. A
  non-RETURNING dialect with a
  multi-column auto-generated primary key croaks, as does an insert through a
  trigger-handled source (§7.2) whose declared primary key the caller did not
  supply in full as plain values.
- A defined Column `perl_on_update` generator augments ordinary updates, Row
  saves, CAS SET values, and only the conflict-update arm of upsert. Caller or
  pending fields suppress it by key existence, including `undef`; a value
  supplied only by `perl_default` does not suppress the upsert conflict hook.
  It uses the shared list-result and Type/literal pipeline above. Update and CAS
  reject an accidentally empty caller change set before hook injection. CAS
  loss and insert-winning upsert may discard a prepared result, so callback
  side effects prove nothing about the executed outcome. Upsert carries these
  values to producers as `conflict_update`; both maintained upsert paths derive
  the ordinary conflict set, overlay this set, exclude primary keys, and only
  then choose any no-op fallback. Unobserved stored values for conflict-only
  fields are cleared because the executed arm is unknown, but same-field
  pending proposals are preserved. They remain the Row's explicit unsaved
  view over whatever stored value the winning arm produced.
- `touch()` is the explicit hook-driven update operation on Row and Handle. A
  Row touch includes existing pending values; a Handle touch starts empty
  unless bound to a Row with pending values. The shared update engine injects
  hooks once and then requires at least one writable value. `touch()` accepts
  no arguments, while `update({})`, a generated-only update, and Row
  `update()` without pending data remain errors. Row `save()` remains a no-op
  without pending data.
- `touch_cas($input)` is the corresponding explicit pending/hook-driven CAS
  operation. On a Row or Row-bound Handle, the input is the guard; on a
  where-bound Handle, it is the Row. The selected CAS RowState supplies pending
  assignments without materializing a newer transaction frame. Hooks run once,
  pending keys suppress same-field hooks, and final assignments drive ordinary
  guard-advance analysis. Exactly one input is required and a post-hook empty
  assignment set croaks before SQL; `cas($input, {})` remains invalid.
- Refresh-after-write uses RETURNING when the dialect supports and trusts
  it (§7.3); otherwise a synchronous handle wraps write+refresh in one
  managed internal transaction. A trigger-handled write always takes that
  second path, even on a RETURNING dialect, unless the source has no primary
  key: nothing can be read back through a source with no identity, so such a
  write completes as an ordinary insert with a detached result. Only an
  explicitly requested refresh through a keyless source is rejected.
  Async/aside/forked handles
  refresh at materialization, outside any shared transaction. Explicit
  `insert_and_refresh`, `upsert_and_refresh`, and public `auto_refresh`
  complete every source field regardless of the originating Handle
  projection. Internal readback used only to observe literal assignments may
  remain targeted to the fields whose computed values are needed.
- Literal SQL write values are computed by the database; when writing a
  specific Row they are read back (RETURNING when trusted, else refresh)
  so cached state reflects them. Bulk literal updates do not refresh
  loaded Rows; the computed field is cleared for lazy readback. A literal
  primary-key assignment is allowed only when that exact write path receives
  the computed key through trusted RETURNING and can relocate managed Row
  identity. Insert/upsert without trusted RETURNING, bulk or deferred update,
  and CAS therefore reject such assignments before SQL. Synchronous Row-bound
  update may use one only when trusted update RETURNING is available. A
  trigger-handled insert still needs a complete plain key value (above).
- Bulk update/delete that must maintain the row cache runs sync
  (SELECT-then-write inside an internal transaction) and croaks on
  non-sync handles; a forked delete requires a specific row.
- Insert/upsert compute `stored_clear` for omitted `fills_on_insert` fields,
  database-computed literal fields, and every unobserved non-primary-key field
  on a `mutates_on_write` Table rather than trusting the write's echo (§7.3).
  The clear is applied before constructing an identityless detached result as
  well as to managed Row state, so a primary-key-free source cannot retain a
  distrusted submitted value permanently.
  Insert/upsert reject unrelated `where` state or mandatory criteria rather
  than silently discarding them.

`find_or_insert($data)` is a synchronous Row-returning operation and requires
exactly one row-data hashref. Each ordinary value is deflated once before
lookup, then its frozen database representation becomes mandatory equality
criteria separate from the selected producer's public query-expression
grammar. A possible insert receives that same raw snapshot, including for
mutable blessed typed carriers. Literal SQL values, keys naming
database-generated columns, and undefined identity values are rejected because
lookup and insert cannot give them the same meaning. Input keys canonicalize
to ORM field names before insert-state validation; two spellings resolving to
one field are rejected rather than collapsed by a producer. Argument and
value-shape errors are rejected before opening a transaction or running a
query.

The method rejects async, aside, forked, and `data_only` Handles before lookup
(an execution-mode Handle may first convert with `sync()`). It runs the exact
criteria lookup and possible insert inside the mandatory internal managed
transaction path, nesting as a savepoint where the dialect supports one, as
its joined logical child where required, or with rejection before SQL when
that dialect does not support nesting.
Insert-incompatible source, query, or relationship state is rejected before
lookup so the operation cannot accept a hit but reject an equivalent miss.
This narrows but cannot eliminate the find-then-insert race across database
sessions: a relevant unique constraint is the final authority, and a losing
insert propagates its database error without an implicit retry.

### 11.4 Compare-and-set

`cas($input, \%changes)` writes only while a set of guard values still
match, as one UPDATE with primary-key and guard criteria, and **never
throws merely because the guard failed to match**. It returns a
`DBIx::QuickORM::CAS::Result` (`won` / `lost` / `unknown`, `count`,
`state`), boolean-true only on a win. The Handle must already carry a Row
or a `where`; `$input` supplies the other half.

- The guard derives from the bound Row's stored values (optionally
  restricted to named fields) or an explicit `where`; guard derivation is
  producer-owned (`qorm_analyze_guard`, advisory). CAS never guards from
  pending values.
- Field-list CAS deliberately uses the closest already-materialized
  trusted raw observation and does not re-query merely because a scope
  boundary was crossed (§12.4).
- `unknown` distinguishes a count that cannot be believed from a genuine
  loss: a driver that cannot report one (`cas_count_reliable`), a write
  the database performed with an `INSTEAD OF` trigger whose count describes
  nothing that was stored (`source_write_is_trigger_handled`, §7.2), or a
  source whose zero count is not proof that nothing matched
  (`source_affected_count_trustworthy`). PostgreSQL grades the visible view
  carrying an `INSTEAD OF` trigger this last way: a trigger returning `NULL`
  reports zero even after changing base rows, while a trigger returning `NEW`
  still reports a confirmed win. A view is graded the same conservative way
  when the trigger catalog is unavailable. Hidden same-named relations do not
  contribute trigger metadata, and ordinary non-`INSTEAD OF` triggers do not
  degrade a genuine zero. Row state is left untouched for an unknown outcome. A
  warning fires when no
  guard column actually receives a differing value (two concurrent writers
  could both "win"). A multi-row win croaks.
- On a win, stored state advances (a non-primary-key literal change value is
  read back by refresh — CAS cannot use RETURNING); unrelated pending fields
  survive. A literal primary-key change is rejected before SQL because CAS
  cannot observe and safely relocate the computed identity.
  On a loss, observed guard fields are invalidated; stale ancestor fields
  are never relabeled as current observations. Real database errors still
  propagate as exceptions.
- Async/aside CAS results start pending: `ready` polls without blocking
  (but reaps the statement, surfacing real errors); other methods resolve
  once, blocking if needed. A resolver retains the exact DBI statement and
  database handles across completion because aside finalization releases them
  from its public wrapper before affected-row inspection. Forked CAS is
  unsupported.

### 11.5 Row-bound identity preflight and snapshots

A Handle bound to a Row must have a **managed Row with an established
primary-key identity**. Reads, counts, updates, deletes, and embedding the
Handle as a derived source (§8.4, which builds the same identity criteria)
all preflight this before any SQL is constructed or executed:

- a Row-bound operation on a source without a primary key croaks;
- a detached snapshot croaks ("never had a managed, established
  identity");
- a managed Row without a complete valid raw primary key croaks, naming
  the operation.

No query is issued, no query hook fires, and the database is untouched on
rejection. Diagnostics are public and operation-specific; identical misuse
yields identical diagnostics regardless of operation, with the identity
preflight in a uniform order relative to the process/async guards.
Internal statement-construction parameter validation is never the
diagnostic a user sees.

When a Row-bound statement is built, the Handle **freezes** the exact
`RowIdentity` cell and raw primary-key tuple used to build its criteria
and transports them immutably on the statement handle, through sync,
iterator, async, aside, and fork execution alike. Materialization
validates the snapshot against live state and rejects: a snapshot cell
that no longer matches the bound Row's cell; a visible state that is
invalid ("became invalid before its result was materialized"); an identity
rekeyed after launch; or fetched data carrying a different primary-key
value. Partial projections complete from the established key. The system
never combines an old query result with later mutable Row state — the
snapshot is correctness machinery, and reconstructing identity from
mutable Row state at materialization time is explicitly rejected.

### 11.6 Joins from Handles

The join constructors compose a `Join` source (§8.2) and return a Handle
over it. Join results fracture into per-component rows (§12.11).

### 11.7 Relationship handles

Link traversal from a Row (`follow`, `obtain`, `siblings`,
`insert_related` — §12.10) produces Handles carrying a frozen relationship
scope: frozen read criteria, the ordered local/target column pairs, and —
only for a stored Row with no pending link field — a raw stored write
snapshot. The derived Handle retains that Row strongly. Reads keep their
frozen meaning across scope boundaries (the predicate is captured at
construction, not rebuilt from another scope).

A relationship-scoped `insert` materializes the frozen raw stored link
values into the target columns only when: the source Row is still stored,
current local RowState agrees with the snapshot, no local link value is
pending, no target key was caller-supplied, and no target link column is
database-generated. It applies them before Perl defaults; every ambiguous
case rejects. Pending link fields keep the read usable but make the scope
permanently non-insertable until discard/rollback restores an originally
safe scope whose confirmed value again matches (a local RowState
comparison, not a database concurrency check). `upsert` and `vivify` are
rejected through a relationship handle; `insert_related` is the
convenience spelling of `follow($link)->insert($data)`.

## 12. The Row model

### 12.1 Canonical identity cells and public facades

Deduplication and transaction scope do not make any public Row object
canonical. The canonical unit is an internal `RowIdentity` **cell**: at
most one live cell per database identity per connection epoch (with dedup
on). Any number of public Row facades — including facades of different
generated classes — may reference the same cell.

- A cell owns connection/source/lineage/epoch coordinates and an opaque
  comparison token (an inert reference retaining nothing).
  `$row->row_identity` returns the token; equal tokens mean the same live
  cell. **Facade reference equality is never a Row identity test.**
- A cell is either **managed** (lineage in a connection epoch; RowScope
  owns its mutable state) or **detached** (owns one immutable RowState; no
  lineage) — exactly one of the two.
- Rekeying (primary-key change) moves the identity index entry; it never
  replaces the cell. Deferred-constraint key swaps may transiently
  displace entries; merge preflight validates final identities (§12.4).
- A facade holds only its cell reference plus facade-local Mixin
  attributes, which never enter the shared cell or scoped state.

### 12.2 RowState: observations and proposals

A `RowState` keeps, for one row in one scope:

| Slot | Meaning |
|---|---|
| `stored` | Raw database-format values observed from the database (exact bytes DBI returned, or the exact value sent/returned by a completed write). |
| `complete` | Exactly which fields the stored observation represents. |
| `inflated` | Sparse typed-value cache over stored values. |
| `pending_raw` | Authoritative database-format snapshots of unsaved proposals. |
| `pending_inflated` | Disposable typed cache for pending raw values. |
| `pending_literal` | SQL literal proposals (mutually exclusive with pending raw/inflated per field). |
| `pending_basis` | The stored existence/value each pending field was proposed against. |
| `desync` | Pending fields whose stored basis changed underneath them. |
| `invalid` | Invalidation reason, when any (validity is defined-ness — a falsey reason still invalidates). |

Rules:

- Observations (`observe`) clear invalidity, evict only stale typed cache
  entries (typed comparison via `qorm_compare`, else affinity comparison;
  a missing field is not undef; identical refreshes and pending-only
  changes keep their inflations), and re-evaluate desync per pending
  field. Replacing observations make the field set exact; extending ones
  grow it.
- Reading an inflated value never mutates `stored`. Deflation happens once
  when a typed value is staged, making `pending_raw` the authoritative
  write snapshot; mutating a reference returned from a pending-inflated
  cache does not rewrite it — reassign the field. Mutable inputs are
  snapshotted so later caller mutation cannot alter the promised write.
- **Stored-clear is explicit.** Distrusted fields (database-filled or
  database-computed fields and non-primary-key state after an untrusted
  mutating write) are forgotten only by an explicit `clear_stored`
  driven by the write path; nothing infers distrust. A per-field clear
  evicts the named inflations, survives commit folds until it reaches the
  lower stored value, is superseded by a later fetched value, and never
  clears a primary key.
- Cross-scope copies are deep clones; mutable typed values never cross a
  scope boundary by reference. Public map readers return copies.
- Pending precedence when reading: literal, then pending raw/inflated,
  then stored.

### 12.3 Value classification

`field($name => $value)` classifies before staging:

- A SQL-literal-shaped value (§1.3) is ambiguous through `field` and
  croaks, demanding `literal_field`/`raw_field`/`inflated_field` — even on
  an untyped field.
- A blessed value on a typed field is inflated; `undef` is raw (SQL NULL).
- Any other typed value asks the type's `qorm_value_type`; a type that
  cannot tell croaks and demands an explicit accessor.
- An unambiguous untyped value is raw. (A blessed raw-value wrapper is
  recognized before the untyped shortcut, so `RAW($x)` on an untyped
  column stays a raw bind — §14.4.)

Staging is atomic: every field is validated and classified before any is
staged, so a croak never leaves a partial proposal. `literal_field`
accepts a plain string or scalar ref of SQL, optional binds (producing the
`[\'sql ?', @binds]` form), or a producer-owned literal expression (which
carries its own binds; passing extra binds croaks). Setting a
database-generated column croaks. Pending edits are transactional: they
live in the scope's state and follow commit/rollback (§12.4).

### 12.4 RowScope

`RowScope` instances form a stack owned by the Connection, paired
one-to-one with transaction boundaries: a permanent `base` scope per
epoch, then `root`/`savepoint`/`joined` (and ORM-`internal`) child scopes.
The Connection strongly owns the active stack; parent links, lineage
indexes, and identity entries are weak, so state stays alive only while a
facade or active operation references its cell. A child scope cannot
change `dedup`/`cache` policy, connection, or epoch.

**Connection epochs.** Releasing the primary handle, quarantining after an
unknown root outcome, and reconnecting advance the epoch and install a
fresh base scope. Identity keys include the epoch, so no Row retained
across an epoch boundary can observe data through a later handle;
operations through a stale scope are rejected.

**Two deliberately distinct state-resolution policies**, both owned by
RowScope (callers never reimplement ancestor walks):

- `visible_state_for` — strict visibility for immutable launched
  statements: the scope's own state, else the nearest ancestor state
  unless any intervening scope's invalidation hides it (invalidation
  barriers hide ancestor state).
- `recoverable_state_for` — recovery for direct internal re-query: a
  current invalid state is a barrier, but when the current scope has no
  state at all, an older valid ancestor observation may be recovered even
  past an invalid nearer ancestor (required after a transaction
  invalidates a nearer observation).

Statements carrying a launch snapshot resolve with the visibility policy;
snapshot-less internal recovery uses the recovery policy. Collapsing the
two into one policy is not behaviorally valid.

**First use in a child scope:**

- Root scopes never inherit: first ordinary use of a pre-existing lineage
  re-queries the database by the nearest valid ancestor's primary key
  (base data is a locator and comparison basis, not a root observation —
  even when base has pending data; the child receives an independently
  owned copy of the proposal, and a changed fetched basis marks desync).
  A row that no longer exists is invalidated.
- Savepoint/joined scopes lazily copy the nearest safe ancestor state
  (independently owned); a child query may replace it with a more complete
  observation.
- Field-list CAS is the deliberate exception (§11.4).

**Invalidation** has three granularities (`invalidate_key`,
`invalidate_source`, `invalidate_all`): scope-local tombstones that reach
the parent only on commit; rollback discards them. Source and global
invalidation reach existing local and ancestor identities, including
identities the child had not yet created state for. `retire_source` is
different — structural, non-scoped, completing even in rollback-only
scopes (§7.8).

**Merge is preflighted.** `prepare_merge` validates and captures a
complete plan — state replacements, compact identity effects,
invalidations — without altering either scope. `finish_commit($plan)`
applies it only after the database boundary succeeds, in a fixed order.
The identity plan simulates every detach, tombstone, and install against a
copy of the parent map, deferring collision checks until vacated keys are
detached (permitting key swaps) while still rejecting two live cells
claiming one identity. `finish_rollback`/`finish_unknown` close without
merging. Successful child state **replaces** parent state exactly: parent
fields absent from the child are cleared, new child fields are added,
read-only observations merge too — publishing this connection's latest
observation without creating mixed-freshness state.

**Query birth scopes.** Every statement and iterator records a weak birth
RowScope and epoch. Results always materialize into the birth scope, not
whichever scope is current at consumption; consumption fails if the birth
scope closed or the epoch changed. Sync and native-async queries are born
in the current scope; aside and forked queries are born in the **base**
scope and may coexist with a transaction without joining it. A base-born
iterator carried into a root transaction still materializes into base;
later ordinary use of those Rows performs the root-first-use query.
Consuming any result requires an active managed root to remain
committable: a rollback-only root rejects every statement and iterator
(including base-born ones) until it is rolled back, after which the
surviving base scope resumes.

**Unsupported: a base-scoped Row for an identity the transaction already
holds.** Identity lookup searches the current scope and its ancestors, so
a base-born statement cannot see a transaction scope's provisional
identity for the same primary key and materializes a second identity
cell. That is correct — a transaction-scoped identity is provisional and
must not leak into base — but a Row facade always resolves state through
the *current* scope, so the first read of the base-scoped Row finds the
transaction's cell and dies. Collecting a base-scoped aside or forked
result for a row the active transaction already holds is therefore an
unsupported combination, as is any other way of ending up with a
base-scoped Row whose identity the transaction re-materialized
separately. The two escapes are to read the row inside the transaction,
or to collect the base-scoped result after the transaction completes. The
mechanics are unchanged and the base-scope contract is not weakened: the
diagnostic names the situation and both escapes instead of reporting the
internal identity-cell collision.

### 12.5 IdentityMap, dedup, and cache

`IdentityMap` keys entries by epoch, source class, exact source object,
primary-key arity, and length-prefixed key bytes — binary-safe and
composite-boundary-safe, keyed by object identity, never by name. The map
holds strong source references keyed by refaddr (dropped only at
`purge_source`) so an address cannot be recycled while entries reference
it. Entries are weak; a **tombstone** is stored separately and stays
distinguishable from a collected weak entry (statuses: `live`, `dead`,
`tombstone`, `missing`). Installing over a different live cell is an
error; tombstones revive only with an explicit flag. Every mutating
operation has an `assert_*` validation twin so merges can be preflighted.

Two independent per-connection booleans, fixed at connect and immutable
down the scope chain (both default on; `cache` requires `dedup`):

- `dedup` — database identities resolve to one live cell; off means every
  fetch gets a fresh cell.
- `cache` — an adequate observation may satisfy a read without SQL. A
  cache hit requires a live cell with valid stored state in a materialized
  scope (savepoint/joined scopes may lazily inherit first) and can return
  a facade of the requested class without SQL. Cache placement and
  identity always use the effective row source (§8.5).

`$con->invalidate_rows($source[, $pk])` and `$con->clear_row_cache`
invalidate at source/identity/connection granularity as scoped effects
(§12.4). Even with dedup off, `P()` on an existing Row creates another
facade over that Row's same cell.

### 12.6 Materialization

`Connection::Rows` is the sole materializer — the only place public Rows
are constructed. Connection's `_row_select` / `_row_insert` /
`_row_update` / `_row_delete` / `_row_vivify` delegate to it. It holds no
second cache and no second state stack.

`select` materializes fetched raw data: a join source produces a
`Join::Row`; an explicitly detached request produces a detached snapshot;
a Row-bound query validates its frozen snapshot (§11.5), resolves the
basis state through the appropriate scope policy, and completes or rejects
the result; an unbound query derives the key from fetched data (no
complete key → detached snapshot); otherwise the identity is looked up or
a fresh cell created, the observation applied, and the identity
registered. Cache hits construct the Handle-requested facade class rather
than returning an arbitrary earlier facade. `insert`/`update` apply confirmed
write observations only from `write_assignment`-marked binds whose recorded
`sent_value` data proves one unambiguous database-format assignment (never
from inflated inputs), clear superseded proposals, apply explicit stored-clears,
and maintain identity (moving it on rekey).

**Construction ordering is a contract.** Fresh SELECT, returned-write,
detached, `vivify`, and clone construction all stage their defining Row
data **before** Mixin `init` runs, so `init` always sees a usable facade.
Clone construction removes primary keys and applies caller overrides
before `init`. Generated Row/JoinRow classes croak on direct `new`.
Recomposition (instance `P()`) creates a new facade of the target class
over the same cell, copying facade-local attributes, and runs `recompose`.

Facade staleness: any use re-validates that its state matches the current
transaction stack, its source is not retired, its connection is alive, and
its epoch is current; violations croak.

### 12.7 Delete lifecycle and tombstones

Row-bound delete preflights identity (§11.5), executes (using DELETE
RETURNING for the key when supported and cacheable), then publishes. The
primary key for cache maintenance comes from RETURNING data, the known old
key, or the bound row's state; when none is resolvable the delete stands
and no cache entry is touched.

Publication for an **unbound** delete that matched a cached identity is
fixed-order:

1. Resolve or install the facade's **pre-delete** RowState — when a child
   scope finds the identity's state in an ancestor, it copies the full
   valid ancestor observation, never an empty state or a bare proposal.
2. Run deferred Mixin `init` while the facade is still valid and readable.
3. **Unconditionally** invalidate the state ("row was deleted") and
   tombstone the identity in the scope.

A throwing Mixin callback is captured until invalidation and tombstoning
finish, then rethrown — it can never hide the confirmed database outcome
or leave a phantom cache entry. `init` never runs on a deletion tombstone,
and an invalid Row is never a construction seam. A local tombstone stops
ancestor identity lookup and is distinct from a garbage-collected weak
entry.

### 12.8 vivify

`vivify(\%data)` is a find-or-create *primitive*, named for Perl's
autovivification: it hands the caller a row object before it is known
whether the row is stored. It issues no SQL. On a complete-primary-key
cache hit the existing Row wins and supplied data is **not** applied; when
that would drop a differing non-key value, a warning names the fields and
points at `find_or_insert`/`update_or_insert`/`update`. Otherwise it
constructs an identity-less managed Row with the supplied values pending.
It never guarantees database existence — reconcile later via
`save`/`refresh`/`upsert`.

### 12.9 Detached snapshots

Produced by: results lacking a complete raw primary key, opaque/incomplete
projections, write observations without a returned key, and explicit
`$row->snapshot` (same facade class; idempotent on an already-detached
Row; croaks with pending SQL-literal fields — unresolved literals cannot
be snapshotted). A detached cell owns its immutable state; detached rows
never enter the identity map, reject every write, read missing fields as
undef rather than fetching, and permit link traversal only through fields
that were actually fetched.

### 12.10 Row operations

`Role::Row` supplies the shared operation surface over the state and
field accessors; `DBIx::QuickORM::Row` sets `track_desync` true.

- Value views: `field` / `inflated_field` / `raw_field` / `literal_field`;
  hash views `fields` (pending merged over stored, without masking staged
  NULLs), `raw_fields`, `stored_*`, `pending_*`. `field`/`raw_field` fetch
  a missing stored field by primary key on demand; view-specific
  accessors never fetch. A fetch discovering the row is gone invalidates
  it and croaks.
- `insert` requires an unstored Row with pending data (croaks with "no
  data to write" otherwise); `save` requires a stored Row (PK and sync
  checked; no-op with nothing pending); `insert_or_save` dispatches;
  `update(\%changes)` stages then saves, rejecting unknown and generated
  fields.
- **Desync:** a refresh that changes stored values under pending changes
  marks those fields desynced; saving a desynced Row croaks by default.
  Updating a field clears that field's desync (an update is an explicit
  overwrite); a different still-desynced field still croaks. Remedies:
  `discard` (drop pending + desync), `force_sync` (clear desync),
  `check_sync`.
- `refresh` re-reads (gone → invalidate + croak); `invalidate` forgets
  cached identity/state as a scoped effect (commit promotes, rollback
  discards); `delete` (§12.7); `touch`; `cas` / `touch_cas` (§11.4);
  `snapshot` (§12.9);
  `clone` (via `Rows::clone_row` — strips the primary key, applies
  overrides, then `init`); plus primary-key helpers, `handle`, `display`,
  `P`, `RAW`, `row_identity`.
- Relationships: `follow($link)` (Handle, frozen scope — §11.7),
  `obtain($link)` (`follow` + `one` for a unique link; croaks
  non-unique), `insert_related`, `siblings`. Traversal builds the target
  Handle with the target's authoritative Schema key as a **named** source,
  so a digit-only key is never re-read as a limit (§11.1); every link spec
  the resolver accepts, including the falsey alias `'0'`, reaches
  `siblings` too (§2.2).

### 12.11 Join rows

`Join::Row` implements the distinct `Role::JoinRow`, not `Role::Row`. It
fractures a flat join result into per-alias sub-rows through the normal
materializer — sub-rows are ordinary managed/detached Rows with their
normal source classes and Mixins, sharing the standard identity machinery;
the JoinRow itself has no row state and no identity cell. All-NULL outer
components are dropped and read as undef. Field access uses `alias.field`;
unknown aliases croak. Bulk predicates aggregate; `save` runs parent-first
by foreign-key order, `delete` reversed; `update`, `insert`, and link
traversal croak on the JoinRow (use the sub-rows). JoinRow classes are
selected before construction (class `P()` only).

## 13. Transactions

### 13.1 Boundaries

`$con->txn` (alias `transaction`) starts a managed boundary. With an
action coderef, normal return commits and an exception rolls back (the
facade is the action's only argument; the thrown body error is recorded,
then finalization runs). Without one, the returned
`Connection::Transaction` facade stays active until `commit` /
`rollback($reason)` (`abort` is an alias). Boundaries close strictly LIFO;
the facade must be the innermost active transaction for
commit/rollback/`dbh_call` and croaks once complete.

Accepted parameters, exactly: `action`, `internal`, `verbose`, the local
callbacks `on_success` / `on_failure` / `on_completion`, and the durable
callbacks `after_commit` / `after_rollback` / `after_completion`. A root
transaction croaks if an unmanaged database transaction is already open.
An active primary-connection native-async query blocks transaction start
and close; aside and forked queries do not. Nesting follows the dialect's
`nested_txn_mode` (§6.1): `savepoint` creates a generated
`SAVEPOINT_<pid>_<counter>`; `join_doom_parent` joins the parent logically
with no database boundary — a joined child that fails before database
work may be discarded, while failure or rollback after work makes the
root rollback-only (propagating through joined ancestors); `unsupported`
rejects nesting before SQL. Every boundary pairs with exactly one
RowScope (§12.4). ORM multi-statement maintenance uses a normal managed
internal boundary (root outside a transaction, else savepoint/joined).

A facade that falls out of scope still active is finalized on the
rollback path with a warning. Destroying an outer facade while a child
remains active dooms the root; abandoned dead facades at the top of the
stack are unwound scope-by-scope in order after the descendant finishes,
each rolled back with a warning naming where it started.
Destructor-driven out-of-order finalization never resolves the wrong
boundary.

`in_txn` reports the current managed facade, else the dialect's raw
transaction state; `current_txn` returns the innermost managed facade.

### 13.2 Alignment, outcomes, and ordering

Before any managed database operation, the Connection asserts that the
managed stack and the database's transaction state agree: a database
transaction with no managed scope is external and croaks; a managed scope
with no database transaction dooms the managed root; a rollback-only root
rejects further work.

Finalization is a one-shot, LIFO-claimed pipeline, recoverable until it
succeeds (a guard failure leaves the transaction fully recoverable —
still on the stack, still resolvable):

1. validate facade/stack ownership and database alignment;
2. classify intent (body success minus explicit abort = commit; an
   alignment check that cannot confirm an open transaction degrades to
   **unknown**, except that a confirmed already-ended database transaction
   with rollback intent is accepted only when a failing ORM-observed database
   call recorded dialect proof that it rolled back the whole transaction. The
   driver's transaction flags are immediately reconciled with the engine and
   the Connection is frozen for the rest of the boundary, so no ORM path can
   start work under stale rollback proof; root teardown clears the freeze
   before callbacks run, unless the root outcome is unknown — then the freeze
   stays in force through the callbacks and is cleared only once the quarantine
   has released the handle, so no callback can do ordinary work on a handle the
   quarantine is about to discard. The boundary is then warned and accepted as an
   engine-completed rollback. The physical handle is never disconnected or
   replaced: the session it carries (temporary tables, pragmas, attached
   databases, in-memory data) survives, no connect or disconnect hook runs,
   the Row epoch does not advance, and every Row fetched before the
   transaction stays usable. A raw DBI handle the caller retained before the
   failure also stays live through the frozen window; driving one there is
   outside the ORM's contract, and the ORM guards its own paths rather than
   that handle. An ended boundary without that proof (including a raw
   `COMMIT`) or with failed reconciliation leaves the outcome unknown, and an
   unknown root outcome quarantines as always — the quarantine releases the
   handle and advances the epoch itself; rollback-only downgrades commit to
   rollback; commit preflights the RowScope merge, and a preflight failure
   converts to rollback). The freeze guard still permits the active
   transaction facades themselves to resolve in LIFO order, including manual
   and nested rollback; it blocks ordinary Connection work, not the teardown
   that clears the freeze;
3. resolve the database boundary (a failed root commit attempts a
   recovery rollback — only a successful recovery classifies as confirmed
   rollback; otherwise unknown);
4. apply scope outcome (merge exactly on confirmed commit; discard on
   confirmed rollback; never merge on unknown);
5. pop both stacks and perform transaction-local schema cleanup (a cleanup
   failure is recorded exactly, tagged `cleanup`, and never rewrites the
   already-confirmed database outcome the facade keeps reporting);
6. deliver callbacks.

**Row state is published only after the database boundary succeeds.** An
unknown nested outcome dooms the root; an unknown root outcome
quarantines and advances the Row epoch (the client cannot safely claim
what the database retained). Error delivery rethrows a single error
exactly; multiple errors aggregate (§18.4).

### 13.3 Callbacks

Local `on_success`/`on_failure`/`on_completion` queues belong to one
facade and run after that boundary's outcome and RowScope resolution
(`on_completion` also runs for unknown); the `add_*_callback` names are
aliases. Durable `after_commit`/`after_rollback`/`after_completion`
queues promote only through successfully committed children — any other
outcome discards them — and run at the root after its confirmed outcome.
There are no relative parent/root callback parameters. Additional
callbacks may be added while a facade is active.

### 13.4 External SQL and invalidation

Raw DBI transaction control is unsupported; alignment checks detect it
where possible (§13.2), and external interference makes the managed root
rollback-only (already-local Row inspection may continue — it performs no
database operation). Raw writes cannot be detected: callers use
`Row::invalidate`, `invalidate_rows`, or `clear_row_cache` (§12.5).

## 14. The type system

### 14.1 Placement

Types are ordinary classes consuming `Role::Type`. **A type's package name
is not behavioral metadata**: resolution may use any namespace (short
names under `DBIx::QuickORM::Type::`, `+` for exact), and what a type *is*
— in particular whether it may serve as a column type — is something the
type declares about itself. Raw values are an ordinary type under the same
namespace, not a special case; nothing in the SQL, dialect, or DBI layers
tests for the class by name.

### 14.2 The contract

`qorm_inflate` (raw → Perl), `qorm_deflate` (Perl → database form),
`qorm_compare($a, $b)` (**equality**: true when the values are the same —
never a three-way comparator; a comparator-style return would invert
desync detection), `qorm_affinity(%params)`, `qorm_value_type` (classify a
caller value as `raw`/`inflated`/undef = cannot tell; consulted only for
defined, unblessed, non-literal values; defaults to undef),
`qorm_valid_as_column_type` (defaults true),
`qorm_register_type($types, $affinities)` (autotype participation; the
default croaks). The role documents but deliberately does not `requires`
this contract, because a legitimate per-value type implements only part of
it; the enforced parts are the two predicates.

Inflate/deflate/classify accept a flexible argument list normalized
(`parse_conflate_args`) to `value`, `class`, `affinity`, `field`,
`sql_type`, `source`, `dialect` — both `$Type->qorm_inflate($raw)` and instance calls
work; affinity and SQL type derive independently from source metadata when
absent (SQL type needs no dialect and remains unknown when a partial source
does not offer that probe); a missing
`value` croaks. The Row layer supplies the full context for every
conflation.

### 14.3 Column types versus per-value types

`qorm_valid_as_column_type` is the single distinguishing predicate,
enforced in one shared assertion (`Util::Type`) used by every path a type
can enter a schema: `quick(auto_types)`, `autotype`, positional `column`
arguments, the `type` declaration, `Column` construction, `Autofill`
construction, and per-column autotype matching. A per-value type is
rejected with a pointer at the raw-value helpers and is additionally kept
out of autotype by the croaking `qorm_register_type` default.

### 14.4 Raw values

A raw value is a `DBIx::QuickORM::Type::Raw` — a blessed scalar reference
wrapping one already-deflated value, implementing an identity
`qorm_deflate` and `qorm_valid_as_column_type` false. Construction
converges on one **idempotent** function:

- `raw($value)` — importable from `Type::Raw`; wrapping an existing raw
  value returns it unchanged.
- `$object->RAW($value)` — from `Role::RawValueFactory`, composed by ORM,
  Connection, Handle, `Role::Row`, and `Role::JoinRow`; delegates to the
  idempotent function and shifts its invocant unconditionally.
- `Type::Raw->new($value)` — the low-level constructor; wraps
  unconditionally (not idempotent) and is not the write-path spelling.

**A raw value is always a bind, never a literal**: the SQL-literal shape
test matches only unblessed references or producer-owned literal objects,
and bind deflation dispatches per-value type first, then column type, then
pass-through. The point is that deflation is not idempotent for every type
(re-deflating stored JSON would double-encode); the wrapper lets an
already-deflated value skip the column deflator exactly once, and the
exact sent value — not the wrapper — is recorded back into stored state.
Raw wrappers are recognized on both typed and untyped fields (§12.3), and
write paths use an idempotent spelling so a value can never be double-wrapped.

Raw primary-key tuples are validated everywhere by the single shared
predicate `Util::valid_raw_primary_key` (nonempty tuple of defined plain
scalars) — Handle preflight, statement validation, RowScope, Connection,
and materialization alike.

### 14.5 Affinity

Exactly four affinities: `string`, `numeric`, `binary`, `boolean` (date
and time types map to `string`; there is no temporal affinity). Affinity
drives untyped comparison (`boolean` compares truthiness with undef as
false; `string`/`binary` use `eq`; `numeric` uses `==`; undef-vs-defined
is always unequal), binary bind quoting, autotype matcher scoping, and
projection compatibility. Resolution for an introspected column: static
SQL-type-name map (lowercased; size suffix and `tiny`/`medium`/`big`/
`long`/`var` prefixes stripped on retry) → the driver's type catalog →
dialect-native hooks (e.g. PostgreSQL enums) → warn-once `string`
fallback; results are cached. For a declared column: explicit affinity,
then raw-SQL-type derivation, then the type object's answer. Type-object and
Autofill affinity resolution receive the concrete SQL declaration as
`sql_type`, while normalized scalar-ref Type names continue to drive type-map
matching.

### 14.6 Bundled types

- **JSON** — canonical (stable-key-order) encoding; classifies non-literal
  references as inflated and scalars as ambiguous; compares by canonical
  re-encoding; registers the json SQL types and json-named string columns.
- **UUID** — canonical lowercase hyphenated inflation; concrete native/text
  declarations use string storage while `BINARY`, `VARBINARY`, `BYTE`, `BYTEA`,
  and the `BLOB` family (including compact or space-separated `TINYBLOB` /
  `TINY BLOB`, `MEDIUMBLOB` / `MEDIUM BLOB`, and `LONGBLOB` / `LONG BLOB`)
  use packed 16-byte storage (an explicit affinity still wins). String forms
  classify as inflated
  and packed forms as raw; `new` mints
  v7; the type registers the uuid SQL type plus name matches on both affinities.
  A legacy hyphenated value in permissive binary/blob storage still inflates,
  but does not match the packed bind generated by a new predicate.
- **DateTime** — inflates to a lazy mask around `DateTime`
  (`Util::Mask`): the object is not built until a real method call;
  stringification always returns the original database string without
  building; deflating a never-built mask returns the stored string with no
  parse. Concrete declarations dispatch case-insensitively from their start:
  `date` uses formatter date operations, `time` uses formatter time operations,
  explicitly typed `timetz` prefers offset-aware formatter operations and
  falls back to ordinary time operations, and `year` is direct; other, absent,
  or unrecognized declarations use the dialect's full datetime operations.
  Missing date/time operations fall back to strict ISO parsing/formatting,
  preserving fractions through nanosecond precision and trimming trailing
  zeroes. Time values are clock times only; negative and beyond-24-hour MySQL
  `TIME` durations croak and require an untyped field or custom duration Type.
  Classifies unblessed scalars as raw. Autotype matches the datetime-family SQL
  types by SQL type, never column name; offset-preserving `timetz` dispatch is
  supported when explicitly typed but is not automatically registered.
- **Raw** — §14.4.

`Util::Mask` is the general lazy delegating wrapper (fixed display
string; real use builds and delegates; keeps heavy objects out of dumps
and traces). An optional declared `class` names exactly what the generator
returns, and `isa` is then answered from it — true or false — without
building. Without one, or while that class is still unloaded (Perl answers
`isa` false for a package that does not exist yet), `isa` builds and asks the
object. Hash dereference delegates to the wrapped object. Array dereference
croaks and directs callers to `qorm_unmask`, preventing the wrapper's private
array slots from becoming public data.

## 15. The runtime extension system

### 15.1 Three separate channels

Build-time plugins (§4.3) mutate build frames. Runtime **Mixins** compose
generated native subclasses. Connection lifecycle/query hooks (§5.6) are
ordered metadata. Loading one never activates another; runtime `P()`
never constructs a plugin instance, never calls `munge`, and never
replays lifecycle hooks.

A runtime plugin is a **prefix** conventionally providing per-kind Mixin
packages: `<Prefix>::Connection`, `::Handle`, `::Row`, `::Iterator`,
`::JoinRow`. Short prefixes resolve under `DBIx::QuickORM::Plugin::`; a
leading `+` names an exact external prefix; malformed prefixes (e.g.
trailing `::`) are rejected directly.

### 15.2 Mixin declarations

`DBIx::QuickORM::PluginMixin` exposes only: attribute declarations,
`inject`, `override`, and three lifecycle declarations. It is
deliberately not a role system (no `requires`, no method modifiers);
`Role::Tiny` remains the tool for genuine behavioral contracts elsewhere.

- Import arguments declare ordinary `Object::HashBase` attributes on the
  generated class: `<name` reader, `>name` writer, `name` both. Mixin
  attributes are generated-object slots, not constructor arguments, and
  live on the facade (§12.1).
- `inject NAME => sub` installs only when the target is **absent** at
  that point in ordered composition; `override NAME => sub` only when
  **present**, receiving the previous implementation as its first
  argument. A portable Mixin may declare both for one name; exactly one
  applies. Both also accept names of subs declared directly in the Mixin
  package. Anonymous implementations get meaningful names
  (`Sub::Util::set_subname`).
- Declarations are immutable once made; re-declaration croaks.

### 15.3 Lifecycle callbacks

| Callback | When |
|---|---|
| `init` | After a freshly constructed object is fully usable (§12.6 ordering). |
| `recompose` | After instance `P()` changes a Handle or Row class; receives the previous object. |
| `reinit` | After an immutable Handle successor has copied and reset its state; receives the predecessor. |

Callbacks run in Mixin order; return values are ignored; a callback never
runs for a lifecycle it did not declare — shared work is an explicitly
shared sub, and construction never pretends to be recomposition. A failed
configured Connection `init` releases the established primary handle
through the owned disconnect lifecycle before the error propagates.

### 15.4 The factory and generated classes

`Plugin::Factory` is a process-global registry of generated subclasses;
factory *instances* hold one ORM's configured default composition specs.
Five kinds — Connection, Handle, Row, Iterator, JoinRow — each rooted at
its native class.

- A composition base must subclass the corresponding native class. An
  Iterator class satisfying `Role::Iterator` may be selected exactly,
  without subclassing, when no Mixins apply.
- Generated classes live under digest-named namespaces, cached on the
  structural tuple: kind, base, ordered normalized prefixes, resolved
  Mixins, aggregated attribute capabilities, and composition identity —
  coderef identity included, so reusing the same coderefs reuses the
  class and each fresh anonymous closure deliberately creates a distinct
  one. A digest collision against a different key is an error. Entries
  and namespaces live for the process lifetime. A class is **published
  only after complete successful construction**. A generated class used
  as a base flattens back to its own base plus prefixes; cross-kind reuse
  is rejected.
- A leading composition hashref installs deliberate concrete methods
  before Mixins; a string value must name a sub declared directly in an
  active Mixin package; chained `P()` merges composition maps by method
  name (later wins) while prefixes keep first-seen order.
- Reserved structural names (`new`, `init`, `P`, `can`, `isa`, `DOES`,
  `AUTOLOAD`, `DESTROY`, metadata accessors) may not be provided by any
  Mixin or composition. Attribute/method collisions — with the base's
  HashBase slots, base methods, explicit composition, or other Mixins —
  croak at composition time. Method lookup handles `use constant`-style
  optimized stash entries safely.
- Generated classes carry immutable inspection metadata
  (`base_class`/`kind`/`plugin_prefixes`/`mixin_classes`/
  `explicit_composition`) and a Mixin-aware `DOES`; `does_mixin` tests
  exact membership.
- Generated Row/JoinRow classes croak on direct `new` (result factories
  only). Generated Iterator classes own the `from_generator` shim (§17).
- `assert_method_growth` refuses schema autorow growth that an
  already-published generated descendant would mask (§7.4).
- Mixin resolution memoizes only genuine "module not found" failures;
  real load errors propagate every time. Resolution runs per query, not
  per row.

### 15.5 `P()`

`P()` is a class operation on all five kinds, returning the cached
generated class; it croaks in void context, and composition order is
significant. Instance `P()` exists only for Handles and Rows: a Handle
recomposition clones state into the new class and runs `recompose`; a Row
recomposition returns a new facade over the same cell (§12.6). Connection,
Iterator, JoinRow, and pending `Row::Async` instances croak — select the
class before construction (`rows_as` before launching a deferred query).

### 15.6 Configured defaults and result classes

An ORM configures, independently per kind: application base classes
(connection/handle/iterator; the Row base remains table/schema
`row_class`) and ordered default Mixin prefix lists. JoinRow defaults
reuse the Row plugin list, but each prefix applies only to the result
kind it actually provides; explicitly requested plugins must provide the
Mixin for the kind being composed. Configured classes are selected at
every construction seam, including internal Handles for lazy fetch,
relationships, cache maintenance, and CAS.

A Handle selects exact result classes with `rows_as`/`iterators_as`
(immutable state through immucessors; `undef` restores configured
defaults; an exact selection wins and configured Mixins are never
silently added to it). A Row-bound Handle's row class is the bound Row's
facade class. `row_class` remains source metadata and croaks as a Handle
mutator, pointing at `rows_as`. Effective Row base resolution:
`rows_as` → table `row_class` → schema `row_class` →
`DBIx::QuickORM::Row`. Dynamic Handle Mixins follow that Handle's
successor lineage but never become ambient defaults for independent
Handles; relationship traversal uses the target's own class selection.

### 15.7 Negative guarantees

No delegate wrapper, plugin-state hash, `AUTOLOAD` dispatch layer, or
`unwrap` boundary. No return-value inspection or container rewriting. No
inferred cross-kind propagation: a Handle Mixin does not activate a Row
Mixin; Row Mixins do not apply to JoinRow results; JoinRow Mixins do not
propagate to fractured component Rows. Mixin overrides are ordinary Perl
methods on real subclasses and must preserve the native contract;
contract-breaking behavior takes a new method name. Runtime composition
never alters connection lifecycle or hook lists.

## 16. Execution modes

Four mutually exclusive modes share the `Role::STH` statement contract.
Every statement handle carries: its query source, its **effective Row
source**, the identity-provability boolean, the (optional, paired)
Row-bound identity snapshot (`row_identity_cell` + `row_primary_key`),
its birth RowScope and row epoch, and its owner pid. `Role::STH` requires
`connection`, `source`, `row_source`, `row_identity`, `only_one`,
`got_result`, `result`, `ready`, `done`, `set_done`, `clear`, `_next`,
`row_scope`, and `row_epoch`, and provides `cancel_supported` (false) /
`cancel` (croak) defaults; `Role::Async` adds `wait` and the destruction
policy. `one()`'s single-row enforcement finalizes the statement before
throwing so execution slots are always released. Statements invalidated
by reconnect/disconnect refuse further use and finalize without touching
the dead handle.

A statement handle also belongs to the process that created it. For a
native-async or aside handle, a copy inherited by a forked child croaks on
each operation that reaches the shared driver socket: `ready`, `result`,
`wait`, `cancel`, pulling a row (`next`, whose fetch runs against the
owner's handle even when the result was collected before the fork), and
the fork read path. State the owner already collected — a cached result, a
stored failure, a settled ready flag, exhaustion — still reads locally, and
destruction off-owner stays a silent no-op (§16.6). A forked handle guards
the same reads of the owner's result pipe, but its `cancel` off-owner is a
deliberate silent no-op rather than a croak, so a later fork's child cannot
signal the owner's child or release its slot; that no-op marks the inherited
copy spent, so a row pull after it also returns without touching the pipe
(§16.4).

### 16.1 Synchronous

The default. Executes immediately on the primary handle; the query event
completes at execution.

### 16.2 Native async

`async` uses the driver's native async on the primary handle
(dialect-gated). Exactly one may be in flight: starting another query,
transaction start/close, reconnect, and close block until it resolves or
cancels. `ready` polls; `result` blocks; cancel where the dialect
supports it. Completion **releases the async slot before delivering the
terminal query event**, so an `on_query` observer may issue a
(non-observed) nested query on the same Connection; deferred failures
likewise release the slot first, and a deferred failure is cached exactly
and rethrown on every subsequent use.

### 16.3 Aside

`aside` runs on a private, ORM-owned connection per statement,
**base-scoped** (§12.4), so it coexists with a transaction without
joining it. The private handle runs `on_connect`/`on_disconnect` hooks;
its query event is delivered in the parent; finalizing releases the
private connection.

Collecting an aside (or forked) result for a row the active transaction
already holds is unsupported (§12.4): the base-scoped result gets its own
identity cell, and the first read of that Row dies naming the situation.
Read the row inside the transaction, or collect the result after the
transaction completes.

> **Aside and fork completion belongs to the parent.** If a caller drops
> an unread handle, its destructor obtains the result and delivers the
> terminal observation; for aside work this may **block** until the
> private connection's query finishes. That cost follows from the
> completion contract: the system deliberately does not cancel silently,
> guess synthetic results, or add background cleanup to make destruction
> non-blocking.

### 16.4 Forked

`forked` runs the query in a child process on its own private connection,
streaming to the parent over an `Atomic::Pipe->pair(compression =>
'zstd')` pipe. Message protocol: a `result` envelope first (the driver
result; for a write, accompanied by `sent_values` — the exact unambiguous
post-deflation assignments proven by marked binds), then one `row` frame per row,
then a terminal `done` or `error`. The whole child body runs under one
eval; a child failure emits an `error` frame that the parent raises
(native database exceptions cross as a versioned transport record and are
rebuilt — §18.3; other child errors stay generic); EOF without a terminal
frame is a truncated-result error, never a silent short read. The parent
alone materializes Rows, updates state, and delivers the query event; the
child always hard-exits behind a guard.

Fork-specific rules: reap/cancel/clear are `owner_pid`-guarded — a later
fork's child inheriting the handle must not signal the owner's child or
release its slot. A forked write is limited to a bound row (bulk forked
writes croak) and maintains parent state via `on_finish` at reap, after
confirming a clean terminal frame (`set_done` drives the stream to its
terminal frame when nothing else did); a handle carrying `on_finish`
reports `cancel_on_destroy` false so destruction waits rather than
signalling mid-write; on child error or truncation `on_finish` is skipped
and the reap warns. Forked execution is the supported async emulation for
drivers without native support. Forked CAS is unsupported.

### 16.5 Row::Async

Single-row deferred reads return a `Row::Async` proxy: boolean-true while
pending or materialized, false once known empty or cancelled; forwards
`isa`/`can`/`DOES` to the eventual Row class; **swaps itself out in
place** (through the caller's argument alias) for the real Row on first
method use, `ready`, or `row`. It carries the exact eventual Row class
its Handle selected; materialization uses the same row-source /
identity-snapshot rejection matrix as every other path; `P()` on a
pending proxy croaks.

### 16.6 Destruction policy

An asynchronous handle's destructor never leaks an in-flight query: a
non-owner process returns immediately; a handle whose Connection is already
gone (possible only at global destruction, where Perl stops honoring
references) returns immediately too, because every finalization step —
cancellation support, the result fetch, releasing a private handle, the
terminal event — goes through the Connection; an invalidated handle
finalizes without touching the dead driver handle; a cancellable handle
whose destructor may abort cancels; otherwise it drives to the terminal
state — for aside, draining the result and delivering the terminal event
(§16.3). Inherited copies in a forked child touch nothing.

## 17. Iterators

`Role::Iterator` requires `from_generator` plus `next`, `first`, `last`,
`list`, `ready`.

> **Iterator construction goes through `from_generator`** — the single
> stable seam: a class method taking a required `generator` coderef (one
> item per call, undef when exhausted) and an optional `ready` coderef,
> returning a fully initialized instance of the selected class. Generated
> Iterator classes own a shim around the effective implementation
> (application-base overrides included), validate the returned object's
> class, and run Mixin `init` exactly once. `new` survives only as a
> positional convenience delegating to `from_generator`.

The stock `Iterator` is a lazy caching cursor: `next` advances; `first`
resets and re-walks the cache; `last`/`list` exhaust; `ready` proxies the
statement's readiness (always true without a readiness coderef); it
remains safely exhausted after its birth scope closes. Handles build
iterators from the effective `iterators_as` class for both row and
data-only reads, wrapping the statement's row pull (and Row
materialization outside `data_only`) in the generator.

## 18. Errors

QuickORM distinguishes caller errors (plain `croak`/`confess` strings —
not exception objects), native database failures (classified exception
objects), and aggregated failures (exact values retained in order).

### 18.1 Exception values

```
DBIx::QuickORM::Exception              value base, overloaded
├── DBIx::QuickORM::Exception::DB          classified database failure
└── DBIx::QuickORM::Exception::Aggregate   several errors from one operation
```

The base carries `message` (required), `location` (split from a trailing
`at FILE line N` when not supplied), `retry_count`, and append-only retry
`context`; it rejects unknown constructor keys, overloads boolean to
constant true and string to the readable message, and is never
constructed directly. `is_transient` is false.

`Exception::DB` adds `category` (default `unknown`), `sqlstate`, `dberr`,
stable `operation`, `dbi_method`, `statement` (bind values are never
retained; statements and driver messages may still contain sensitive
values), `source_name`, and `transaction_never_began`, plus per-category
predicates and `is_transient`. The last field is set only when a failed
managed begin is followed by a successful alignment probe confirming that no
database transaction exists. One-true-selector construction
(`unique_violation => 1`) is supported but predicates are the preferred
inspection API; competing selectors, or a selector plus an explicit category,
are rejected. It has a versioned, JSON-safe record form for fork transport,
degrading to generic text on an invalid record.

`Exception::Aggregate` holds an ordered `errors` list (two or more), a
`primary` that must be a member, optional `outcome`/`operation`; never
transient; stringifies as a numbered list marking the primary; a member
whose own stringification fails is contained.

### 18.2 Categories and classification

Categories: `unique_violation`, `foreign_key_violation`,
`not_null_violation`, `check_violation`, `deadlock`,
`serialization_failure`, `connection_lost`, `lock_timeout`, `unknown`.
The transient set — deadlock, serialization_failure, connection_lost,
lock_timeout — is what `is_transient` and default retry policies consult.
Transience describes the condition; it does not itself authorize replay,
and category `unknown` does not mean durability is unknown.

Classification (`Util::DBError`) is one pure utility over captured
scalars, in precedence: the driver's native error code (exact dialect
name, then family), SQLSTATE (`08*` short-circuits to `connection_lost`;
standard constraint/serialization/deadlock/lock states map directly),
dialect-specific then common message patterns, then `unknown`. No dialect
overrides the entry point.

### 18.3 The classification boundary

Promotion happens in exactly one place: the dialect's single-call DBI
wrapper (`_dbi_call`), which invokes one DBI method preserving context
and, on a plain (non-reference) failure, captures sqlstate/err at the
failure point — before tracing, cleanup, rollback, callbacks, or pings
can replace them — and throws a classified exception. **A reference error
is rethrown unchanged**; if classification itself fails, it warns and
propagates the original error. The classified surface: prepare, execute,
fetch (deferred fetches classify at collection); async/aside completion
and cancellation; managed begin/savepoint/release/commit/rollback; and
`dbh_call`. Connection establishment, schema introspection, SQL
construction, type conversion, inflation, validation, callbacks, and raw
`dbh` use are outside the boundary.

### 18.4 Aggregation

Each failure in a multi-phase operation (body, alignment, scope,
boundary, recovery, callback, cleanup) is captured chronologically and
tagged with its phase. **One error is rethrown as itself; two or more
become an Aggregate** whose `primary` is selected from recorded
provenance — the last structural-phase record, else the body error —
never inferred from message text. The transaction facade exposes the same
records non-fatally via `errors` (chronological exact values) and
`exception` (the original action error). Exact reference identity is
preserved within a process; fork transport necessarily reconstructs.
Pre-facade failures (begin, pre-facade scope cleanup) follow the same
rule.

### 18.5 False-overloaded values

QuickORM's own exceptions are never boolean-false. Foreign values with
false or dying overloads cannot be dropped either, because nothing tests
an error value for truth: every `eval` uses its own success flag under
`local $@`; branches use the flag, `exists`, `defined`, or `length`;
error comparisons use reference addresses; stringifying a foreign error
for diagnostics is itself wrapped ("could not be stringified"). This is
what lets reconnect quarantine (§5.4) promise that *any* transition
failure quarantines.

### 18.6 Retry

`auto_retry(\&code)` replays a replay-safe callback; the default policy
accepts native deadlock/serialization-failure/lock-timeout but **not**
connection loss (the operation may already have completed) — connection
loss retries only when a caller `retry_if` opts in. `auto_retry_txn`
requires an action coderef (a retry wrapper must never silently return a
live manual transaction) and runs each attempt as a fresh transaction,
replaying only when the transaction controller confirms a body-phase
failure with a complete confirmed rollback and no additional error; only
then is `Transaction->exception` tested against policy (default: any
native transient category). A classified transaction-start failure may also
reach policy when no Transaction facade exists and an alignment probe
confirms the database transaction never began; the caught begin error is the
policy candidate. If that probe itself fails, its error is warned without
replacing the original begin failure, and the begin failure gains no retryable
provenance. `retry_if` replaces the category test but cannot bypass provenance.
Commit, rollback, callback, recovery, joined-boundary, alignment, aggregate,
and unknown-outcome failures are never replayed.

Neither helper may start inside an open transaction. `count` is the
number of repeats (0 = one attempt, no retries; non-negative integers
only, validated before the callback runs). Recovery runs only after
policy approval with attempts remaining: approved connection loss
reconnects directly; other approved errors use a throw-safe health check
and reconnect only when needed; a recovery failure combines trigger and
recovery errors. The final failure rethrows the exact original value;
retry provenance (count + readable context) is appended in place to
native QuickORM exceptions only — foreign values are never wrapped.

## 19. Utilities

`DBIx::QuickORM::Util` exports on request: `load_class` /
`load_class_for_method` (prefix-aware loading; the latter accepts an
inline-declared class and probes a named constructor method),
`find_modules`, `merge_hash_of_objs` / `clone_hash_of_objs` /
`clone_plain_data` (cycle-preserving; blessed values atomic),
`column_key` (`join ', ' => sort @cols` — the canonical column-set
fingerprint), `valid_raw_primary_key` (§14.4), `literal_write_value`
(the single SQL-literal shape test, §1.3), `normalize_bool` (plain 0/1
without invoking overloads), `is_real_sql_default` (§7.3),
`mask` / `unmask` / `masked` (§14.6),
`named_sub` / `validate_method_name` / `validate_declared_name`
(the shared Table/Column `name`/`db_name` rule, §2.2),
`warn_safely` / `stringify_safely` (§5.6, §18.5),
`screen_dbi_result` (the single "the driver only recorded the
rejection in its own error state" screen, shared by the connect and
disconnect hook SQL entries and the dialect statements that consult
their own result, §5.6, §6.3), `parse_conflate_args` (§14.2), and
`debug`.

Submodules: `Util::Hooks` (hook normalization and invocation policy),
`Util::TableSelector` (selector normalization and catalog selection),
`Util::Type` (column-type assertions), `Util::DBError` (driver-error
classification), `Util::Mask` (lazy wrapper).

## 20. Invariants checklist

Rules implementers must preserve; each is specified in the sections
above.

1. The live database is canonical; declarations are winning overlays.
2. One ORM has one cached primary Connection; one Connection has one
   primary DBH at a time.
3. The Schema hash key, not `Table->name`, is a declaration's
   authoritative ORM name; Schema keys are tested by defined-ness.
4. One physical relation has at most one declaration in a Schema.
5. Schema growth is additive; retirement is structural; there is no
   metadata hot reload.
6. Query source and Row source are distinct contracts joined only by a
   proven Projection.
7. Caller SQL language is opaque to QuickORM; mandatory criteria travel
   separately and are rendered as an outermost AND.
8. A derived query uses the exact same connection-owned builder instance
   inside and outside.
9. Debug validation observes envelopes and never defines execution
   semantics.
10. Complete managed Row identity is exact connection epoch + exact
    source object + complete raw primary key.
11. Public Row facade reference identity is not Row identity; compare
    `row_identity` tokens.
12. One RowIdentity cell has at most one RowState per RowScope.
13. `stored` is raw database observation; inflation never rewrites it.
14. Pending raw, inflated, and literal representations remain distinct;
    stored-clear is explicit.
15. Row state is published only after a confirmed database outcome.
16. An unknown root outcome quarantines the Row epoch.
17. Statement materialization occurs in the statement's birth scope.
18. Identity maps and transaction effects do not retain otherwise
    unreachable Rows.
19. Runtime Mixins generate real subclasses and never become a
    wrapper/interceptor system.
20. Public `aside_dbh` is unmanaged; ORM-private aside/fork handles are
    managed; aside/fork completion belongs to the parent and dropping
    unread work may block.
21. Each generated statement has at most one terminal query event.
22. A DB exception is promoted only at an immediate database boundary;
    reference errors pass through unchanged.
23. Retrying a transaction requires proof that replay is safe.
24. Retired sources and stale-epoch Rows fail explicitly, never
    silently migrate.
25. Construction stages defining Row data before Mixin `init`; delete
    cleanup is unconditional even when callbacks throw.
26. Iterator construction goes through `from_generator`.
27. Explicit declared behavior over inference, everywhere (§1.3).

## 21. Deliberately outside this foundation

Not accidental omissions; do not add without an owner decision:

- database metadata replacement or hot reload;
- multiple ORM aliases for one physical relation;
- recursive/unbounded relationship autoload;
- rollback restoration of a structurally retired Table;
- a generic runtime wrapper, delegate layer, AUTOLOAD return processor,
  return classifier, or `unwrap`;
- action dispatch, `via` continuation, or automatic result rewriting;
- automatic cross-kind Mixin propagation;
- replay after commit, unknown outcome, or post-commit callback failure;
- transparent cache coherence for caller-managed raw DBI writes;
- GROUP BY / HAVING vocabulary on the structured Handle surface.

## Addendum 2026-08-02: remove the unused DDL hooks

The Type contract previously reserved a public method for choosing a
prospective SQL column declaration, and the schema DSL exported `sql()` for
recording prefix/infix/postfix DDL fragments. QuickORM has no schema-DDL
generator and never consumed either hook, so the owner removed them rather
than preserving unused extension surfaces. These are intentional compatibility
breaks against the earlier documented contract.

There are no replacement DDL hooks. A concrete SQL declaration obtained from
a declared or introspected Column is inbound storage metadata; it is distinct
from asking a Type or schema declaration to propose DDL.

## Addendum 2026-08-02: preserve explicitly typed `timetz` offsets

The initial subtype contract grouped explicitly typed PostgreSQL `timetz` with
ordinary clock-time conversion. `DateTime::Format::Pg` then parsed and emitted
only the clock portion, silently discarding the stored UTC offset after the
value was used. The owner ruled that explicit `timetz` must instead prefer the
formatter's offset-aware `parse_timetz` and `format_timetz` operations. A
formatter without those operations retains the ordinary time fallback, and
automatic `timetz` registration remains outside this work.

## Addendum 2026-08-09: limit standalone DSL cleanup ownership

Dynamic DSL cleanup removes only the exact wrapper it installed. It does not
restore a shadowed glob after user code replaces that wrapper; restoration
could overwrite a deliberate later definition, while exact removal contains
the temporary export without claiming ownership of subsequent package state.

## Addendum 2026-08-09: make `find_or_insert` an exact Handle operation

`find_or_insert` is an exact-data Handle operation rather than Connection sugar
for `one() // insert()`. Its managed transaction preserves one operation
boundary, and the Handle surface preserves source, relationship, and producer
context while rejecting inputs that cannot be exact lookup data. It does not
eliminate the cross-session lookup/insert race: a relevant database unique
constraint remains final authority, and a losing insert propagates its error
without an implicit retry.

## Addendum 2026-08-09: replace volatile write metadata

The earlier public Column `volatile` / `no_volatile` metadata combined two
different database-write effects into one flag. The owner intentionally
retired that compatibility surface in favor of Column `fills_on_insert` for
values produced when an insert omits a field, and Table `mutates_on_write` for
server behavior which may rewrite non-primary-key values during any write.

There are no compatibility aliases. Preserving the old names would keep their
ambiguous semantics alive and obscure which observation and cache-trust rules
apply to a given write.

## Addendum 2026-08-09: observe literal primary-key assignments narrowly

Literal primary-key assignments are no longer refused universally. They are
accepted only when that exact synchronous path receives the computed key
through trusted `RETURNING` and can publish or relocate the managed Row under
the observed identity. Bulk, deferred, CAS, and untrusted-returning paths still
reject them before SQL. There is no compatibility switch because the accepted
paths now carry the identity evidence the earlier universal rejection lacked.

## Addendum 2026-08-09: require producer write provenance

A field bind's internal `sent_value` is not, by itself, a stored observation.
SQL producers must mark complete assignments with `write_assignment => 1` and
exact CAS guards with `guard_observation => 1`; otherwise QuickORM clears
unproven cached state instead of trusting producer-shaped metadata. This trust
boundary has no compatibility switch because unmarked metadata cannot prove
what a custom statement stored.
