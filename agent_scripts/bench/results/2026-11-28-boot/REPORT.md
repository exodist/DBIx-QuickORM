# Startup: QuickORM vs DBIx::Class at 10, 100 and 1000 tables

Run 2026-11-28 on Abydos (32 cores), QuickORM master 39e22ab6. Each backend started with the one-minute load
under 1.5 and ended under 1.9 (`load.txt`). Versions are in `env.txt`, every number in `tables.md`, raw
runs in `*.jsonl`.

## What was measured

`boot/boot.pl` builds three databases per backend, with 10, 100 and 1000 tables. Tables rotate through four
shapes so every size has the same mix:

- entity: auto-increment pk, unique email, unique string uuid, timestamps, boolean, numeric, JSON
- child: foreign key to an entity, text, date, binary uuid, JSON
- link: compound primary key of two foreign keys
- keyed: string uuid primary key, foreign key, compound unique key

It also writes, for each size, a QuickORM class tree (an ORM class plus one table class per table, naming the
table and its JSON columns, with keys and relations left to the scan) and two DBIx::Class trees (a schema plus
one Result class per table, with columns, keys, unique constraints and `belongs_to`/`has_many`).

Each configuration starts in a fresh perl process, loads its code, builds the ORM or schema, connects, finds
row 1 of the first table and reads its timestamp's year and a value from its JSON, inflated where the config
inflates. Every config must read the seeded values (year 2026, JSON value 42) or the run stops. One untimed warmup, then the median of 5
runs. Wall is the whole process as seen from outside, including the `/bin/sh` that starts it, a constant for
every config. Load, build and query are timed inside it. Each is its own median, so they need not add up to
the median wall.

| config | what it does |
|---|---|
| dbi | DBI alone: the floor |
| qorm_scan_raw | `DBIx::QuickORM->new(connect => ..., autotype => undef)`: the scan with no types, nothing inflated |
| qorm_scan | `DBIx::QuickORM->new(connect => ...)`: the scan with its default types |
| qorm_classes | the generated QuickORM ORM and table classes |
| dbic_plain | DBIx::Class Result classes with no inflation |
| dbic_inflate | the same classes, inflating what QuickORM inflates here |
| dbic_loader | DBIx::Class::Schema::Loader building the schema from the database at connect, in memory, no inflation |

What QuickORM inflates on this schema, and so what `dbic_inflate` inflates: dates and timestamps to DateTime
(InflateColumn::DateTime in DBIx::Class, a Lazy wrapper in QuickORM) and JSON through Cpanel::JSON::XS, the
library both use. On MariaDB `dbic_inflate` also decodes the JSON that `qorm_scan` reads as text (see
below), a cost of microseconds. QuickORM's UUID type only changes binary UUIDs, and its scan does not type the binary
columns here, so neither side converts UUIDs. On MariaDB the scan does not see JSON columns as JSON (MariaDB
declares them as text), so `qorm_scan` reads that value as a string there. The class tree names them.

Schema::Loader 0.07053 has no DBD::MariaDB driver, so on MariaDB the loader connects through DBD::mysql. That
is what a DBIx::Class user would do. Some of its 74 s at 1000 tables may be DBD::mysql or MariaDB
`information_schema` cost rather than the loader alone.

## Results (process wall, ms)

| backend | config | 10 tables | 100 tables | 1000 tables |
|---|---|---:|---:|---:|
| SQLite | dbi | 16 | 16 | 19 |
| | qorm_scan_raw | **38** | **40** | **87** |
| | qorm_scan | 104 | 107 | 159 |
| | qorm_classes | 107 | 120 | 274 |
| | dbic_plain | 60 | 79 | 388 |
| | dbic_inflate | 115 | 142 | 523 |
| | dbic_loader | 163 | 509 | 6775 |
| PostgreSQL | dbi | 20 | 20 | 19 |
| | qorm_scan_raw | **49** | **54** | **110** |
| | qorm_scan | 117 | 120 | 187 |
| | qorm_classes | 118 | 134 | 300 |
| | dbic_plain | 69 | 86 | 399 |
| | dbic_inflate | 124 | 148 | 532 |
| | dbic_loader | 265 | 1149 | 11925 |
| MariaDB | dbi | 17 | 17 | 17 |
| | qorm_scan_raw | **40** | **46** | **125** |
| | qorm_scan | 106 | 112 | 199 |
| | qorm_classes | 107 | 127 | 310 |
| | dbic_plain | 63 | 82 | 390 |
| | dbic_inflate | 117 | 143 | 528 |
| | dbic_loader | 183 | 1283 | 73986 |

