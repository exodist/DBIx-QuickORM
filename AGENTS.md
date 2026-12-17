# AGENTS.md

## MANDATORY: read the universal agent rules first

This project opts into shared agent guidance while keeping its own documents
authoritative for project-specific rules and design.

- Repository: `git@github.com:exodist/Agents.git`
- Default location: `~/projects/Agents`
- This project's location: as declared in `AGENTS_OVERRIDE.md` under "Agents
  repository location", when that section is present.
- Last synced: d4d15fdabb43ae981189b22fb07b5d0bb13b3a1b (2026-12-13)

Use the declared location when there is one, otherwise the default. If no
checkout is there, **stop and ask the user** whether to clone it and where.
Never clone it for them, and never guess a location.

Shared documents spell their paths against the default location. When this
project declares another, read every such path against the declared one.

Check for pending syncs once, at the start of the session:

    git -C <location> log --oneline <last-synced-sha>..HEAD -- \
        AI_AND_LLM_POLICY.md templates/ agent_scripts/ SYNC.md

No output means nothing to apply. Otherwise follow "Staying in sync" in the
shared `AGENTS.md`: show the user what is pending and let them sync now or
skip it and carry on with what they came here to do. Never sync unasked.

Then read `AGENTS.md` in that checkout and follow the shared guidance this
project has adopted. It points at task-specific guides and procedures.

All documents in THIS repository take priority over the shared repository.
Read the project documents named below; `AGENTS_OVERRIDE.md` records
declarations and explicit shared-rule overrides when present.

<!--
  Everything above is verbatim boilerplate -- do not edit it.
  Everything below is this project's own content.

  Follow ~/projects/Agents/DOCUMENTATION.md. Keep only project-specific
  context here; record deliberate shared-rule differences in
  AGENTS_OVERRIDE.md.
-->

---

## What this project is

`DBIx::QuickORM` is a ground-up ORM rewrite.
`ARCHITECTURE.md` holds the design. `PLAN.md` holds open decisions and the
TODO list. Do not implement a TODO item or an open decision without the
owner's ruling.

CPAN distribution name: `DBIx-QuickORM`

This project follows IPX (`~/projects/Agents/IPX.md`): read it before adding a
module or moving logic between modules.

---

## Canonical sources of truth

1. **`ARCHITECTURE.md`** — the design. Highest project-specific authority.
2. **`RULINGS.md`** — the owner's recorded rulings.
3. **`AGENTS_OVERRIDE.md`** — this project's declarations and overrides.
4. **This file** — project context and conventions.

`PLAN.md` is a working document: it tracks progress and open decisions, and
defines no behavior. `AI_DOCS/` holds task guides, such as
`AI_DOCS/updating-optimizations-manual.md` for refreshing the timings in
DBIx::QuickORM::Manual::Optimizations. When documents conflict, stop and flag the conflict
instead of silently following one.

---

## Reference trees

Earlier experimental implementations (`old/`, `old1/`, `old2/`, `old3/`) and
the first MVP attempt (`mvp/`) live outside this repository, in the sibling
archive `~/projects/exodist/DBIx-QuickORM-archive/`. Its `README.md` says what
each part is. They are prior art only. None defines the rewrite's behavior or
compatibility contract.

---

## Testing

```
~/projects/Agents/bin/agent-test-lock --memory-max 32G -- env TEST_QORM_DOCKER_DIALECTS=1 prove --timer -Ilib -It/lib -j16 -r t/
```

