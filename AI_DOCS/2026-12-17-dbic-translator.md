# DBIx::Class translator: concept (not started)

Status: idea under discussion, 2026-12-17. Nothing is built and nothing is
ruled. The owner said "we will pick it up later". The open decisions at the end
need the owner's rulings before any work starts.

## The owner's request, verbatim

> For migrations there might be situations where a codebase might have some
> legacy code using DBIx::Class, and new code using QuickORM, and a fe places
> where they interact, like rows being passed to functions. It might be nice to
> write a trnslation library, it can be given an ORM and the DBIc schema as
> arguments, then it can be given Rows, ResultSets, Handles, etc and convert
> them between their equivelents in the other, So if one system is using
> QuickORM and needs to pass a row to a legacy function that uses DBIx::Class,
> we can hand the row to the translator and ask for the DBIx::Class version of
> the row. Probably constructing it using the raw data to avoid the need for a
> query that we would need. For converstion to QuickORM we would probably also
> need to have an optional flag to say if the row is canonical or not,
> defaulting to not. --- evaluate, is there value, is it viable?

## Shape

A translator object is built from a QuickORM ORM and a DBIx::Class schema. It
converts objects between the two:

- QuickORM row to DBIx::Class row, and back.
- DBIx::Class ResultSet to QuickORM handle, and back, for simple queries only
  (see below).

Rows are built from the data already in hand, with no query.

## Value

- A migration path. Teams stay on DBIx::Class because moving means rewriting
  everything at once. A translator lets new code use QuickORM and convert only
  where it meets legacy code.
- It fits beside `DBIx::QuickORM::Manual::DBIC` (task-by-task mapping) and the
  warehouse bridge (two ORMs linked, `bridge` on `new()`).

## Rows: viable, no query either way

- **QuickORM to DBIx::Class:**
  - A stored row maps to `$source->result_class->inflate_result($source, \%raw)`,
    which is how DBIx::Class builds rows from fetched data. The result is in
    storage, and no query is sent.
  - A row that was never inserted (`vivify()`) maps to `new_result()`, which
    is not in storage.
- **DBIx::Class to QuickORM:**
  - `get_columns()` returns the stored values by column name. These are the
    same database values QuickORM reads, so they become the row data
    directly.
- **Canonical flag** (the owner's idea, default not canonical). It fits the
  existing model:
  - Not canonical: the row is built as non-canonical data. With
    `enforce_canon` on (the default), `update()` and `delete()` on it croak,
    so a possibly stale DBIx::Class copy cannot overwrite newer data.
  - `canonical => 1`: the data goes through the lookup table's `ingest()`
    like a normal read, so it becomes the canonical copy. Under `Identity`
    it replaces or agrees with the held copy.

Details the row half must handle:

1. **Table mapping:** match a DBIx::Class source to a QuickORM table by
   `$source->name`, with an override map for names that differ (schema
   qualified or literal names).
2. **Accessor vs column names:** DBIx::Class allows an accessor that differs
   from its column. Translate by column name only.
3. **Inflated columns:** `get_columns()` gives raw values, so each side keeps
   its own inflation. Both read the same database, so raw strings match (JSON,
   DateTime, booleans).
4. **Dirty DBIx::Class rows** (unsaved changes): copying them as stored data
   would be wrong. Open decision: croak, or carry them as pending changes on
   the QuickORM row.
5. **Partial rows** (a `columns` subset): QuickORM rows can hold some fields
   and fetch the rest when read, so this works.
6. **Prefetched related rows:** skip at first. Each related row can be
   translated on its own.

## ResultSets and handles: partly viable

- QuickORM's `where` uses SQL::Abstract syntax (`WhereBuilder::SQLAbstract`),
  like DBIx::Class. So a simple ResultSet translates: its `where` with the
  `me.` alias stripped, plus `order_by`, `rows` and `offset`. A simple handle
  translates the other way.
- Not translatable: `join` and `prefetch` by relationship name, custom
  ResultSet methods, `+select`, literal SQL with binds, `group_by` and
  `having`. Croak and name the attribute, never guess.
- Fallback that always works: run the query on the side that has it, then
  translate each row (for example `rows_from_rs($rs)`). That costs only the
  query the caller would have run anyway.

## Risk: two connections

DBIx::Class storage and the QuickORM connection are separate DBI handles, so
they hold separate transactions. A row written inside an open transaction on
one side is invisible to the other until commit, so translating it hands over
data the other side cannot see. Sharing one handle does not fix this: `new()`
refuses a handle with AutoCommit off, and the two transaction managers would
conflict. The docs must say to translate committed data, or accept that the
other side cannot see it yet.

## Where it lives

DBIx::Class is a heavy dependency. Options:

- A separate distribution, such as `DBIx::QuickORM::DBIC`. Leaning this way,
  since it keeps DBIx::Class out of this distribution's prereqs.
- A module in this distribution with DBIx::Class as an optional runtime
  dependency, the way the export formats treat Text::CSV.

## Rough size

- Rows both ways, with the canonical flag, table mapping and dirty-row
  handling: small to medium. Most of the work is tests against a real
  DBIx::Class schema.
- Simple ResultSet and handle translation plus the run-and-convert fallback:
  medium.
- Joins and prefetch by relationship: large. Leave out, at least at first.

## Open decisions for the owner

1. Separate distribution, or an optional module in this one.
2. Dirty DBIx::Class rows: croak, or carry the changes as pending changes.
3. First version: rows only, or rows plus the simple query half.
4. The translator's API names (constructor arguments, method names).
