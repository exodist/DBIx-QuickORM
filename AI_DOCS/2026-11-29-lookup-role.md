# Lookup table role, Scoped and Unchecked

Design record for the `lookup_role` branch. Agent-facing. `RULINGS.md`
("2026-11-29 — Lookup table role, Scoped and Unchecked") records the calls
likely to be raised again. `ARCHITECTURE.md` section 6 has the current design.

## Trigger

The owner wanted the lookup table's jobs (row cache, canon check, row state)
separated, a role so others can subclass or replace it, and two alternatives
that skip key building and state they do not need: one guarding only
transaction boundaries (DBIx::Class-like rows), one checking nothing.

## Shape

- `DBIx::QuickORM::Role::LookupTable`: what the Connection calls. The
  transaction events keep their old names (`begin_root`, `push_level`,
  `commit_level`, `rollback_level`, `clear_txn_levels`), sent after the
  Connection's own stack changes. Defaults: `differ`, `canon_reason` (moved
  from `Connection::_canon_reason`), `lookup_value` (replaces the Connection's
  call to Identity's private `_find` with an assumed key format).
- `DBIx::QuickORM::LookupTable`: thin base class. Weak connection, settings
  taken from it, and `_stored_status` (deleted/not_in_db from RowState),
  shared by Identity and Scoped.
- `LookupTable::Identity`: the old class, minus row state, notes, and
  `in_txn` (now the private `_in_txn`, its own levels). `merge_or_replace`
  is its policy hook. `update_entry` is public.
- `LookupTable::Scoped`: tokens per level in an instance fieldhash, forwarded
  on savepoint commit, marked outside on root commit, dead on rollback.
- `LookupTable::Unchecked`: every role method a no-op.
- `DBIx::QuickORM::RowState`: the shared fieldhash plus a per-Connection
  journal driven by the Connection's transaction code. The Connection marks
  the row data it is given. A lookup table marks only hashes it holds.
- `DBIx::QuickORM::Debug`: caller slot, notes, last clears. Built only for
  `debug => 1`. Its `note_deleted` always overwrites, so a delete a rollback
  undid cannot lend its frame to a later one.

## Roads not taken

- **Scoped tagging outside rows** (per-connection generation, per-table
  generation bumped on commit, or per-key commit generations). Each needs a
  fieldhash write per outside row. The table version also makes every held
  row of a table stale after any transaction writes it, and the key version
  grows a map with no safe point to prune. Rejected for cost.
- **Finer merge hooks** (`accept_partial_read`, per-field compare). Rejected
  for speed and API surface. Added later as role-free Identity methods if a
  real subclass needs them.
- **Croaking on cache options without a cache.** Would make switching
  `lookup` break working code.
- **Caller slot on the Connection or the ORM.** The ORM is unreachable from
  the Connection. A Debug object costs nothing when off and has room for more
  debugging later.
- **Shipping the conformance test** now. Kept in `t/lib` until an outside
  implementation exists.
- **Base class consuming the role.** Role::Tiny checks `requires` at
  composition, which a base without the methods fails. Each implementation
  composes the role in its own root class, since composing it again in a
  subclass would replace the parent's overrides with the defaults.
