# AGENTS_OVERRIDE.md

This project's declarations and deliberate departures from the shared rules
in `~/projects/Agents`.

## Declarations

### Minimum Perl version

> **Minimum: 5.014000**

Reason: this is the compatibility promise recorded in `dist.ini`. The former
statement that no minimum was enforced rejected an unfulfilled Perl 5.38
pragma requirement; it did not supersede the distribution prerequisite.

### Subroutine signatures

> **Policy: disabled**

> **Enabling pragma: not applicable**

Reason: the distribution supports Perl 5.14 and consistently uses ordinary
`@_` argument handling. Introducing signatures would change the compatibility
promise and the established call style.

### POD placement

> **Layout: split**

`NAME`, `DESCRIPTION`, and `SYNOPSIS` live near the top; export and method POD
lives immediately above the relevant callable; tail sections live below
`__END__`.

Reason: the implementation already uses this layout consistently, and keeping
callable documentation beside the corresponding code is intentional here.

### Test layout and provenance

> **Scheme: categories plus origin headers**

> **Layout audit:**

```text
perl agent_scripts/audit-test-layout \
    --mode strict \
    --namespace DBIx::QuickORM \
    --manual-namespace DBIx::QuickORM::Manual \
    --test-helper DBIx::QuickORM::Test \
    --unit-special-prefix t/unit/SQLBuilder/Internal/Engine/upstream/
```

Reason: the suite is already organized by unit, acceptance, regression, and
integration purpose, with origin headers and exact implementation/Manual
mirrors. The strict shared auditor passes with the project parameters above.

### perltidy

> **Config: shared**

Reason: the repository `.perltidyrc` is an exact copy of
`~/projects/Agents/templates/perltidyrc`.

## Overrides

None.

## Prior rulings

- 2026-08-08: Declare Perl 5.14 as the distribution's minimum supported
  version, matching `dist.ini`.
- 2026-08-08: The shared call-site-based rule for helpers in object modules
  applies without a project override. Existing violations and stale local
  auditor behavior are deferred for correction until the pending experiment
  branches have been merged; the adoption audit records that work.
- 2026-08-08: Routine agent test runs follow the shared author-mode, timeout,
  timing, and locking rule. This project additionally sets
  `AUTOMATED_TESTING=0`; non-author runs are only deliberate behavior checks.
- 2026-08-08: Adopt the corrected shared documentation-reference boundaries:
  non-Markdown human-facing material cannot reference Markdown or agent
  documents; comments may make the narrowly controlled committed-Markdown
  references defined by the shared rule.
- 2026-08-08: Adopt the shared worktree rule as an intentional replacement
  for this project's former always-merge policy. Complicated work uses a
  worktree; branches adding two or more commits require a merge commit, while
  one-commit branches may fast-forward.
