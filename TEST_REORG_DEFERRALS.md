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

## D3: CAS count validation is incomplete and coerces nonnumeric values

- Affected paths: `lib/DBIx/QuickORM/CAS/Result.pm:144-177` and
  `t/unit/CAS/Result.t` (`pending_validation` and
  `synchronous_count_validation`).
- Contract: every resolved CAS count must be exactly `-1`, `0`, or `1`,
  whether supplied directly for a synchronous result or returned by a pending
  resolver. Every other defined value must be rejected with an `Invalid
  count` exception and no numeric-conversion warning.
- Evidence and current behavior: synchronous construction returns early from
  `init()` for every defined `count`, so `count => 2`, `-2`, or `many` is
  accepted without validation and later reports the fallback `lost` state.
  Pending `_resolve()` validates with numeric `==`; a resolver result such as
  `many` is coerced to numeric zero with a warning, accepted as a lost CAS
  result, and cached. Pending numeric out-of-range values and `undef` are
  rejected correctly. Narrow Test2 TODO scopes now cover synchronous invalid
  counts, nonnumeric resolver rejection, and the no-warning requirement; the
  rest of the unit test passes.
- Why best judgment is insufficient: resolving this requires a shipped
  runtime validation change and therefore belongs in phase 5 with its normal
  `Changes` entry and focused compatibility review rather than being hidden in
  the test-only coverage phase.
- Blocking scope: this does not block the remaining phase-3 or phase-4 work.
  It blocks final removal or explicit disposition of the new TODO and the
  strict final audit.
- Proposed disposition: centralize warning-free count validation so both
  synchronous construction and pending resolution reject every value outside
  the documented numeric `-1`, `0`, and `1`, then remove both TODO scopes after
  the focused test passes.
