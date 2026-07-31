# Test Reorganization Deferrals

This branch-local ledger records significant items deferred to conditional
phase 5. It is removed after every item has a durable disposition.

## D1: Dormant upstream TODO support in `04modifiers.t`

- Affected path: `t/unit/SQLBuilder/Internal/Engine/upstream/04modifiers.t:17`.
- Existing intent: `run_test_case()` checks an optional `$case->{todo}` value
  and, at line 18, wraps that case with the Test2 `todo` tool. The file is a
  human-origin test derived from the SQL::Abstract 2.000001 suite.
- Evidence and current behavior: the only `todo` references in this file are
  the two helper lines; no current case supplies a `todo` field. The file
  therefore runs every assertion normally and passed the independent unit
  suite, both full source suites, and the fresh built-distribution suite.
- Why best judgment is insufficient: removing the dormant branch would alter
  the imported human-authored harness, while retaining Test2 TODO capability
  through the final gate requires an explicit user ruling and dated durable
  disposition. It is also possible that an intended TODO case was lost before
  this reorganization, which cannot be inferred from the current file alone.
- Blocking scope: this does not block phases 2-4 or ordinary test execution.
  It blocks the final strict layout audit and merge disposition.
- Proposed options: remove the unused TODO branch and always execute the
  callback normally; explicitly retain it with a dated phase-5 disposition;
  or identify and restore a genuinely intended TODO case if there is one.

## D2: Dormant upstream TODO support in `05in_between.t`

- Affected path:
  `t/unit/SQLBuilder/Internal/Engine/upstream/05in_between.t:16`.
- Existing intent: `run_test_case()` checks an optional `$case->{todo}` value
  and, at line 17, wraps that case with the Test2 `todo` tool. The file is a
  human-origin test derived from the SQL::Abstract 2.000001 suite.
- Evidence and current behavior: the only `todo` references in this file are
  the two helper lines; no current case supplies a `todo` field. The file
  therefore runs every assertion normally and passed the independent unit
  suite, both full source suites, and the fresh built-distribution suite.
- Why best judgment is insufficient: removing the dormant branch would alter
  the imported human-authored harness, while retaining Test2 TODO capability
  through the final gate requires an explicit user ruling and dated durable
  disposition. It is also possible that an intended TODO case was lost before
  this reorganization, which cannot be inferred from the current file alone.
- Blocking scope: this does not block phases 2-4 or ordinary test execution.
  It blocks the final strict layout audit and merge disposition.
- Proposed options: remove the unused TODO branch and always execute the
  callback normally; explicitly retain it with a dated phase-5 disposition;
  or identify and restore a genuinely intended TODO case if there is one.
