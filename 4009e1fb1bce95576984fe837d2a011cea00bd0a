# AGENTS_OVERRIDE.md

This project's answers to the choices the universal agent rules deliberately
leave open, plus every deliberate departure from them.

Universal rules live in `~/projects/Agents` (see `AGENTS.md` for the clone
URL). Every project-local document already takes priority over shared rules.
This file keeps declarations and explicit overrides easy to find.

## Declarations

Every one of these must be answered. An unanswered declaration is how two
files in one repository end up in different styles.

### Minimum Perl version

> **Minimum: 5.014000**

Reason: retain the distribution's established Perl 5.14 compatibility promise
for the rewrite.

### Subroutine signatures

> **Policy: disabled**

> **Enabling pragma: not applicable**

Reason: signatures are incompatible with the declared Perl floor. Use ordinary
`@_` argument handling.

### POD placement

> **Layout: split**

`NAME`, `DESCRIPTION`, and `SYNOPSIS` live near the top. Export and method POD
lives immediately above the relevant callable. Tail sections live below
`__END__`.

Reason: retain the owner-approved project convention of keeping callable
documentation beside its code.

### Test layout and provenance

> **Scheme: categories plus origin headers**

> **Layout audit:**

```text
perl agent_scripts/audit-test-layout \
    --mode strict \
    --namespace DBIx::QuickORM \
    --manual-namespace DBIx::QuickORM::Manual \
    --test-helper DBIx::QuickORM::Test
```

Reason: this is the shared default for new projects and gives the rewrite a
consistent layout and explicit test provenance from its first test.

### perltidy

> **Config: shared**

Reason: `.perltidyrc` is an exact copy of
`~/projects/Agents/templates/perltidyrc`.

---

## Overrides

Every deliberate departure from a universal rule, with its reason. A rule
quietly ignored in the code is a bug. A rule overridden here is a decision.

None.
