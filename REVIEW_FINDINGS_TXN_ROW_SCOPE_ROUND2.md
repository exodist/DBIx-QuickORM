# Code review — round 2 (re-review after fixes)

Reviewer pass: 2026-07-20. Target branch `txn-row-scope-rewrite`, base master
`05edc7dd`. This re-reviews the fixes applied in response to
`REVIEW_FINDINGS_TXN_ROW_SCOPE.md`. History was amended (the original 8 commits
were rewritten in place, not appended), and tests were added alongside each fix
(`identity_map.t`, `row_scope_primitive.t`, `row_state_scope_primitive.t`,
`transaction_audit.t`, `join_row_subrows.t`, `stable_row_facade.t`,
`row_scope_transactions.t`). Tests assumed green (not re-run).

Every fix below was verified by reading the amended code, not just the diff
summary. The round-1 finding IDs (F1…F14) are preserved.

## Verdict

Strong response. All MEDIUM-and-above findings are resolved and independently
verified. Two low-severity residuals remain, both a deliberate/scoped decision
rather than a defect. No new regressions were introduced by the fixes.

Recommendation: **mergeable** once the two residuals (R1, R2) are ruled on.

---

## Resolved and verified

### F1 — MED-HIGH — Post-commit partial merge — RESOLVED (verified)
`_prepare_identity_plan` now computes `@invalidated_claims` (claims matching a
child invalidation) and carries them in the plan; `_apply_identity_plan`
(`RowScope.pm:974`) issues `$map->remove(...)` for those keys **before** the
`tombstone`/`install` phases. Verified the fix is sufficient, not just relocating
the croak: `IdentityMap::remove` (`IdentityMap.pm:193-204`) is called by apply
with **no** `$row` argument, so its different-facade guard
(`return 0 if $row && $current && $current != $row`) is skipped and it evicts the
stale live parent entry unconditionally, clearing both the entry and any
tombstone. The subsequent `install(..., revive => 1)` then sees an empty slot and
cannot hit the `IdentityMap.pm:179` collision croak. This is round-1 fix
direction (1): apply no longer depends on `_invalidate_local_rows`'s
PK-derivation to clear invalidated claim keys.

### F2 — MED — Detached snapshot mutated/queried by read-path — RESOLVED
`Row.pm:778` adds `return undef if $self->_detached;` at the top of the
lazy-fetch branch, before the SELECT and `observe`/`_row_invalidate`. A detached
snapshot asked for a non-projected field now returns undef instead of querying or
invalidating itself.

### F3 — MED — DESTROY throws via async guard — RESOLVED (verified end-to-end)
`_claim_finalization` (`Connection/Transaction.pm:656-668`) now branches on
`in_destroy`: an explicit close still throws the async-active guard, but a
DESTROY dooms the scope and root, sets `$ran`, warns
("will be rolled back after the active async query finishes"), and returns 0 —
no `die` in `DESTROY`. Verified the deferred rollback actually completes: the new
`clear_async` hook (`Connection.pm:273`) calls `_unwind_abandoned_scopes`, which
resolves the dead-slot transaction with a real dialect `ROLLBACK`
(`_txn_resolve_boundary(..., 'rolled_back')`) and pops both stacks once the async
query finishes. `$ran` is set before the early return, so the later unwind cannot
double-resolve.

### F5 — LOW-MED — `has_stored` true for empty map — RESOLVED
`RowState.pm:163` now tests `ref eq 'HASH' && keys(%{...})`, matching
`has_pending`. The `cache_lookup` skip guard can no longer treat an emptied
STORED as an adequate observation.

### F6 — LOW — `IdentityMap::move` equal-key entry drop — RESOLVED
`IdentityMap.pm:261-264` wraps both the old-key delete and the tombstone in
`if ($old_key ne $new_key)`, matching `_move_deferred`. An equal-key move now
preserves the entry.

### F7 — LOW — Nested savepoint commit under a doomed root — RESOLVED
`_classify_outcome` (`Connection/Transaction.pm:706-711`) now consults the root
scope's `rollback_only` (`_row_scope_stack->[1]`) when the closing scope's own is
undefined, forcing the child to `rolled_back` under a doomed root. The
closing-scope reason still takes precedence when present; no double-count when
the closing scope *is* the root.

### F8 — LOW — Detached save/insert/insert_or_save not rejected — RESOLVED
`Role/Row.pm` adds `_assert_mutable` to `insert_or_save`, `insert`, and `save`.

### F9 — LOW — Join::Row bulk accessors die on outer-join miss — RESOLVED
The six bulk accessors now route through the new `_subrow_fields` → `_subrow_field`
(`Join/Row.pm:441-450, 466-471`), which returns undef for a known-but-absent
LEFT-JOIN component instead of dereferencing undef. `_split_field` is now a
proper method with an empty-proto croak, and the new privates have POD. Bonus:
removed six lines of near-duplicate code.

