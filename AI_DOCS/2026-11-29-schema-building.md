# Schema building

Spec for the `schema_builder` branch. Agent-facing. The 2026-11-30 entries in
`RULINGS.md` (per-dialect SQL pairs, `elective`, MySQL quoting, views from
handles) changed parts of it, and win where they differ. Every point here was
ruled by the owner in the 2026-11-29 discussion. `RULINGS.md` under
"2026-11-29 — Schema building" records the ones likely to be raised again.

## Goal and boundary

Write a database's schema (tables, views, types, extensions, settings) in
code, and turn it into SQL or create it. The term is "schema building",
never "deploy", except that the `new` option is named `deploy`.

- Schema building is for setting up databases and for people who would
  rather not write schema SQL by hand. Once the tables exist, the data read
  from the database (the scan) is the canonical source of truth.
- For a database that already exists, the schema definitions are ignored
  entirely.
- `schema { ... }` blocks do not run when their class loads. Their code is
  stashed and runs only when schema building is used, and the results are
  cached, so startup is never slower for them.
- The offline ORM (below) alone maps the definitions instead of a database,
  and only to generate SQL, test, and validate.

## Scope and commits

1. **Tables**: the plain (non-temp) DDL path, field and table options, real
   foreign keys, the DSL `schema` and `schema_sql`, `build_sql`,
   `build_schema`, and `new(deploy => 1)`.
2. **Views**: `view_sql`.
3. **ORM-level block**: `sql`, `extension`, `enum`, `setting`, and portable
   enum columns. Its own commit.
4. **Offline**: `db_map_from_schema`, `offline`, and views built from
   handles. Its own commit.

## Running it

- `My::ORM->new(..., deploy => 1)` creates the whole schema, then scans as
  usual. It assumes none of the schema exists and tries to create all of
  it. Any failure throws. There is no partial-schema support and no
  transaction around the build (a failed build on a new database is wiped
  and retried). Without `deploy`, `new` only scans.
- `My::ORM->build_schema(%connect_args)` is the class method underneath.
- `My::ORM->build_sql(dialect => $name, version => $v, tables => [...])`
  returns the schema as SQL with no connection: one string, or the
  statements in list context. `dialect` is required (the `db_type` keys:
  `postgresql`, `mysql`, `mariadb`, `sqlite`, `duckdb`). Without `version`
  the newest server is assumed. A version string becomes the dialect's
  number through a new dialect method. No file output.
- No method is installed on table classes.
- A build forces a rescan (the scan cache may hold the empty database).
- Values are quoted without a handle by a new dialect method (MySQL and
  MariaDB double backslashes).

## Order

Settings, extensions and types, then tables sorted by foreign keys (raw
tables join the sort through `depends`), then views (by `depends`), then raw
SQL placed after. Foreign-key cycles: create the tables, then add those keys
with `ALTER TABLE`.

## Table definitions

`DBIx::QuickORM::SchemaBuilder::Table` (already describing temp tables)
gains, for ordinary tables:

- `null => 0` (NOT NULL), `check => \$sql` on a field, `add_check(\$sql,
  name => ...)` and `add_unique(\@fields, name => ...)` on the table.
- `collate => $name | {postgresql => ..., mysql => ..., ...}` on a field,
  resolved like `db_type` (MariaDB falls back to `mysql`), the name quoted
  per database. Docs explain that collation names differ everywhere.
- Real foreign keys: `references => {table => 'field'}` writes a
  `FOREIGN KEY`, with field options `on_delete` and `on_update` (separate
  from the `references` hash, so a table named `on_delete` works). DuckDB
  croaks on actions it lacks. `add_foreign_key([fields] => $table =>
  [their fields], on_delete => ..., on_update => ...)` for compound keys.
  Temp tables keep map-only links.

DSL, in a table class (lowercase `:schema` tag):

    package My::ORM::Users;
    use DBIx::QuickORM::DSL qw/:table :row :schema/;

    schema {
        add_field(id   => db_type => 'integer', primary_key => 1, identity => 1);
        add_field(name => db_type => 'text', null => 0);
        add_index('name');
    };

    # or the table as SQL, one string or one per database
    schema_sql {postgresql => \'CREATE TABLE users (...)', mysql => \'...'}, depends => ['orgs'];

## Views

    schema { view_sql {postgresql => \'SELECT id, name FROM users WHERE active', mysql => \'...'}, depends => ['users'] };

A string or a per-database hash, with `depends`, created after the tables.
`SchemaBuilder::View` holds it. With the offline commit, a view can also be
built from a handle over the derived map.

## ORM-level block

In the `orm` class, its own commit:

    orm {
        schema {
            setting  search_path => 'app';              # SET, first, on the build connection
            extension 'pgcrypto';                       # CREATE EXTENSION / INSTALL+LOAD; croaks where none
            enum mood => [qw/happy sad/];
            sql \'CREATE FUNCTION ...', after => 1;     # or a per-database hash
        };
    };

Portable enum columns: a field's `enum => 'mood'` becomes the named type on
PostgreSQL and DuckDB, an inline `ENUM(...)` on MySQL and MariaDB, and
`TEXT` plus a `CHECK` on SQLite.

## Offline

Its own commit.

- `My::ORM->db_map_from_schema(dialect => ..., version => ...)` derives a map
  from the definitions (column types through the dialect's `field_facts`,
  keys, uniques, foreign keys, fill facts), then runs the usual map setup.
  It differs cosmetically from a scan (the database normalizes type names).
  Raw `schema_sql` tables are left out, and a handle naming one croaks, saying
  to define it with the builder.
- `My::ORM->offline(dialect => ..., version => ...)` is an ORM over that map
  with a stand-in connection that holds the map and the dialect and croaks
  on anything that would send a query. Handles build SQL as usual, binds
  written in through the handle-free quoting.
- A view built from a handle adds its own record to the derived map, so
  views over views work.

## Out of scope, TODO

- A tool that diffs a scanned database against the definitions and writes a
  migration (needs type normalization).
- An option to wrap the build in a transaction.
- Partial schemas.

## Deferred blocks

A `schema { ... }` block's code is stashed when its class loads. Calls to
keywords inside it are bound to their globs when the block is compiled, so
the DSL's keyword cleanup (which deletes the stash entries) does not break
them (verified). The keywords check that their block is running, so when
schema building runs a stashed block, the DSL marks a `schema` block as
running for the duration. The builder is also passed as the block's first
argument, for method-call style.
