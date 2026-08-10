# Perl update generators and conflict-only upsert values

## Trigger

The earlier update-hook experiment proved useful, but its metadata name,
upsert payload, and empty-update behavior no longer matched the current
database-canonical write architecture. The write-effects work also made it
important that generated values use the established Type, literal-readback,
and stored-clear paths instead of a parallel cache contract.

## Decisions

Columns store update generators as `perl_on_update`. The public DSL remains
the ergonomic `on_update`, matching the existing `default` to `perl_default`
split. `touch_on_update` is exact sugar for a static
`CURRENT_TIMESTAMP` literal. A direct recognized literal is normalized at
declaration time to the same callback shape as dynamic behavior; there is no
second static-hook registry.

Update generators share the Perl write-generator result contract: callbacks
run in list context, no results skip, exactly one result supplies the value
including `undef`, and multiple results fail before SQL. Explicit caller or
pending fields suppress a hook by key existence. Generated values enter the
ordinary Type or literal pipeline.

Hooks augment ordinary updates, Row saves, CAS SET values, and only the
conflict-update arm of upsert. Ordinary `update({})` and `cas($guard, {})`
remain errors so accidental empty data cannot become an implicit touch; the
separate touch APIs own intentional hook-only writes.

`touch()` is the explicit Row/Handle update operation whose initial change set
may be empty. It shares the ordinary update engine, includes existing pending
data for a Row-bound call, injects hooks exactly once, and still rejects the
operation before SQL if no writable value results. No-argument Row `update()`
writes pending data but rejects an empty Row; `save()` keeps its no-op behavior.

`touch_cas($input)` is separate from ordinary `cas($input, \%changes)` so an
accidentally empty changes hash cannot request a write. It selects pending data
from the CAS RowState, injects hooks once with pending-key precedence, requires
a final assignment, and then runs the ordinary CAS guard analysis, result, and
Row-state pipeline. Its private intent is control data, never an assignment
sentinel or producer input.

CAS resolution now retains the exact execution handles before asking a
deferred statement for its result. This keeps ordinary and touch CAS affected
counts available after aside finalization removes those handles from the
public statement wrapper.

Upsert producers accept a distinct `conflict_update` hash. Both maintained
producer paths derive the normal conflict set from the insert payload, overlay
these conflict-only values, remove primary-key assignments, and only then add
any required no-op fallback. The Handle snapshots caller-supplied fields before
`perl_default`, so an insert default does not suppress an update hook on the
same Column.

An upsert callback necessarily runs before the database reveals which arm
wins, just as a CAS callback runs before its guard outcome. Its result may be
unused. Conflict-only values never enter the insert list, and unobserved fields
are cleared from cached stored Row state because the executed arm is unknown.
Pending proposals for conflict-only fields are preserved: portable completion
cannot identify the winning arm, and clearing them unconditionally would lose
caller state when the insert arm did not use the callback result. A pending
proposal remains the explicit unsaved view over the stored database result.

Execution-envelope provenance keeps three independent concepts separate:
field/type metadata, a complete plain write assignment, and an exact CAS guard
observation. The executor records database-format `sent_value` data once.
Assignment synchronization consumes only `write_assignment`; a successful CAS
retains untouched typed guard state and compares typed guard advancement from
`guard_observation`. Internal semantic JSON therefore marks assignments and
predicates differently, and query observers publish binds in `param` order
rather than producer-array order.

A conditional statement may contain more than one complete assignment bind for
the same field. QuickORM publishes that field only when the database-format
observations agree. If independently executed Type deflations produce
different insert- and conflict-arm values, the winning arm is not portable to
infer, so cached state is cleared for lazy database readback.

Exact provenance is optional for custom producers, but absence is never filled
by calling a Type a second time. For an analyzed ordinary guard without a
marked bind, advancement is not claimed from mixed or synthesized values and
an untouched guarded field is cleared for lazy database readback after a win.
The same database-canonical fallback applies to plain writes: absent
`write_assignment`, application input is not a raw observation. Non-key state
is cleared; primary-key identity requires exact assignment provenance or a
trusted database-returned key. An ordinary `undef` CAS equality is already an
exact SQL `IS NULL` observation and therefore needs no bind marker.

## Alternatives rejected

- Keeping metadata named `on_update` would blur Perl generators with future
  server-side on-update metadata.
- Maintaining separate static and dynamic execution paths would duplicate
  validation and result handling.
- Treating an empty update or CAS hash as a touch would hide accidental caller
  omissions; explicit `touch` and `touch_cas` are the clearer APIs.
- Folding conflict hooks into the insert payload would execute the wrong SQL
  semantics and incorrectly suppress database insert defaults.
