# SQL-Type and DateTime Contracts

## Task

Reconcile the SQL-type and DateTime contract work from the earlier Experiment
12 with the current Projection, Source, Row, and SQL-producer foundations.

## Decisions

- Remove the unused `qorm_sql_type` Type hook and `sql()` schema DSL keyword.
  Both proposed SQL declarations or fragments for schema DDL, but QuickORM does
  not generate DDL and had no call site for either. Concrete declarations
  carried by Columns are inbound storage metadata, not a replacement generator
  hook.
- Preserve the current architecture as authoritative rather than copying the
  older experiment's Handle-only and SQLAbstract-only paths.
- Reject `group_by` and `having` at every maintained public producer operation
  that implements the operation. Core operations retain their established
  producer-local diagnostics; shared COUNT/UPSERT roles use one common message.
  Narrow SQLAbstract continues rejecting COUNT/UPSERT as unsupported
  operations. The SELECT guards are deliberate handoff points for the future
  aggregate contract; non-SELECT guards remain.
- Preserve the current four-slot, class-aware lazy Mask while rejecting public
  array dereference. Internal slot reads locally bypass overloading, hash
  dereference still delegates, and a failed array dereference does not inflate.
- Use one real-SQL-default predicate for introspection and declared Columns.
  A real declared server default makes a Column `fills_on_insert`; explicit
  false persists through clone and winning merge. This wording supersedes the
  original `volatile` contract, which was later removed in favor of direct
  database write effects.
- Carry concrete SQL declarations separately from normalized Type and affinity
  metadata through Columns, Sources, Projections, Row conflation, and bind
  deflation. Distinct Row-source materialization checks affinity and known SQL
  declarations by default. `check_row_source_storage(0)` bypasses only that
  storage block; field mapping and semantic Type identity remain mandatory.
- Infer UUID storage from that concrete declaration: native/text declarations
  remain canonical strings, while binary/blob declarations use packed 16-byte
  writes and predicates unless an explicit Column affinity wins. Existing
  textual UUIDs in permissive binary storage remain readable through inflation,
  but intentionally receive no compatibility lookup or migration path.
- Dispatch the lazy DateTime Type by the concrete SQL declaration. Date, clock
  time, and year use their own conversions; other or unknown declarations keep
  full-datetime behavior. Formatter-family methods win, with strict ISO
  fallbacks for missing date/time methods. Clock-time fallback retains up to
  nanosecond precision and rejects MySQL duration forms, which require an
  untyped column or custom duration Type. Explicit `timetz` prefers the
  formatter's offset-aware operations and falls back to ordinary time dispatch,
  but automatic `timetz` registration remains outside this task.
- Add `is_data_only` and `is_distinct` as read-only Handle state predicates.
  The existing same-named-without-`is_` methods remain immutable builders;
  their no-argument behavior is unchanged.

The implementation commits apply these decisions to storage metadata,
DateTime subtype dispatch, declared-default insert filling, and producer clause
rejection.
