# Code review findings — txn-row-scope-rewrite

Reviewer pass: 2026-07-20. Target branch `txn-row-scope-rewrite`, base master
`05edc7dd`. Reviewed against the authoritative contract in `ARCHITECTURE.md`
lines 1074-1268 (Connection-owned RowScope transaction model) and the reviewer
context in `REVIEW_TXN_ROW_SCOPE_REWRITE.md`. Tests were assumed green (not
re-run).

This document is for the agent that will address the findings. Findings carry a
stable ID (F1…), a severity, a file:line anchor, a concrete failure scenario,
and a fix direction. Items marked **verified** were read and traced directly
during this pass; items marked **reported** come from a subsystem reviewer and
were not independently re-traced (still worth acting on, but confirm first).

## Overall verdict

The rewrite is sound. The single-authority model holds: the boundary close
ordering is correct (preflight on a throwaway map copy → dialect resolve →
apply only after confirmed success → pop → callbacks), the old pop-before-resolve
failure is gone, and unknown-outcome/quarantine/retry-provenance/LIFO/joined-doom/
external-alignment all check out. The identity-merge collision algebra
(key-swap, repeated rekey, delete-B-then-rekey-A-onto-B, delete+insert-same-PK,
composite/binary/falsy PKs) is correct. No blocking data-corruption defect
exists on the common path.

There is **one** finding that should be fixed before this merges (F1): the
post-commit merge apply is not infallible and is not eval-guarded, and there is
a concrete divergence between preflight and apply that can throw *after* the
database has committed. The rest are medium/low correctness edges, latent/dead
code, and doc nits.

Priority order to address: **F1 → F2 → F3 → F4 → F5**, then the LOW batch.

---

## FINDINGS

### F1 — MED-HIGH (verified) — Post-commit merge apply can croak and partially mutate the parent

- **Where:** `lib/DBIx/QuickORM/RowScope.pm:586-626` (`finish_commit`),
  `:881-897` (`_prepare_identity_plan` preflight) vs `:958-967`
  (`_apply_identity_plan`). Caller: `lib/DBIx/QuickORM/Connection/Transaction.pm:721`
  (`_apply_scope_outcome` calls `finish_commit` **bare**, no eval), which runs
  *after* `_txn_resolve_boundary` (`:708`) has already committed the database.
- **Defect:** the whole design depends on `prepare_merge` being a complete
  simulation of `finish_commit`, so the post-commit apply cannot fail. It has one
  hole. Preflight clears an invalidated claim key directly by identity:
  `$copy->remove($claim->{source}, $claim->{primary_key}) if $invalidated`
  (`:883-886`). Apply does **not** carry or reproduce that step — the returned
  plan (`:892-896`) only holds `vacated`/`tombstone`/`claims`. Apply instead
  relies on `_apply_invalidations` (`finish_commit` `:594`) →
  `_invalidate_local_rows`, which tombstones a parent identity **only when
  `_state_primary_key($state)` yields a key** (`:783-785`). When a live parent
  identity's stored PK field has been distrusted/cleared, its PK is not
  derivable, the parent map entry is left live, and the subsequent
  `IdentityMap::install(..., revive => 1)` (`:965`) hits a different live facade
  at that key and croaks (`IdentityMap.pm:179`).
