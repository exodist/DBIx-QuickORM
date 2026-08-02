# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBI ();

BEGIN {
    skip_all 'DBD::DuckDB is required for this dialect test'
        unless eval { require DBD::DuckDB; 1 };
}

require DBIx::QuickORM::Dialect::DuckDB;

my $dialect = bless {} => 'DBIx::QuickORM::Dialect::DuckDB';

subtest specialization => sub {
    is($dialect->dbi_driver,         'DBD::DuckDB',              'dialect selects the DuckDB driver');
    is($dialect->dialect_name,       'DuckDB',                   'dialect has the DuckDB identity');
    is($dialect->quote_binary_data,  DBI::SQL_BLOB(),            'binary values bind as DuckDB BLOBs');
    is($dialect->datetime_formatter, 'DateTime::Format::SQLite', 'DuckDB uses SQLite-compatible datetime formatting');
    is($dialect->nested_txn_mode,    'join_doom_parent',         'nested work joins and can doom the parent transaction');
    ok($dialect->supports_returning_update, 'UPDATE supports RETURNING');
    ok($dialect->supports_returning_insert, 'INSERT supports RETURNING');
    ok($dialect->supports_returning_delete, 'DELETE supports RETURNING');
    ok($dialect->supports_on_conflict,      'DuckDB supports ON CONFLICT');
    ok(!$dialect->supports_writable_views,  'DuckDB views are not writable');
    ok(!$dialect->async_supported,          'DuckDB does not advertise async support');
};

subtest native_types_and_json => sub {
    is($dialect->supports_type('UUID'),    'UUID', 'logical UUID maps case-insensitively');
    is($dialect->supports_type('jsonb'),   'JSON', 'jsonb uses DuckDB JSON');
    is($dialect->supports_type('unknown'), undef,  'unknown logical type is unsupported');
    is($dialect->supports_type(undef),     undef,  'undefined logical type is unsupported');

    ok($dialect->supports_json_operation('path_exists'),  'path existence is supported');
    ok(!$dialect->supports_json_operation('containment'), 'containment is deliberately unsupported');
    is($dialect->json_bind_expression('?'),                            'CAST(? AS JSON)',              'JSON values use an explicit cast');
    is([$dialect->json_path_bind_values(['user', 0, 'display name'])], ['$."user"[0]."display name"'], 'JSON path is encoded into one DuckDB path string');
    is(
        $dialect->json_path_expression(
            operation    => 'extract_text',
            document     => 'payload',
            placeholders => ['?'],
        ),
        'json_extract_string(payload, ?)',
        'text extraction selects the string-returning function',
    );
    is(
        $dialect->json_path_expression(
            operation    => 'path_exists',
            document     => 'payload',
            placeholders => ['?'],
        ),
        'json_exists(payload, ?)',
        'path existence selects json_exists',
    );
};

subtest savepoints_are_rejected => sub {
    for my $method (qw/create_savepoint commit_savepoint rollback_savepoint/) {
        like(
            dies { $dialect->$method(savepoint => 'nested') },
            qr/Dialect 'DuckDB' does not support savepoints/,
            "$method reports the DuckDB nested-transaction limitation",
        );
    }
};

done_testing;