### F11 — LOW (inert) — Out-of-scope facade flagged retryable — RESOLVED
`_build_finalizer` (`Connection/Transaction.pm:636`) now ANDs
`!$txn->in_destroy` into the retryable predicate.

### F12 — LOW (dead) — Fork/STH scope fallback would stamp current — RESOLVED
Both `STH.pm` and `STH/Fork.pm` drop the
`ROW_SCOPE //= ..._current_row_scope` fallback entirely; the birth scope must be
supplied explicitly (Handle always does), removing the latent mis-stamp.

### F13 — LOW (latent) — RowState construction exclusivity — RESOLVED
`RowState::init` (`RowState.pm:205-211`) croaks on a field present in both
pending-raw and pending-literal, and on a pending-inflated field with no
pending-raw backing.

### F14 — clarity/doc — RESOLVED
Comment added on the `lookup_identity` dead-slot lookup; `is_ancestor_of` POD no
longer overstates an `active` guarantee; `Row.pm` POD gains `=item`s for
`_stored_handle`/`_cas_state`/`_lineage`/`_detached`; `Connection/Rows.pm`
`confess` calls converted to `croak` (and `confess` dropped from the import).
Also picked up the round-1 SUSPECTED `cas_lost` undef-ancestor deref: `Rows.pm`
now croaks "CAS loss requires an ancestor stored observation" when no valid
stored ancestor exists.

---

## Residuals (rule on these)

### R1 (was F4) — LOW — IdentityMap tombstones are still never swept
The dead-`ROWS`-slot growth is fixed: a new `+row_operations` counter drives
`_row_tick` (`RowScope.pm:987-999`), which prunes up to 64 collected lineage
slots every 32 installations, and `_release` resets the counter. **However, the
IdentityMap `TOMBSTONES` hash is still only cleared wholesale at scope release,
never swept.** For transaction scopes this is bounded by the scope's lifetime,
but the **permanent base scope** accumulates a tombstone per distinct deleted or
rekeyed identity for the entire connection epoch — a slow, unbounded growth on a
long-lived, high-delete connection, released only on reconnect.
- Fix direction: give IdentityMap a `_tick`-style amortized tombstone sweep, or
  cap/expire base-scope tombstones.
- Minor note: `_row_tick` iterates with `each` while `install_state` inserts keys
  between calls, so slots may be skipped or revisited across rounds — benign for a
  best-effort sweep (never deletes a live slot), but worth a comment.

### R2 (was F10) — LOW — base-born aside/forked `next()` blocked by root rollback-only
Unchanged and unannotated. A base-born aside/forked stream, carried into a
transaction whose root later becomes rollback-only, croaks
"The managed transaction is rollback-only: …" on `->next` (via
`_assert_row_scope` → `_assert_transaction_alignment`), even though the stream ran
on a separate session/process and its base birth scope is never rollback-only.
This narrows the contract's "aside and forked queries may be active while a
transaction runs."
- Decision needed: is fail-fast on a poisoned connection intended (then document
  the rollback-only exception in the contract), or should base-born consumption
  keep yielding its independently-fetched rows regardless of root state?

---

## Optional hardening (not a finding)

The F1 fix closes the one known preflight/apply divergence, but the post-commit
apply in `finish_commit` is still not defensively guarded — its infallibility now
rests on the invariant that `_prepare_identity_plan` exactly mirrors
`_apply_identity_plan`. A one-line assertion or a comment binding the two paths
would protect the next editor from silently reintroducing a post-commit croak.

---

## Confirmed clean (unchanged since round 1)

Boundary close ordering (preflight-on-copy → dialect → apply-after-success → pop
→ callbacks); unknown/quarantine/epoch-advance; callback local vs durable
promotion; retry provenance; LIFO/destructor; joined-doom/DuckDB; external-txn
alignment; identity-collision algebra (swap / repeated rekey /
delete-B-rekey-A-onto-B / delete+insert-same-PK / composite / binary / falsy PK);
key-encoding collision-safety; weak-entry state distinction; DESYNC/basis;
field-by-field inflation eviction; root-first-use (base never promoted); facade
construction/resolution; dedup/tombstone precedence; CAS raw-guard; birth-scope
stamping/materialization; non-disableable internal atomic boundary; write routing
+ generated-PK upgrade; async-blocks-txn + fork PID guard; removal thoroughness;
`Changes` entries.

---

## Resolution

- R1 was fixed without expiring semantic child tombstones. Base scopes now
  remove vacated identities and per-key ancestor masks instead of retaining
  them; child scopes keep tombstones until boundary resolution. High-cardinality
  delete, rekey, and invalidation churn is covered.
- R2 was ruled intentional fail-fast behavior. A rollback-only root blocks all
  statement and iterator consumption, including base-born aside, forked, and
  carried results. The contract now states that callers must roll back first;
  the surviving base stream can then resume.
- The optional preflight hardening was added as a short phase-order comment
  binding apply to its preflight simulation.