- **Failure scenario:** parent P holds live identity X at key K, but X's P-local
  state had a PK column distrusted/cleared (reachable via `stored_clear` in
  `Rows.pm` `_write_observation`), so `_state_primary_key(X)` is undef. Child C
  calls `invalidate_all` (or `invalidate_source`), then re-materializes identity
  K as a fresh facade Y (recording claim K→Y). Commit: `prepare_merge` PASSES
  (preflight removed K from the copy because the claim matches the `all`
  invalidation). Database COMMIT succeeds. `finish_commit` runs
  `_apply_invalidations` (mutates parent — invalidates X's state) then
  `_apply_identity_plan` → `install` Y at K → **croak, after the DB already
  committed and after the parent was partially mutated**. Violates the contract's
  "apply the exact child-to-parent replacement only after confirmed success"
  and "cannot partially corrupt the parent map."
- **Reachability:** narrow — needs a distrusted PK on a still-map-registered
  parent identity, plus a child `invalidate_all`/`invalidate_source`, plus a new
  facade at the same key. But the *class* of the bug (an unguarded post-commit
  apply that can throw) is the real concern: any future preflight/apply
  divergence becomes post-commit parent corruption.
- **Fix direction:** (1) carry the invalidated-claim key set in the merge plan
  and have `_apply_identity_plan` `remove` those keys before `install`, mirroring
  preflight — decoupling apply from `_invalidate_local_rows`'s PK-derivation.
  (2) Defense-in-depth: make the apply provably total, or wrap the post-commit
  apply so a divergence surfaces as a controlled connection quarantine
  (epoch-advance) rather than a partial-merge exception. The contract already
  says post-success application must not encounter a predictable error; closing
  (1) restores that, (2) protects against the next divergence.

### F2 — MED (verified) — Detached snapshot is mutated/queried by the read-path lazy fetch

- **Where:** `lib/DBIx/QuickORM/Row.pm:766-778` (`_field`, getter branch).
- **Defect:** the setter branch (`:744`) and every other mutator
  (`refresh`/`update`/`delete`/`cas`/`discard`/`force_sync`/`invalidate`) call
  `_assert_mutable`; the getter's on-demand single-field fetch does not. For a
  detached snapshot it both issues SQL and mutates/invalidates itself, breaking
  the "immutable detached snapshot … cannot refresh" contract
  (ARCHITECTURE.md:1127-1129).
- **Failure scenario:** `$c->handle($src, fields => ['name'])->one` on a PK table
  returns a detached snapshot (incomplete PK → `Connection/Rows.pm` `_new_detached`).
  `$snap->field('email')` (a non-projected field) enters the `unless (exists
  $st->{$field})` branch, builds `WHERE <pk> IS NULL` from
  `primary_key_hashref`, runs the query; on no match it calls
  `connection->_row_invalidate(row => $self, …)` → the detached state is
  invalidated and every later read croaks; on a match it `observe`s into the
  detached state (mutation).
- **Fix direction:** short-circuit the lazy fetch when `$self->_detached` —
  return undef (a detached snapshot has no more data to offer).

### F3 — MED (verified) — `DESTROY` throws via the async guard and leaves the boundary dangling

- **Where:** `lib/DBIx/QuickORM/Connection/Transaction.pm:655-657`
  (`_claim_finalization`), reached from `DESTROY` (`:848-854`).
- **Defect:** `_claim_finalization` throws
  `"Cannot stop a transaction while there is an active async query"`
  unconditionally, *before* it sets `$ran` (`:671`) and *before* the `in_destroy`
  graceful branch the LIFO guard just below already has (`:661-666`). So dropping
  a txn facade while a primary-connection async query is in flight executes a
  `die` inside `DESTROY`. Perl softens die-in-DESTROY to a cleanup warning, so it
  does not propagate — but the intended warn-and-attempt path is skipped and the
  DB transaction is left unresolved (`$ran` never set). Contract item: "DESTROY
  must not throw."
- **Failure scenario:** `my $t = $con->txn; $con->handle('x')->async; undef $t;`
- **Fix direction:** give the async guard an `in_destroy` branch that warns and
  dooms/attempts rollback (mirror the LIFO guard at `:661-666`) instead of
  throwing.

### F4 — LOW-MED (reported) — Weak indexes grow by key-count under high-cardinality churn

- **Where:** `lib/DBIx/QuickORM/RowScope.pm:400-402` (`+rows`), IdentityMap
  `TOMBSTONES`.
- **Defect:** `install_state` weakens the `ROWS` *value* but the lineage *key*
  and its now-undef slot are pruned only by `_release` (`:984`) at scope close.
  IdentityMap `ENTRIES` are amortized-swept by `_tick`, but `TOMBSTONES` are only
  cleared wholesale, never swept. A long-lived root transaction that touches ~1M
  rows whose facades are then dropped retains ~1M `lineage => undef` slots and
  ~1M tombstones for the scope's life. This is **not** a RowState/facade leak
  (`%ROW_STATES` fieldhash auto-cleans on facade death; merge-plan strong pins
  are merge-window only) — it is dead index-key growth, bounded by
  distinct-identities-touched rather than live rows. Runs against the contract's
  "weak identity indexes do not retain otherwise unused Rows" intent.
- **Fix direction:** amortized prune of undef `ROWS` slots and a tombstone sweep
  (same `_tick` counter approach IdentityMap already uses for `ENTRIES`).

### F5 — LOW-MED (verified) — `has_stored` true for an empty STORED map weakens the cache-skip guard

- **Where:** `lib/DBIx/QuickORM/RowState.pm:163` (`has_stored`) vs `:172-177`
  (`has_pending`); consumed at `lib/DBIx/QuickORM/Connection/Rows.pm:104,107,306`.
- **Defect:** `has_stored` tests only `ref eq 'HASH'`; `has_pending` correctly
  tests `keys`. `cache_lookup` returns a cached facade without SQL when
  `valid && has_stored`. An emptied-but-present STORED (`{}`) would be served as
  an adequate cache hit with zero known fields. In practice a keyed managed row
  always retains its PK fields in STORED, so `{}` should not occur — this is a
  latent hardening gap, not a confirmed live miss.
- **Fix direction:** make `has_stored` match `has_pending` (test `keys`).

---

## LOW / latent / dead-code batch

- **F6 — LOW (verified, dead code):** `IdentityMap::move` (`:261`) deletes the
  entry it just set when `old_key eq new_key`, and (`:262`) skips the tombstone —
  the identity vanishes with no tombstone. **Zero callers** in `lib/`; the live
  rekey path uses the guarded `_move_deferred`. Either fix `move` to match
  `_move_deferred`'s equal-key guard, or delete the unused method.
- **F7 — LOW (reported):** nested savepoint close reports commit under a doomed
  root. `Connection/Transaction.pm:691-694` (`_classify_outcome`) checks only the
  closing scope's own `rollback_only`, not the managed root's. A savepoint child
  whose deeper descendant doomed the root can still RELEASE, fire `on_success`,
  and merge — the root ROLLBACK subsumes it (no persistence violation) but the
  reported outcome/callbacks are misleading. Add a root-doom check here.
- **F8 — LOW (reported):** detached snapshot `save`/`insert_or_save`
  (`Role/Row.pm`, inherited) carry no `_assert_mutable`; benign today (a detached
  row can hold no pending, so `save` no-ops) but a defense-in-depth gap.
- **F9 — LOW (reported):** `Join/Row.pm:436-441` bulk field accessors
  (`fields`/`raw_fields`/`stored_fields`/…) dereference an absent (all-NULL
  outer-join-miss) component and die, while the singular `raw_field` returns undef
  gracefully via `_subrow_field`. Route the bulk variants through `_subrow_field`
  or repeat its absent-alias guard.
- **F10 — LOW (reported):** base-born aside/forked `next()`
  (`Role/STH.pm:75`, `STH/Fork.pm:284` → `Connection::_assert_row_scope` →
  `_assert_transaction_alignment`) croaks when the *root* is rollback-only, even
  though the query's own base birth scope is never rollback-only and it ran on a
  separate session. Narrows "aside/forked queries may be active while a
  transaction runs." Likely acceptable fail-fast on a poisoned connection —
  confirm intent, then either allow base-born consumption to proceed or document
  the rollback-only exception.
- **F11 — LOW (verified, inert):** out-of-scope facade flagged `retryable`
  (`Connection/Transaction.pm:636`). Inert — `auto_retry_txn` never resolves via
  `DESTROY`. Loose provenance labeling only.
- **F12 — LOW (reported, inert):** `STH/Fork.pm:173-175`, `STH.pm:187-189`
  `row_scope //= _current_row_scope` fallback would stamp a fork with the
  *current* scope instead of *base* if ever reached; dead because `Handle::_make_sth`
  always passes the correct base scope. Change the fallback to base (or remove it)
  to kill the latent inconsistency.
- **F13 — LOW (reported, latent):** `RowState::new`/`init` copies caller-supplied
  `pending_raw`/`pending_literal` maps with no cross-map exclusivity check; only a
  hand-rolled constructor call reaches it (the setters enforce exclusivity). Add
  a construction-time assert if constructor misuse is a concern.
- **F14 — clarity/doc:** `RowScope::lookup_identity:313` keeps a void-context
  `lookup(...)` call only for its dead-slot-removal side effect (reads as a
  mistake — add a comment); `is_ancestor_of:284-293` POD claims an `active` guarantee
  the code does not check (callers add their own — fix the POD); `cas_lost`
  (`Connection/Rows.pm:318-320`) derefs `closest_ancestor_state` without a guard
  (latent, unreachable in synchronous CAS).

## Style / POD nits (non-blocking)

- `Row.pm` POD: `_stored_handle` prose is separated from its `=item` by
  intervening items; `_cas_state`/`_lineage`/`_detached` have no `=item`.
- `Connection/Rows.pm` mixes `confess` and `croak` for equivalent
  interface-misuse checks — pick one (repo convention is `croak` for caller fault).

---

## Verified clean — do not re-plow

These were traced and found correct; the fixing agent can skip them:

- Boundary close ordering: preflight mutates only a `_copy_for_preflight` map;
  parent RowState/identity/effects touched only in `finish_commit`, only after
  the dialect confirms `committed`. No pop-before-resolve.
- Unknown outcomes never merge; nested-unknown dooms root; root-unknown
  quarantines via epoch-advance + `_release_dbh`; failed commit classified
  `rolled_back` only when recovery rollback succeeds, else `unknown`.
- Callbacks: local `on_*` after own boundary (completion also on unknown);
  durable `after_*` promote only through committed children, discard on
  rollback/unknown; callback errors never rewrite the DB outcome or trigger retry.
- Retry provenance: only a body failure with a confirmed rollback and no extra
  errors is retryable; committed/callback/rollback-fail/unknown never replay.
- Manual LIFO close, destructor rollback+warn, outer-destroyed-with-live-child
  dooms root.
- Joined-doom / DuckDB `join_doom_parent`: post-work failure makes root
  rollback-only, propagates through joined ancestors, `work_started` preserved
  across `_release`.
- External-txn alignment: unmanaged DB txn rejected; managed/no-DB mismatch dooms
  root; local Row inspection stays allowed.
- Identity-merge collision algebra: all-removes-then-all-tombstones-then-all-installs
  handles key-swap, repeated rekey, delete-B/rekey-A-onto-B, delete+insert-same-PK
  with no transient collision or lost tombstone; duplicate-final-identity is
  rejected in preflight.
- IdentityMap key encoding: length-prefixed `pack('N', …)` per component + epoch +
  source class + refaddr + arity is uniquely decodable — no composite/binary/falsy
  collision; NULL components croak. Weak-entry states (live/collected/tombstoned/
  absent) are distinct and non-autovivifying.
- RowState DESYNC/basis, field-by-field inflation eviction, exact `replace_from`
  (true replace, not union), `clone_for_child` fresh inflation cache.
- Facade construction (thin: connection/source/lineage only; resolves state at
  call time), dedup/tombstone/rekey precedence, root first-use always queries
  (base never promoted as a root observation), CAS uses closest materialized raw
  observation and never pending.
- Birth-scope stamping and materialization for all STH/Async/Aside/Fork; internal
  atomic boundary is non-disableable and its rows finish inside the child before
  close; write routing + generated-PK upgrade to managed lineage; async blocks
  txn start/close; fork PID/owner-process guards intact; `Row::Async` delegates
  to the stable facade after a birth-scope-checked drain.
- Removal thoroughness: no dangling references to `RowManager`,
  `Connection::RowData`, `for_txn`, `row_data`, `state_*`, `manager`,
  `on_parent_*`/`on_root_*`, `ignore_aside`/`ignore_forks`/`force`, or the
  per-handle internal-txn switches. `Changes` has full Feature/Behavior/Bug
  entries.

---

## Resolution

The findings were re-traced against the implementation and intended contract.
Fixes and their regressions are folded into the commits that introduced the
affected code.

| Finding | Resolution |
| --- | --- |
| F1 | Fixed. The prepared plan now carries invalidated claims, and apply performs the same removals before installing claims. The regression covers a parent identity whose stored primary key was cleared. |
| F2 | Fixed. A detached snapshot returns undef for an unfetched field without SQL or state mutation. |
| F3 | Fixed. Destruction during primary async work dooms the root and defers rollback; clearing the async handle unwinds abandoned scopes. The destructor only warns. |
| F4 | Partly fixed. Dead weak lineage slots now receive amortized cleanup. Tombstones are intentionally retained: in a child scope they mask ancestor identities and represent effects needed at merge, so sweeping them would be incorrect. |
| F5 | Fixed. An empty stored map is not a stored observation. |
| F6 | Fixed. Moving an identity to the same key retains its live entry. |
| F7 | Fixed. A savepoint under a rollback-only root rolls back and runs failure callbacks. |
| F8 | Fixed. Inherited insert/save entry points assert mutability before inspecting detached state. |
| F9 | Fixed. Join bulk field readers use the same absent-subrow guard as singular readers. |
| F10 | No change. A rollback-only managed root intentionally rejects all ORM SQL and row materialization, including consumption of an already-running aside or fork. Roll back the root before consuming more results. |
| F11 | Fixed. Destructor finalization cannot mark a transaction retryable. |
| F12 | Fixed. Statement wrappers no longer infer a birth scope in their constructor; Handle supplies the explicit current or base scope. |
| F13 | Fixed. RowState construction rejects raw/literal overlap and inflated pending values without raw authority. |
| F14 | Fixed. The dead-slot lookup side effect is explained, ancestry POD no longer promises liveness, and CAS-loss handling checks for an ancestor observation. |

The Row POD item placement and Connection::Rows caller-fault diagnostics were
also corrected.