`TEST_QORM_DOCKER_DIALECTS=1` runs the docker tests of the Oracle, SQL Server,
Firebird, and Exasol dialects (`RULINGS.md`, "The new backends are tested in
docker"). Always set it during development. Each of those tests starts one
container through `t/lib/DBIx/QuickORM/Test/Docker.pm`, which skips the test
when docker, the DBI driver, or a client library is missing. The containers
run under the docker daemon, outside the memory cap.

This database project opts into `~/projects/Agents/DATABASES.md`. Database
tests run through `t/lib/DBIx/QuickORM/Test.pm`, which starts every set
(`ARCHITECTURE.md`, section 14) from `DBIx::QuickDB`, each in its own child.

- **Concurrency knob:** `QORM_TEST_CONCURRENCY` (default 4) caps the database
  children one test file runs at once, so `-j16` means up to 64 servers.
  `QORM_TEST_SETS` (comma-separated set names or families) narrows the sets
  while iterating.
- **Memory cap:** 16 matrix files at `-j16` with the default concurrency (29
  sets each, 64 servers at once) peaked at 22.7G (2026-11-21), hence
  `--memory-max 32G`. Re-measure when the suite grows heavier per set.

### Documentation examples

Every code block in the POD of a user-facing module or Manual page has a copy
in an author test that runs it on PostgreSQL (or the database the example
documents): `t/acceptance/examples/` for modules, the Manual pages' own mirrors
under `t/acceptance/Manual/`. `t/acceptance/Examples.t` fails when a covered
module has a block with no copy. Change the copy whenever the example changes,
and add a module to that test's `@COVERED` list when it gains examples.

These mirrors check only what their examples show, and start with
`use Test2::Require::AuthorTesting;`. Behavior they exercise belongs in the
regular unit and acceptance tests as well, which installers run. Do not add
behavior checks to a mirror (`RULINGS.md`, "Documentation example tests are
author tests").

### BSD smoker failures: check SysV semaphores first

A CPAN Testers failure from OpenBSD or NetBSD where PostgreSQL does not start
(`initdb` or the server dies with "could not create semaphores", often "No
space left on device") is almost always the OS's System V semaphore limits,
not a bug here or in DBIx::QuickDB. PostgreSQL, including every throwaway server QuickDB starts,
takes SysV semaphores, and those systems' defaults are tiny (NetBSD: semmni
10, semmns 60): one server can exhaust them, and parallel tests always will.
Do not debug the code for these reports.

The fix is on the smoker's side:

- OpenBSD: `sysctl kern.seminfo.semmni=256 kern.seminfo.semmns=2048`
- NetBSD: `sysctl -w kern.ipc.semmni=256 kern.ipc.semmns=2048 kern.ipc.semmnu=256`

(add the same lines to `/etc/sysctl.conf` to keep them). The owner's Perl
test lab (`~/systems/lab/README.md`, `sys-lab run openbsd|netbsd`) has these
raised, so it will not reproduce such a failure. To confirm one, lower them on
a `--keep` copy and rerun.

---

## Project-specific pre-review gates

Beyond the three universal passes in `~/projects/Agents/AGENTS.md`, this
project also requires:

- Once `lib/` and `t/` exist, run the strict test-layout command recorded in
  `AGENTS_OVERRIDE.md`.

---

## Review files

`reviews/` at the main worktree root is a git worktree on the orphan branch
`reviews`, with no code history. Each review has its own directory there, and
all reviews share `breakdowns/`. The code worktrees ignore it through the
common `info/exclude`.

A review's files stay uncommitted while it is open. Commit them early only
when the owner asks to share the review.

A review is live until its branch merges, then it is a record that must stay
usable after the fact: its notes, flags, guide and discussion shown against
the commits it reviewed. **When a branch or worktree merges to master, close
its review in the same session:**

1. Point `review.json` at fixed commit ids (`base` and `head`), never a
   branch name or `master`. A deleted branch, or a base that moved, leaves
   the review unreadable.
2. When its commits, or contents its records anchor to, will not stay
   reachable from master (a squash, rebase or fold rather than a merge
   commit), pin them under `refs/reviews/<name>` and push that ref. The
   review-build skill gives the recipe.
3. Commit the review's directory plus every breakdown written for it, in
   one commit on `reviews` ("Close the <name> review, merged to master").

A review the owner closes without a merge is closed the same way, or deleted
when the owner says so. Afterward `git -C reviews status` should list only
the reviews still open. `review-helper unused-breakdowns --delete` removes
breakdowns no review uses. It names any broken review and deletes nothing
until that review is fixed.

---

## Complexity auditor

The rewrite is a from-scratch foundations effort. Treat all rewrite
implementation work as work the worktree rule covers for
`~/projects/Agents/skills/complexity-audit/SKILL.md`, and run the auditor for
it, whether or not that work uses a worktree.
