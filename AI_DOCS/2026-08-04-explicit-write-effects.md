# Explicit database write effects

## Trigger

The previous Column-level `volatile` flag combined two different questions:
whether an omitted insert field can be filled by the database, and whether any
submitted or retained value can be trusted after a write. Identity, defaults,
generated expressions, server-side update behavior, and arbitrary triggers do
not answer those questions in the same way. Per-Column trigger parsing also
pretended arbitrary trigger programs could be classified reliably.

## Decision

The public `volatile`, `no_volatile`, mutation helpers, and safe-table listings
are removed without compatibility aliases. They are replaced by two direct
effects:

- Column `fills_on_insert` says an omitted final insert field may receive a
  database value.
- Table `mutates_on_write` says submitted or retained non-primary-key values do
  not prove the final stored row after a write.

One dialect classifier derives only those effects. Generated columns set both;
identity and real server defaults set insert filling only; database-side
`ON UPDATE` sets Table mutation. Any detected insert/update trigger marks the
whole Table mutating. Trigger assignment parsing and its unresolved-effect
warning are removed. Explicit true or false declarations win over derived
metadata, with false Table mutation serving as the assertion that a known
ordinary trigger does not alter the row.

A true C<mutates_on_write> value also makes C<RETURNING> untrustworthy as a
final row observation. This includes explicit declarations for schemas whose
trigger behavior introspection cannot see; the direct effect has the same
meaning regardless of how it was established.

Write completion now publishes database-owned values only from trusted
`RETURNING` or a follow-up read. Otherwise omitted fillable fields,
database-computed literal results, and all non-primary-key fields of a mutating
Table are cleared from affected cached Row state. This applies to insert,
upsert, update, cached bulk update, async/forked completion, and winning CAS.
Primary-key acquisition remains a separate identity contract: a literal
primary-key assignment is rejected before SQL unless that exact path receives
the computed key through trusted `RETURNING` and can relocate managed Row
identity. Trigger lookup follows physical relation and catalog identity rather
than an ORM rename. SQLite derives that target catalog independently of the
trigger-definition catalog because TEMP triggers can target permanent Tables;
ambiguous unqualified TEMP targets are classified conservatively, and a valid
trigger with comments, an omitted timing clause, quoted names, or unquoted
non-ASCII names is still classified by event. SQLite trigger/Table association
uses its ASCII-only case folding. PostgreSQL's known `INSTEAD OF` view
triggers are trigger-handled even under explicit nonmutation, so their
`RETURNING` pseudo-rows cannot publish state or bypass identity guards.
Identityless detached insert/upsert results receive the same stored clear
before construction, so they cannot retain a distrusted submitted value.
`omit` remains selection-only metadata.

Trigger-driven primary-key rewriting without a trusted observation is an
unsupported schema design. QuickORM documents that restriction instead of
adding an identity-confirmation query to every mutating write. A later refresh
may detect the missing old identity and invalidate the Row, but proactive
detection is not promised.

## Alternatives rejected

- Keeping a compatibility mapping would preserve an ambiguous API and make a
  false old flag impossible to translate honestly between Table and Column
  scope.
- Persisting cause flags for generated/default/identity/on-update behavior
  would create a second public model callers could combine inconsistently.
- Parsing trigger bodies per Column cannot classify arbitrary procedural code;
  conservative Table-level distrust is simpler and correct.
- Automatically reading back every affected field would make every write pay
  an avoidable query or large `RETURNING` payload. Explicit refresh operations
  and lazy field access already provide observation when it is wanted.
- Proactively confirming every tentative primary key on a mutating Table would
  add a query to defend against an unsupported trigger design. Mature ORMs
  likewise require generated identity to come from their configured retrieval
  mechanism rather than detecting arbitrary post-insert key rewrites.
