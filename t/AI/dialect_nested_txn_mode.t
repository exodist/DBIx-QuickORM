use strict;
use warnings;

use Test2::V0;

use DBIx::QuickORM::Dialect;
use DBIx::QuickORM::Dialect::DuckDB;

is(
    DBIx::QuickORM::Dialect->nested_txn_mode,
    'savepoint',
    'dialects default to real savepoints',
);

is(
    DBIx::QuickORM::Dialect::DuckDB->nested_txn_mode,
    'join_doom_parent',
    'DuckDB requests the parent-dooming fallback',
);

done_testing;
