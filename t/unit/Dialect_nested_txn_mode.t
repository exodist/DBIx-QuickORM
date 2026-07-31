# Test origin: AI
use strict;
use warnings;

use Test2::V0;

use DBIx::QuickORM::Dialect;

use constant HAVE_DBD_DUCKDB => eval { require DBD::DuckDB; 1 };

is(
    DBIx::QuickORM::Dialect->nested_txn_mode,
    'savepoint',
    'dialects default to real savepoints',
);

SKIP: {
    skip 'DBD::DuckDB is required for the DuckDB dialect check' unless HAVE_DBD_DUCKDB;
    require DBIx::QuickORM::Dialect::DuckDB;

    is(
        DBIx::QuickORM::Dialect::DuckDB->nested_txn_mode,
        'join_doom_parent',
        'DuckDB requests the parent-dooming fallback',
    );
}

done_testing;
