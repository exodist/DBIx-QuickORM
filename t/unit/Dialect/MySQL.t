# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBI ();

BEGIN {
    my $available = eval { require DBD::MariaDB; 1 } || eval { require DBD::mysql; 1 };
    skip_all 'DBD::MariaDB or DBD::mysql is required for this dialect test'
        unless $available;
}

require DBIx::QuickORM::Dialect::MySQL;

{

    package Local::MySQLAsyncStatement;

    sub mysql_async_ready    { 'mysql ready' }
    sub mysql_async_result   { 'mysql result' }
    sub mariadb_async_ready  { 'mariadb ready' }
    sub mariadb_async_result { 'mariadb result' }
}

my $mysql = bless {dbi_driver => 'DBD::mysql'}   => 'DBIx::QuickORM::Dialect::MySQL';
my $maria = bless {dbi_driver => 'DBD::MariaDB'} => 'DBIx::QuickORM::Dialect::MySQL';
my $sth   = bless {} => 'Local::MySQLAsyncStatement';

subtest driver_routing => sub {
    is({$mysql->async_prepare_args},             {async => 1},         'DBD::mysql receives its async prepare flag');
    is({$maria->async_prepare_args},             {mariadb_async => 1}, 'DBD::MariaDB receives its async prepare flag');
    is($mysql->async_ready(sth => $sth),         'mysql ready',        'readiness routes to the mysql method');
    is($maria->async_ready(sth => $sth),         'mariadb ready',      'readiness routes to the MariaDB method');
    is($mysql->async_result(sth => $sth),        'mysql result',       'result collection routes to the mysql method');
    is($maria->async_result(sth => $sth),        'mariadb result',     'result collection routes to the MariaDB method');
    is($mysql->quote_binary_data,                undef,                'DBD::mysql does not need a binary bind attribute');
    is($maria->quote_binary_data,                DBI::SQL_BINARY(),    'DBD::MariaDB uses SQL_BINARY');
    is($mysql->dsn_socket_field('DBD::mysql'),   'mysql_socket',       'mysql socket field is driver-specific');
    is($maria->dsn_socket_field('DBD::MariaDB'), 'mariadb_socket',     'MariaDB socket field is driver-specific');
    like(dies { $mysql->async_cancel }, qr/does not support canceling async queries/, 'MySQL async work cannot be canceled');
};

subtest capabilities_and_json => sub {
    is($mysql->dialect_name, 'MySQL', 'generic family dialect has the MySQL identity');
    ok($mysql->async_supported,         'MySQL family advertises async support');
    ok(!$mysql->async_cancel_supported, 'MySQL family does not advertise cancellation');
    is($mysql->supports_writable_views, 'native', 'simple views may be natively writable');
    is($mysql->supports_type('JSON'),   'JSON',   'logical JSON maps case-insensitively');
    is($mysql->supports_type('uuid'),   undef,    'unknown logical type is unsupported');
    ok($mysql->supports_json_operation('containment'), 'JSON containment is supported');
    is($mysql->json_bind_expression('?'),            'CAST(? AS JSON)', 'generic MySQL binds through a JSON cast');
    is([$mysql->json_path_bind_values(['user', 0])], ['$."user"[0]'],   'JSON path becomes one MySQL path string');
    is(
        $mysql->json_path_expression(
            operation    => 'extract_text',
            document     => 'payload',
            placeholders => ['?'],
        ),
        'JSON_UNQUOTE(JSON_EXTRACT(payload, ?))',
        'text extraction unwraps JSON_EXTRACT',
    );
    is($mysql->json_contains_expression('payload', '?'), 'JSON_CONTAINS(payload, ?)', 'containment uses JSON_CONTAINS');
};

subtest affected_count_and_vendor_detection => sub {
    ok($mysql->cas_count_reliable({}), 'default found-rows behavior gives reliable CAS counts');
    ok(!$mysql->cas_count_reliable({mysql_client_found_rows   => 0}), 'explicitly disabling mysql found-rows is detected');
    ok(!$mysql->cas_count_reliable({mariadb_client_found_rows => 0}), 'explicitly disabling MariaDB found-rows is detected');

    for my $case (
        ['10.11.7-MariaDB'              => 'MariaDB'],
        ['Percona Server 8.0.36'        => 'Percona'],
        ['MySQL Community Server 8.4.0' => 'Community'],
        ['MySQL Enterprise Server'      => 'Community'],
        ['unbranded compatible server'  => undef],
        [undef                          => undef],
        )
    {
        is($mysql->_vendor_from_string($case->[0]), $case->[1], 'vendor parser classifies the server banner');
    }
};

done_testing;