Spread (max minus min over the median) was under 10%, except dbi, which moves about 3 ms on a 16 ms base, and
six rows between 10% and 13.2% (PG qorm_scan at 10, PG dbic_loader at 10 and 100, MariaDB qorm_scan_raw at 10
and 1000 (just under), MariaDB dbic_inflate at 100).

## Findings

1. **Like for like, QuickORM starts faster at every size.**
   - Inflating the same types: `qorm_scan` beats `dbic_inflate` by 6 to 10% at 10 tables, 23 to 32% at 100,
     and 2.7 to 3.3x at 1000.
   - Inflating nothing: `qorm_scan_raw` beats `dbic_plain` by 1.4 to 1.6x at 10 tables, 1.6 to 2.0x at 100,
     and 3.1 to 4.5x at 1000.
2. **The QuickORM scan grows slowly.** With types, 104 to 117 ms at 10 tables and 159 to 199 ms at 1000.
   Without, 38 to 49 ms and 87 to 125 ms. DBIx::Class with classes grows to about 390 ms (plain) or 530 ms
   (inflating) at 1000, most of it compiling the Result classes (260 to 337 ms of load).
3. **Default types cost QuickORM 65 to 76 ms, mostly DateTime.** The gap between `qorm_scan` and
   `qorm_scan_raw` is nearly constant across sizes. The default `autotype` list loads
   `DBIx::QuickORM::Type::DateTime` on every build, whatever the schema holds, and it eagerly loads DateTime,
   three DateTime::Format modules and their Specio and Params::ValidationCompiler stack (119 modules, about
   62 ms on its own). DBIx::Class's InflateColumn::DateTime loads DateTime on the first inflated read
   instead, which is the 54 to 60 ms first query of `dbic_inflate` (4 to 6 ms in `dbic_plain`).
   - Loading DateTime on first use in QuickORM too (the lazy-datetime branch) would put a scan that reads no
     date at startup near `qorm_scan_raw`. One that does read a date would pay about the same 55 ms in its
     first query, as DBIx::Class does.
4. **DBIx::Class wins only against QuickORM with types and DBIx::Class without.** `dbic_plain` beats
   `qorm_scan` by 43 to 47 ms at 10 tables and 28 to 34 ms at 100, and beats `qorm_classes` by similar margins.
   That is not like for like: QuickORM is inflating and loading DateTime there, DBIx::Class is not.
5. **Schema::Loader is not a practical runtime scanner at scale.** Against `qorm_scan` it is 1.6 to 2.3x
   slower at 10 tables, 4.7 to 11.4x at 100, and 43 to 372x at 1000 (6.8 s SQLite, 11.9 s PG, 74 s MariaDB),
   while inflating nothing. It is complete enough to be useful: checked on a small SQLite schema it found
   single and compound primary keys, unique constraints, both sides of each relationship and the column types
   (with a warning when it could not name a second relationship to the same table). It is built for
   generating classes once, not for starting an app.
6. **QuickORM's class trees are slower than its scan at 1000 tables** (226 to 263 ms build vs 116 to 156).
   An ORM class still scans: `new` loads its table classes and merges what they declare onto the scan. So
   the build pays for the scan, for compiling 1000 table modules, and for applying them. Load stays flat at
   27 ms because the table classes load during build. That cost may be worth a look of its own.

## Caveats

- Databases live on tmpfs throwaway servers (DBIx::QuickDB), so catalog reads are cheaper than on a real
  disk. That favors the scanners slightly, mostly the loader at 1000 tables.
- The generated classes are written as each ORM's documentation suggests, with no tuning for startup.
- One find is the only query. Startup with lazy work (DBIx::Class compiles some accessors on first use)
  could shift the costs of later queries, which this does not measure.
