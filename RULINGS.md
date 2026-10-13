# RULINGS.md

Decisions this project's owner has already made. A recorded ruling stands
until the owner changes it.

Read this file when a decision is in front of you, not for general context.
When new evidence — a bug report, a pull request, a user request, a changed
constraint — suggests a ruling needs revisiting, flag it for the owner rather
than acting against it. See `~/projects/Agents/AGENTS.md` under "Rulings".

Newest first. Each entry gives the date, what was ruled, and enough evidence
for the next reader to judge whether the situation has changed.

Only decisions that could be raised again belong here — contentious calls,
questions likely to recur, and rulings that may need revisiting when
circumstances change. Routine decisions nobody will ever question stay out;
see `~/projects/Agents/AGENTS.md` under "What earns a place in `RULINGS.md`".

---

## 2026-10-12 — The MVP ships JSON, UUID, and DateTime types

**Ruling: the MVP ships three built-in types: JSON, UUID, and DateTime. Types
are still attached explicitly per column; none is chosen from `db_type`.**

The agent recommended JSON only, since it alone exercises the hard parts of
the type interface (ambiguous plain strings, non-idempotent deflation) and the
other two are additive later. The owner chose all three. Accepted cost: a
dependency or more per type, UUID storage that differs by declared type (text
versus 16 bytes), and DateTime formats per backend, including MySQL `TIME` as
a duration and time zone offsets.

Revisit if: per-backend DateTime work stalls the MVP.

## 2026-09-22 — DBD::MariaDB is the only MySQL-family driver

**Ruling: MySQL and MariaDB servers are reached through `DBD::MariaDB` only.
`DBD::mysql` is unsupported. Drivers are validated in one place: once any
connection form yields a handle, its driver name is looked up in the table of
supported drivers, and anything absent croaks naming the supported drivers.
No DSN parsing and no driver-specific rejection branch.**

`DBD::mysql` has broken or undesirable behavior that cannot be fixed
compatibly, which is why `DBD::MariaDB` was forked from it. This is new
development with no legacy callers, so there is no compatibility reason to
support both. The driver is unrelated to the server flavor: MySQL versus
MariaDB behavior is chosen from the server, never from the driver.

Connecting before rejecting a `dsn` is accepted; a second, pre-connect check
would duplicate the logic.

Reaffirmed 2026-10-12 for the MVP, over a draft plan that proposed supporting
`DBD::mysql` on request. Support can be added later if a need appears; it may
never be needed.

Revisit if: enough users ask for `DBD::mysql` support.

## 2026-09-22 — Every backend from the first cut

**Ruling: SQLite, PostgreSQL, MySQL, MariaDB, and DuckDB are built together
from the start, beginning with connection and map scanning. Do not narrow the
first cut to fewer backends. MySQL and MariaDB are separate families that may
share code where they behave identically. Percona and MySQL Community are not
split; their differences are version, not flavor.**

An agent recommended SQLite plus PostgreSQL first. The owner chose every
backend so the design cannot bake in assumptions that fail on some backend,
which would force major refactors later. The earlier implementation supports
each of them and serves as prior art.

MySQL and MariaDB are already diverging and are expected to diverge further,
so treating them as one family would force a split later.

Revisit if: the owner changes the supported backend set.

## 2026-09-22 — The database map is one object

**Ruling: the database map is a single object holding plain nested data, with
all map query methods on it. No separate table, column, or link objects.**

The earlier implementations used one object per table, column, and link.
Foreign keys belong to two tables, so they needed back-references, schema
pointers, or duplicated storage, and a key naming an unscanned table needed
pending-link machinery. Captured table and link objects also went stale.
One object stores each foreign key once, lets a key name a table not in the
map, and dumps to a module as plain data. Methods are added only as a real
caller needs them.

Clarified 2026-10-12: handles and rows use thin source objects (one class for
tables, one for subqueries, behind a source role). A table source holds only
its name and the map and answers from the map; it stores no schema facts, so
it does not break this ruling.

Revisit if: working with the map code shows the single object is not working
out. The owner expects to reassess after seeing it. A thin per-table view
over the same data can be added later without changing storage.
