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

{

    package Local::MySQLSelectionHandle;

    sub new {
        my ($class, %params) = @_;
        return bless {
            Driver     => {Name => 'MariaDB'},
            selections => $params{selections},
            use_error  => $params{use_error},
            use_result => exists($params{use_result}) ? $params{use_result} : 1,
            use_errstr => $params{use_errstr},
            probes     => [],
            uses       => [],
        }, $class;
    }

    sub selectrow_array {
        my ($self, $sql) = @_;
        die "unexpected selection probe '$sql'\n" unless $sql eq 'SELECT DATABASE()';
        push @{$self->{probes}} => $sql;
        return shift @{$self->{selections}};
    }

    sub quote_identifier {
        my ($self, $name) = @_;
        $name =~ s/`/``/g;
        return "`$name`";
    }

    sub do {
        my ($self, $sql) = @_;
        push @{$self->{uses}} => $sql;
        die $self->{use_error} if defined $self->{use_error};
        return $self->{use_result};
    }

    sub errstr { $_[0]->{use_errstr} }
}

{

    package Local::UnprintableMySQLSelectionError;

    use overload '""' => sub { die "selection error stringification failed\n" }, fallback => 0;

    sub new { bless {}, shift }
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

sub _selection_dialect {
    my ($dbh) = @_;
    return DBIx::QuickORM::Dialect::MySQL->new(
        dbh        => $dbh,
        db_name    => 'quickdb',
        db_vendor  => 'MariaDB',
        dbi_driver => 'DBD::MariaDB',
    );
}

subtest selected_database_assertion => sub {
    my $matching_dbh = Local::MySQLSelectionHandle->new(selections => ['quickdb']);
    my $matching     = _selection_dialect($matching_dbh);
    is($matching->_assert_database_selection('quickdb'), 'quickdb', 'the matching selected database is accepted');
    is($matching_dbh->{uses},                            [],        'a matching selection does not run USE');

    my $mismatch = _selection_dialect(Local::MySQLSelectionHandle->new(selections => ['otherdb']));
    like(
        dies { $mismatch->_assert_database_selection('quickdb') },
        qr/selected database 'otherdb'.*asserted db_name 'quickdb'.*MySQL may normalize database-name case.*DATABASE\(\)/,
        'a different selected MySQL database is rejected',
    );

    my $case_mismatch = _selection_dialect(Local::MySQLSelectionHandle->new(selections => ['myapp']));
    like(
        dies { $case_mismatch->_assert_database_selection('MyApp') },
        qr/selected database 'myapp'.*asserted db_name 'MyApp'.*set db_name to the spelling returned by DATABASE\(\)/,
        'a case-normalized selected name is rejected with an actionable server-spelling hint',
    );

    my $unselected_dbh = Local::MySQLSelectionHandle->new(selections => [undef, 'quickdb']);
    my $unselected     = _selection_dialect($unselected_dbh);
    is($unselected->_assert_database_selection('quickdb'), 'quickdb',         'an unselected handle selects and verifies the assertion');
    is($unselected_dbh->{uses},                            ['USE `quickdb`'], 'USE quotes the asserted real name as an identifier');
    is(scalar(@{$unselected_dbh->{probes}}),               2,                 'selection is probed again after USE');

    my $injection_name = 'quick`db';
    my $quoted_dbh     = Local::MySQLSelectionHandle->new(selections => [undef, $injection_name]);
    is(
        _selection_dialect($quoted_dbh)->_assert_database_selection($injection_name),
        $injection_name,
        'a real name needing identifier quoting can be selected',
    );
    is($quoted_dbh->{uses}, ['USE `quick``db`'], 'identifier quoting prevents the real name from becoming SQL syntax');

    my $synthetic = _selection_dialect(Local::MySQLSelectionHandle->new(selections => [undef]));
    like(
        dies { $synthetic->_assert_database_selection(undef) },
        qr/no selected database and no asserted db_name/,
        'an unselected handle cannot turn a synthetic Quick identity into USE',
    );

    my $failed_use = _selection_dialect(Local::MySQLSelectionHandle->new(
        selections => [undef],
        use_error  => "unknown database\n",
    ));
    like(
        dies { $failed_use->_assert_database_selection('quickdb') },
        qr/Could not select asserted MySQL database 'quickdb'.*unknown database/s,
        'a failed selection croaks with the asserted target and driver error',
    );

    my $reported_use = _selection_dialect(Local::MySQLSelectionHandle->new(
        selections => [undef],
        use_result => undef,
        use_errstr => 'driver rejected database selection',
    ));
    like(
        dies { $reported_use->_assert_database_selection('quickdb') },
        qr/Could not select asserted MySQL database 'quickdb'.*driver rejected database selection/,
        'an undefined USE result preserves the error reported on the handle',
    );

    my $silent_use = _selection_dialect(Local::MySQLSelectionHandle->new(
        selections => [undef],
        use_result => undef,
    ));
    like(
        dies { $silent_use->_assert_database_selection('quickdb') },
        qr/Could not select asserted MySQL database 'quickdb'.*the driver returned no result/,
        'an undefined USE result receives the shared fallback diagnostic',
    );

    my $unprintable_use = _selection_dialect(Local::MySQLSelectionHandle->new(
        selections => [undef],
        use_error  => Local::UnprintableMySQLSelectionError->new,
    ));
    like(
        dies { $unprintable_use->_assert_database_selection('quickdb') },
        qr/Could not select asserted MySQL database 'quickdb'.*Exception could not be stringified/s,
        'a foreign selection exception cannot replace the contextual failure while being stringified',
    );

    my $wrong_after_use = _selection_dialect(Local::MySQLSelectionHandle->new(selections => [undef, 'otherdb']));
    like(
        dies { $wrong_after_use->_assert_database_selection('quickdb') },
        qr/selected database 'otherdb' after USE.*asserted db_name 'quickdb'.*MySQL may normalize database-name case.*DATABASE\(\)/,
        'the selected database is verified after USE',
    );

    my $case_after_use_dbh = Local::MySQLSelectionHandle->new(selections => [undef, 'myapp']);
    like(
        dies { _selection_dialect($case_after_use_dbh)->_assert_database_selection('MyApp') },
        qr/selected database 'myapp' after USE.*asserted db_name 'MyApp'.*set db_name to the spelling returned by DATABASE\(\)/,
        'post-USE case normalization is rejected with the same actionable hint',
    );
    is($case_after_use_dbh->{uses}, ['USE `MyApp`'], 'the attempted USE preserves the configured spelling before reporting normalization');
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
