# Shared agent-rules adoption audit

Date: 2026-08-08
Baseline inspected: `07203ba2`
Status: Rules and repository references are adopted. Code, auditor, and
packaging corrections are deliberately deferred until the pending experiment
branches have been merged.

## Trigger and scope

DBIx-QuickORM previously carried local copies of rules that became the basis
of the shared guidance in `~/projects/Agents`. Those copies had begun to drift.
The project now references the shared source and records only project-specific
declarations and context locally.

The owner ruled that current master must not be corrected against the newly
adopted rules before the pending experiment branches land. This document
preserves the measured findings and the audit scope for that later work. It is
not authorization to modify an experiment branch or to correct master early.

## Adoption rulings

- Minimum supported Perl is 5.14, matching `dist.ini`; signatures remain
  disabled.
- Split POD placement remains the project declaration.
- Category directories plus origin headers remain the test-layout declaration.
- The shared perltidy configuration remains in use.
- The shared call-site-based object-helper rule replaces the former local
  declaration-shaped rule without an override.
- Routine agent tests use author mode, timeout protection, timing, and the
  shared lock; this project additionally sets `AUTOMATED_TESTING=0`.
- The corrected shared documentation-reference boundaries apply without an
  override.
- The shared worktree rule intentionally replaces the former requirement to
  merge every one-commit worktree branch with `--no-ff`.

## Measured findings on the baseline

The canonical shared gates were run read-only while comparing the two rule
sets:

- `audit-methods-not-functions` reports eight bare function calls in
  `lib/DBIx/QuickORM/SQLBuilder/Internal/Engine.pm`: six calls to
  `is_literal_value` and two to `is_undef_value`. The former project auditor
  passes because it checks declaration shape instead of call sites.
- `audit-readonly-attrs` passes.
- `audit-banned-words` passes its configured maintained-code and user-document
  scope.
- `find-long-subs` and `find-large-modules` pass.
- The canonical strict test-layout auditor passes for 318 tests, 118 fixture
  files, and 106 modules when invoked with the parameters recorded in
  `AGENTS_OVERRIDE.md`.
- The corrected non-Markdown documentation rule finds two existing internal
  Markdown references in `Changes`: one names architecture addenda and one
  describes excluded agent/Markdown paths. They are not introduced by the
  adoption entry and remain deferred with the other whole-tree corrections.
- The wiring audit originally reported the missing shared bootstrap,
  declarations ledger, and AI/LLM policy. The adoption change addresses those
  three documentation findings.
- The optional Dist::Zilla profile audit reports that the existing
  `worktrees/` tree is not excluded from gathering. This is an advisory
  packaging finding, not an authorized correction.

## Audit required after experiment integration

Establish the post-merge touched set, then run the current procedures from
`~/projects/Agents`, not the stale copies that were present on the baseline.

### Shared automated gates

Run the canonical forms of:

```text
perl ~/projects/Agents/agent_scripts/audit-methods-not-functions lib
perl ~/projects/Agents/agent_scripts/audit-readonly-attrs lib
perl ~/projects/Agents/agent_scripts/audit-banned-words
perl ~/projects/Agents/agent_scripts/find-long-subs lib
perl ~/projects/Agents/agent_scripts/find-large-modules lib
perl ~/projects/Agents/agent_scripts/audit-test-layout \
    --mode strict \
    --namespace DBIx::QuickORM \
    --manual-namespace DBIx::QuickORM::Manual \
    --test-helper DBIx::QuickORM::Test \
    --unit-special-prefix t/unit/SQLBuilder/Internal/Engine/upstream/
perl ~/projects/Agents/agent_scripts/audit-project-wiring .
perl ~/projects/Agents/agent_scripts/audit-dzil .
```

Resolve or obtain an explicit owner disposition for every finding. In
particular, remeasure the SQL-builder classifier calls after integration
rather than assuming the baseline count remains current.

### Manual whole-tree review

Walk the current shared checklist against the integrated tree, with particular
attention to rules that were absent or materially different in the local
copies:

- helper calls in object modules use dispatch rather than bare function calls;
- read-only HashBase attributes use `<attr` unless a throwing setter is
  explicitly justified;
- error values are not tested for boolean truth and all current eval/error
  patterns satisfy the shared forms;
- lexical filehandles have no redundant close, while required flush/pipe/order
  closes are checked and retained;
- UUIDs are generated in Perl as v7 values without bit reordering;
- maintained code and user documentation use the shared terminology;
- POD and non-Markdown human-facing strings contain no Markdown or agent-doc
  references, and comments obey the committed-Markdown reference safeguards;
- every module follows the declared split POD layout;
- test provenance, mirrors, fixtures, and special paths still satisfy the
  declared strict layout; and
- Perl 5.14 compatibility and disabled signatures remain consistent with
  packaging and shipped modules.

### Project auditor copies

Compare every project copy in `agent_scripts/` with the then-current canonical
copy. On the baseline:

- `audit-methods-not-functions`, `audit-test-layout`, `find-long-subs`, and
  `find-large-modules` differ;
- `audit-readonly-attrs` and `audit-banned-words` are missing; and
- the local test for `audit-test-layout` targets the old project-specialized
  implementation.

Update the copies and their project-side tests only after the integrated code
has a disposition for the canonical findings. Do not weaken a canonical gate
to make existing code pass.

### Test verification

After corrections and pre-review fixups, run:

```text
AUTOMATED_TESTING=0 ~/projects/Agents/bin/agent-test-lock -- \
    prove --timer -Ilib -j16 -r t/
```

Follow the shared isolated-timing and debris procedures for any overrun or
resource failure. Run the release-path check as well if the integrated or
corrective work changes module loading, `@INC`, `%INC`, `require`, or re-exec
behavior.

## Explicitly deferred

This adoption task does not alter shipped Perl, tests, project auditor logic,
or packaging configuration to satisfy the new rules. Those changes wait for
the pending experiment branches so the final audit is performed once against
the tree that will actually remain.
