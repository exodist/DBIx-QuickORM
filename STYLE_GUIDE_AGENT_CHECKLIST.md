# STYLE_GUIDE_AGENT_CHECKLIST.md

A self-audit checklist for agents. Run every item against every file you
created or modified before declaring work ready for review.

### Sources of truth

This checklist mirrors three authoritative documents:

- **`STYLE_GUIDE.md`** — style, formatting, and language-feature rules.
- **`AGENTS.md`** — workflow, pre-review checks, project conventions.
- **`ARCHITECTURE.md`** — architectural constraints.
- **`TESTING.md`** — test layout, provenance, fixture, and execution policy.

When the checklist disagrees with any of those, the source document
wins and this file gets fixed.

## How to use this checklist

1. After you finish a logical chunk of work, list the touched files:
   `git diff --name-only $base...HEAD` (replace `$base` with your
   merge base — usually `origin/master` or `origin/main`).
2. Walk this checklist top to bottom against the **full set of
   touched files**, not just `.pm` / `.t`. A change to `dist.ini`,
   schema SQL, or a script still has to pass the relevant items
   (whitespace, no-emojis, dependency rules, etc.).
3. Items scoped to a specific file type say so explicitly (e.g. "for
   every `.pm` that defines a class or role"). Skip an item only
   when its scope clearly does not match the file.
4. Re-run any automated scanners noted below.
5. Re-run the test suite after fixes.

Do not check items off without verifying — "I usually do this" is not a
verification. Open the file, look, confirm.

---

## 0. Pre-flight (run once per branch)

- [ ] `git diff --name-only origin/main...HEAD` — note the touched file set; this
      is the scope of every check below. (Replace `origin/main` with your base
      branch if different).
- [ ] `perltidy` (with the repository `.perltidyrc`) on every touched
      Perl file (`.pm`, `.pl`, `.t`, executable scripts).
- [ ] `perl agent_scripts/audit-methods-not-functions lib` — every reported hit
      is a violation of the "named subs in object modules must be methods"
      rule. Resolve all hits.
- [ ] `perl agent_scripts/find-long-subs` on every touched `.pm`. Resolve hits
      where a sub exceeds 75 lines (excluding comments/POD).
- [ ] `perl agent_scripts/find-large-modules` on every touched `.pm`. Resolve hits
      where a module exceeds 10,000 lines (excluding POD).
- [ ] `podchecker` on every touched `.pm`. Resolve every error and warning.
- [ ] No trailing whitespace anywhere in the diff
      (`git diff --check origin/main...HEAD`).
- [ ] No emojis introduced in code, comments, POD, commit messages, or
      diagnostic strings.

---

## 1. Object orientation

For every `.pm` that defines a class or role:

- [ ] Uses `Object::HashBase` for attributes (not `Moo`, `Moose`, manual
      `bless`, etc.).
- [ ] Uses `Role::Tiny` or `Role::Tiny::With` for roles (not `Moo::Role`,
      `Moose::Role`).
- [ ] Uses `parent` for inheritance, never `base`.
- [ ] Does not work around an imagined `HashBase` + `Role::Tiny`
      incompatibility — they compose; use them together as needed.
- [ ] `HashBase` attribute slot ordering is intentional (review the
      constant list — additions go at the end unless the existing order
      has a documented reason).

## 2. Naming and structure — "methods, not functions"

A file is an **object module** if at file scope it matches either:

- `^use Object::HashBase` (any form), or
- `^with ` (consumes a role).

In every object module:

- [ ] Every named sub defined in the package is a method. Concretely, the
      sub does at least one of:
  - `my $self = shift;` / `my $class = shift;`
  - `my ($self, ...) = @_;` / `my ($class, ...) = @_;`
  - returns a literal constant (`sub TABLE { 'users' }`,
    `sub defaults { {...} }`, `sub json_fields { qw{a b c} }`) —
    argless declarative-metadata methods are fine because callers do
    `$obj->name`.
- [ ] No function-style helpers like `sub _foo_from_bar { my ($bar) = @_; ... }`
      called as `_foo_from_bar($x)`. Rewrite as `my ($self, $bar) = @_;` and
      call as `$self->_foo_from_bar($x)`.
- [ ] Imported subs (e.g. `use Carp qw/croak/`, `use List::Util qw/first/`)
      are exempt — the rule applies only to subs *defined* in the module.
- [ ] Anonymous subs and subs assigned to a variable are exempt.
- [ ] `agent_scripts/audit-methods-not-functions lib` reports zero hits for the
      touched files.

## 3. Error handling

Search the diff for `eval`, `die`, `croak`, `$@`, `warn`, `fork`.

### `croak` vs `die`

- [ ] Errors caused by the caller (bad args, missing required params,
      operations on caller-supplied data that turn out invalid) use
      `croak`.
- [ ] Errors internal to the module (temp file the code itself created,
      invariant the caller could not control, rethrows) use `die`.
- [ ] `open` failures: caller-supplied path → `croak`; internally
      constructed path → `die`.

### `eval` patterns

- [ ] Every `eval` checks success via the **return value** of `eval`, not
      via `$@`. The block ends in `; 1 }` and is assigned/tested.
- [ ] No bare `if ($@) { ... }` style. Either `my $ok = eval { ...; 1 };`
      followed by branching on `$ok`, or one of the accepted short forms.
- [ ] Short forms permitted only when the eval block fits on a single
      source line:
  - postfix: `warn $@ unless eval { ...; 1 };`
  - block:   `unless (eval { ...; 1 }) { warn $@; exit(1); }`
  - or-form: `eval { ...; 1 } or warn $@;` — only if the eval is a single
    statement *and* the or-clause is a single statement.
  - capture-in-block:
    `unless (eval { ...; 1 }) { my $err = $@; ... }` — the conditional
    tests the eval return, and if `$@` is referenced anywhere other than
    the first statement of the block, it must be saved to a local on
    that first statement.
- [ ] Multi-line eval blocks use the three-step form:
      `my $ok = eval { ...; 1 }; my $err = $@; if ($ok) { ... } else { ... }`.
- [ ] No multi-line eval block appears inside the parens of `if`/`unless`.
- [ ] If the conditional block has any statement before `$@` is used
      (especially an inner `eval`), `$@` is saved to a local on the
      **first** statement of the block.

### Never swallow exceptions

- [ ] Every caught exception is either rethrown or warned. The string
      used in the rethrow/warn is either `$@` (when used as the very
      first reference inside the handler) or a saved local
      (`my $err = $@; ...; die $err;` / `warn $err`). Multi-step
      handlers always use the saved local so a later inner `eval`
      cannot clobber `$@`.
- [ ] The only exemptions are `viable()`-style feature detection or
      optional module loading where failure is expected — and such
      uses are obvious from context.

### `fork`

- [ ] Every `fork` uses the inline form
      `my $pid = fork // die "reason: $!";`. No separate
      `unless (defined $pid)` block afterward.
- [ ] Fork failures `die`, never `croak`.

## 4. Whitespace and formatting

- [ ] No trailing whitespace.
- [ ] No tab/space mixing introduced by the diff (perltidy will normalize;
      run it).
- [ ] No emojis.
- [ ] File ends with a single trailing newline.

## 5. Language-feature defaults

- [ ] `//=` is used for defaults instead of
      `$x = defined $x ? $x : $default;` or `$x ||= $default;` (the latter
      drops legitimate `0`/`""` values).
- [ ] "Is module installed" gating uses a constant (e.g.
      `use constant HAVE_FOO => eval { require Foo; 1 };`), not a package
      variable.

## 6. Sub-second sleeps

- [ ] Every sub-second sleep is `Time::HiRes::sleep($secs)`.
- [ ] No `select(undef, undef, undef, $secs)` calls anywhere. If you find
      one (even outside your direct changes if you touched the file),
      replace it.
- [ ] `sleep $secs` is only used for whole-second waits.
- [ ] No `tinysleep` helper or other custom sleep wrapper.

## 7. Conditionals

- [ ] Single-statement conditional bodies use postfix form:
      `do_thing() if $cond;`, never `if ($cond) { do_thing(); }`.
- [ ] Multi-statement conditionals keep the block form.
- [ ] No conditional test expression spans more than one source line
      inside `if`/`unless`/`while`/`until` parens. If a test would be
      multi-line, refactor by either:
  - accumulating `$ok` with `&&=` / `||=` step by step before the `if`, or
  - extracting a predicate helper that returns true/false.

## 8. Lists and pushes

- [ ] Every `push` separates the target array from the values with `=>`:
  - `push @items => $thing;`
  - `push @{$ref} => @things;`
  - Never `push @items, $thing;`.

## 9. Testing libraries

- [ ] New test files under `t/` use `use Test2::V0;` — not `Test::More`
      or `Test::Simple`.
- [ ] Existing test files using `Test::More` may stay until touched; once
      touched substantively, migrate to `Test2::V0`.
- [ ] Every `.t` file has the origin header required by `TESTING.md`; every
      substantial new AI section in a mixed file is marked at its boundary.
- [ ] `perl agent_scripts/audit-test-layout --mode strict` passes before final
      review. Use the applicable progressive mode while the tree is incomplete.
- [ ] Agent-run `prove` commands use `--timer`; optional local `yath` commands
      use `-T`.
- [ ] A test reported over 60 seconds has been checked against
      `TEST_TIMING.md` and, when required, rerun alone with
      `DBIXQORM_TEST_CONCURRENCY=1 DBIXQORM_TEST_TIMING=1`.

## 10. Databases

- [ ] No `DBIx::Class` usage in the row layer. Hand-written SQL on
      `DBI` only. `SQL::Abstract` is acceptable.
- [ ] Default backend stays SQLite via `DBD::SQLite` directly — *not*
      `DBIx::QuickDB`.
- [ ] `DBIx::QuickDB` only appears in test setup or non-default-flavor
      spin-up; ephemeral DB instances point at `~/dbs/` installations when
      relevant.
- [ ] Schema metadata is introspected from the live database (the
      database is canonical); user overrides fill gaps and win on
      conflict. No schema files are shipped by this project.
- [ ] Non-default DB drivers (`DBD::Pg`, `DBD::mysql`, `DBD::MariaDB`,
      Percona drivers) are Suggests/Recommends in `dist.ini`, never hard
      requires.

## 11. File organization

- [ ] One Perl namespace per file. `package Foo::Bar::Baz;` lives in
      `lib/Foo/Bar/Baz.pm`, not declared inline in `lib/Foo/Bar.pm`.
- [ ] A nested `package` that defines `sub`s or attributes is moved into
      its own file at the path mirroring its name. Exception: throwaway
      `package main;` blocks inside test scripts, or anonymous-class
      patterns.

### Sub ordering within a file

POD layout governs the outer ordering. **Within** each POD group, then:

- [ ] EXPORTS subs precede PUBLIC METHODS subs, which precede PRIVATE
      METHODS subs.
- [ ] Within each group, 1-line subs/methods are near the top of the
      group (after `use` / `BEGIN` blocks at the top of the file).
- [ ] Longer subs follow the 1-liners within the same group.
- [ ] When several subs implement the same role / interface and read
      better together, they are wrapped in a `# {{{ ... # }}}` fold and
      ordered 1-liners-first within the fold.
- [ ] No reordering across POD groups solely to put a 1-liner at the top
      of the file.

## 12. Module size

- [ ] No `.pm` exceeds **10,000 lines of code** (blank lines and comments
      count; POD does not — POD = anything between `=pod`/`=head*` and
      `=cut`, plus everything after `__END__`).
- [ ] If a file crossed 10,000 lines, **flag for human review**. Do not
      split silently. Do not stuff logic into POD or split via
      `do`/`require` tricks to game the limit.

## 13. Subroutine size

- [ ] No subroutine exceeds **75 lines** (signature through closing brace,
      inclusive). Code comments and POD inside the sub do not count.
- [ ] When a sub crossed 75 lines, it was broken into smaller helpers with
      names describing each step.
- [ ] Narrow exception (packed-binary encoders, hex/bit-twiddling,
      table-driven dispatch where every branch is a one-liner): if kept
      whole, a short comment explains why splitting would do more harm
      than good. Default is to split.

## 14. Comments

- [ ] Default is **no comment**. Every comment present in the diff adds
      significant value: a non-obvious *why*, a hidden constraint, a
      subtle invariant, a workaround for a specific bug, surprising
      behavior.
- [ ] No comment restates what the next line obviously does
      (`# Return 1` above `return 1;`).
- [ ] No multi-paragraph comment blocks. Long explanations belong in POD
      or `ARCHITECTURE.md`.
- [ ] Comments that reference `ARCHITECTURE.md` or `STYLE_GUIDE.md`
      include the **full path plus a specific section identifier**
      (e.g. `# See ARCHITECTURE.md §2.4 "Database is canonical"`). Bare
      tokens like `D6` or `step 4+5` are not acceptable.
- [ ] Comments do **not** reference `AI_DOCS/*` or other markdown files
      unless absolutely necessary; when in doubt, restate the rule.
- [ ] No transient change-history comments: task IDs, PR numbers,
      "added for the X flow", "removed Z", "fixes issue #123",
      "TODO before merge", changelog-style notes. Those belong in
      commit messages. Comments that describe a **real, durable**
      external contract or hidden consumer (e.g. "DBD::Pg returns this
      column as a string, not a number") are fine; they document
      an invariant, not a change.

## 15. POD

Every shipped `.pm` must have POD. Start from `TEMPLATE.pod` and trim.

### Section placement

- [ ] Top of file (after `use` statements, before real work):
  - `NAME`
  - `DESCRIPTION`
  - `SYNOPSIS`
  - For HashBase-style classes, an `ATTRIBUTES` section listing slots.
- [ ] Inline POD blocks immediately above the relevant sub:
  - `EXPORTS` heading covers each exported function (POD above each).
  - `PUBLIC METHODS` heading covers each public method (POD above each).
  - `PRIVATE METHODS` heading covers each private method (leading
    underscore convention) — POD above each.
- [ ] End of file, under `__END__`:
  - `SOURCE`
  - `MAINTAINERS`
  - `AUTHORS`
  - `COPYRIGHT`
  - any other tail sections from the template.

### POD style

- [ ] POD is brief — one or two sentences describing behavior the reader
      cannot infer from the signature. No wall-of-text retelling of the
      module.
- [ ] Shared explanations live once in `DESCRIPTION`; per-method POD stays
      short rather than repeating.
- [ ] POD **never** references any `.md` document
      (`ARCHITECTURE.md`, `STYLE_GUIDE.md`,
      `STYLE_GUIDE_AGENT_CHECKLIST.md`, `AI_DOCS/*`, `AGENTS.md`,
      etc.). Restate the rule in plain prose if it matters.
- [ ] `podchecker` reports zero errors and zero warnings on every touched
      `.pm`.

## 16. User-facing strings (POD, help, diagnostics)

This applies to POD, command `description` / `summary` / help output, and
strings passed to `die` / `warn` / `croak` / `print` that a user might see.

- [ ] No user-facing string references any `.md` document. Internal docs
      are invisible to users.
- [ ] If the rule or behavior matters, it is restated in plain prose; if
      it does not, the reference is dropped entirely.

## 17. Dependency rules

- [ ] The default SQLite backend (`DBD::SQLite`) is a hard requirement.
- [ ] Non-default DB drivers (`DBD::Pg`, `DBD::mysql`, `DBD::MariaDB`,
      Percona) appear as Suggests/Recommends in `dist.ini`, not hard
      requires. Loaded lazily only when the DSN demands them.
- [ ] Flavor-specific helpers (e.g. `DateTime::Format::*`) are
      Suggests/Recommends, not hard requires — needed only by the flavor
      that uses them.

## 18. Architectural reminders worth re-checking

Foundational architecture rules that agents trip on often enough to
surface here:

- [ ] No `DBIx::Class`. The row layer is hand-written SQL on `DBI`.
- [ ] The database is canonical: schema metadata is introspected from
      the live database; user overrides fill gaps and win on conflict.
- [ ] Old trees (`old/`, `old1/`, `old2/`, …) are not modified in
      place. Borrow by copying out.

---

## Final pass before announcing "ready for review"

- [ ] All three mandatory pre-review checks from `AGENTS.md`
      ("Pre-review checks") ran clean:
  - Style-guide pass (this checklist).
  - POD pass (`podchecker` clean on every touched `.pm`).
  - Util/role/base-class reuse pass: re-scanned touched files for logic
    that already exists in `DBIx::QuickORM::Util*`,
    `DBIx::QuickORM::Role::*`, or a relevant base class. Switched to
    the existing helper where applicable. Extracted shared logic when
    the same code appeared in three or more touched files.
- [ ] Test suite re-run after fixups; nothing regressed.
- [ ] Commits are split per logical change (or amended into the recent
      unpushed commit they fix).

## Workflow note (not pure style)

The following items come from `AGENTS.md`, not `STYLE_GUIDE.md`. They
are listed here because they are easy to miss; the source for any
disagreement is `AGENTS.md`:

- `Object::HashBase` slot-ordering convention (§1) —
  agent workflow preference layered on top of the style guide's
  HashBase rule.
- POD `ATTRIBUTES` section for HashBase-style classes (§15) — agent
  workflow expectation.
- Test layout and origin enforcement (§9) — `TESTING.md` workflow expectation.
- No emojis in commit messages (§0) — repository agent-hygiene rule;
  not style-guide content, but agents are responsible for it.

If any box above is unchecked, the branch is **not** ready for review.
Fix the violation or document why the exception applies, then re-run the
suite.
