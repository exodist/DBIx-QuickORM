# Row value representations and write provenance

Date: 2026-07-19

## Task and trigger

The INFL experiment showed that putting inflated values into stored row data
made raw reads depend on access order and made scalar transforms unstable. Its
first cache design used a row-wide generation counter; review identified that
changing one raw field would then invalidate every typed field. Review also
identified that one `PENDING` map had the same representation ambiguity as the
old stored state: a value could be database-format data, an inflated Perl
value, or a SQL literal.

The task was therefore expanded to define the complete row-side value model,
implement field-local invalidation, preserve exact write values, distinguish
pending representations before SQL construction, and leave a clear boundary
for later work on the Handle APIs that accept hashes directly.

## Complete state shape

A row has five value maps:

| Map | Location | Meaning |
| --- | --- | --- |
| `STORED` | transaction frame | Raw database-format values fetched or recovered after a write. |
| `INFLATED` | row data, outside frames | Sparse cache of typed values derived from `STORED`. |
| `PENDING_RAW` | transaction frame | Authoritative raw snapshot for each unsaved data value. |
| `PENDING_INFLATED` | transaction frame | Disposable typed cache corresponding to `PENDING_RAW`. |
| `PENDING_LITERAL` | transaction frame | Explicit SQL expressions whose stored result is not yet known. |

`PENDING_LITERAL` is mutually exclusive with both pending data maps for a
field. `PENDING_INFLATED` never makes a row writable by itself: every such
entry has a corresponding `PENDING_RAW` entry. `DESYNC` remains a per-frame
map and is set when a refreshed `STORED` value changes under either pending raw
data or a pending literal.

## Getter precedence

The combined field readers use this precedence:

1. `PENDING_LITERAL` (returned as the literal marker because the result is not
   known until the database executes it).
2. `PENDING_RAW`, with `PENDING_INFLATED` returned or populated for an
   inflated read.
3. `STORED`, with `INFLATED` returned or populated for an inflated read.

Raw readers never deflate on demand. They return `PENDING_RAW` or `STORED`
unchanged. This makes both views stable and makes an inflated assignment fail
at staging time rather than unexpectedly during save.

## Setter contract

The generic setter, `$row->field(name => $value)`, classifies a value before
changing row state:

1. A value shaped like a SQL literal (a scalar reference or
   `[\'sql ?', @binds]`) is ambiguous and croaks with the explicit alternatives.
2. An untyped ordinary value is raw.
3. `undef` on a typed field is raw SQL NULL; its representation is neutral.
4. A blessed typed value is inflated.
5. Every other typed value is passed to
   `$type->qorm_value_type($row->conflate_args(...))`.
6. The classifier returns `raw`, `inflated`, or undef. Undef croaks and directs
   the caller to an explicit setter.

The explicit setters are:

- `$row->raw_field(name => $value)` — the caller asserts that the value is
  already in database format.
- `$row->inflated_field(name => $value)` — the caller asserts that the value
  is typed Perl data; it is deflated immediately.
- `$row->literal_field(name => $sql, @binds)` — the caller asserts that the
  string or scalar reference is SQL. Optional binds create the standard
  literal-with-binds form. Literal bind values continue through normal field
  binding and type handling.

`Role::Type` supplies a strict default `qorm_value_type` that returns undef.
The built-in policies are:

- JSON: non-literal references are inflated; scalar JSON is ambiguous because
  both raw JSON text and an inflated JSON scalar are scalars.
- DateTime: an unblessed scalar is raw; a `DateTime` or lazy mask is blessed
  and therefore inflated.
- UUID: a UUID string is inflated; a packed 16-byte value is raw for binary
  affinity; other values are unclassified.

## Staging, mutation, and writing

Deflation happens while staging an inflated assignment. Both pending maps are
then installed atomically; a classification or deflation exception leaves no
partial edit. `PENDING_RAW` is the write snapshot and
`PENDING_INFLATED` is only a read cache. If a caller mutates a reference after
assignment, the cache reflects that mutation but the raw snapshot does not.
The caller must assign the field again to stage the new contents. This avoids
hidden deflation work and lets transactions own a stable write value.

When a row is handed to `Handle`, its pending raw values are wrapped in the
existing `DBIx::QuickORM::Raw` marker. The bind path recognizes the wrapper and
sends the value without applying the column type again. Pending literals pass
through unchanged. Completed writes recover the post-bind values recorded on
the SQL bind descriptors; trusted `RETURNING` values override them. Forked
writes relay those exact values from child to parent. Thus `STORED` receives
database-format values without double-deflation and without trying to
reproduce a non-deterministic transform.

Cloning uses the raw effective view, deep-clones it, and stages it explicitly
as raw on the new row before classifying caller overrides normally. This
avoids double-deflation without trying to serialize lazy inflated values such
as DateTime masks whose implementation contains a coderef. Explicit literals
are extracted and restaged with their literal provenance intact.

## Cache invalidation and transactions

`INFLATED` does not use a generation counter. For a base-state merge,
`RowData` compares incoming raw fields that have cached inflations or pending
changes and evicts only changed cached fields; unobserved fields are replaced
without paying for a typed comparison. Transaction frames compare every
incoming field because a value may be inflated later in the transaction and
rollback must know to evict it. An identical refresh, an unrelated stored
update, or a pending-only transition does not invalidate other cached
inflations and does not retain obsolete inflated references longer than
necessary.

A transaction frame records the stored fields changed relative to the frame
below. Rollback evicts those fields because older raw values become visible.
Commit preserves their current cache entries and propagates the changed-field
set into an outer frame so a later outer rollback still evicts correctly. A
whole stored-state clear or row invalidation clears the complete stored
inflation cache. Pending raw, inflated, literal, and desync maps live in the
frames and merge or roll back together. Pending-map merges enforce per-field
exclusivity, so replacing a literal or inflated pending value with raw data in
a savepoint cannot resurrect the older representation when the frame commits.

## Alternatives rejected

- A row-wide generation counter was rejected because one changed field would
  invalidate all typed values and retain stale references until later reads.
- A single pending map was rejected because reads and writes could not know
  whether a scalar was already raw, already inflated, or SQL.
- Assuming every reference is inflated was rejected because SQL literals use
  scalar and array references.
- Assuming every blessed value can be raw SQL was rejected; SQL is now always
  explicit, while blessed typed values default to inflated.
- Deflating only during save was rejected because errors would arrive late,
  mutable caller references could silently change the write, and raw reads
  would perform conversion.
- Re-deflating after a write was rejected because transforms may be
  non-idempotent or non-deterministic.

## Deliberate follow-up boundary: Handle write APIs

This implementation establishes provenance for row setters and for a
Handle writing an already-staged row. It does **not** yet change how the
public Handle entry points interpret values in caller-provided hashes:

- `insert`
- `update`
- `upsert`
- `cas`

Those APIs currently reach SQL construction without the row setter contract.
The follow-up design needs to decide their full argument shape, whether they
share the same classifier and explicit wrappers/accessors, how literals and
CAS guards declare provenance, and how bulk operations represent per-field
intent. That work can be added as later commits without changing the row-state
model described here.
