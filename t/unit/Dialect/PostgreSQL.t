# Test origin: AI
use strict;
use warnings;

use Test2::V0;

BEGIN {
    skip_all 'DBD::Pg is required for this dialect test'
        unless eval { require DBD::Pg; 1 };
}

require DBIx::QuickORM::Dialect::PostgreSQL;

{

    package Local::PostgreSQLStatement;
    sub pg_result { 'query result' }
}

{

    package Local::PostgreSQLSelectionHandle;

    sub new {
        my ($class, $selected) = @_;
        return bless {selected => $selected, probes => 0}, $class;
    }

    sub selectrow_array {
        my ($self, $sql) = @_;
        die "unexpected selection probe '$sql'\n" unless $sql eq 'SELECT current_database()';
        $self->{probes}++;
        return $self->{selected};
    }
}

{

    package Local::PostgreSQLHandle;

    sub new { bless {calls => []}, shift }

    sub pg_ready  { 'query ready' }
    sub pg_cancel { 'query canceled' }

    sub pg_savepoint {
        my $self = shift;
        push @{$self->{calls}} => [savepoint => @_];
        return 'saved';
    }

    sub pg_release {
        my $self = shift;
        push @{$self->{calls}} => [release => @_];
        return 'released';
    }

    sub pg_rollback_to {
        my $self = shift;
        push @{$self->{calls}} => [rollback_to => @_];
        return 'rolled back';
    }
}

{

    package Local::PostgreSQL93;
    use parent -norequire, 'DBIx::QuickORM::Dialect::PostgreSQL';
    sub db_version { '9.3.25' }
}

{

    package Local::PostgreSQL94;
    use parent -norequire, 'DBIx::QuickORM::Dialect::PostgreSQL';
    sub db_version { '9.4.0' }
}

{

    package Local::PostgreSQLSource;

    sub new {
        my ($class, %params) = @_;
        return bless \%params, $class;
    }

    sub is_view           { $_[0]->{is_view} }
    sub source_db_moniker { $_[0]->{name} }
    sub mutates_on_write  { $_[0]->{mutates_on_write} }
}

my $dbh     = Local::PostgreSQLHandle->new;
my $sth     = bless {}            => 'Local::PostgreSQLStatement';
my $dialect = bless {dbh => $dbh} => 'DBIx::QuickORM::Dialect::PostgreSQL';

subtest specialization_and_async => sub {
    is($dialect->dbi_driver,         'DBD::Pg',                        'dialect selects the PostgreSQL driver');
    is($dialect->dialect_name,       'PostgreSQL',                     'dialect has the PostgreSQL identity');
    is($dialect->quote_binary_data,  {pg_type => DBD::Pg::PG_BYTEA()}, 'binary values use the pg bytea bind type');
    is($dialect->datetime_formatter, 'DateTime::Format::Pg',           'dialect selects the PostgreSQL datetime formatter');
    ok($dialect->supports_returning_update, 'UPDATE supports RETURNING');
    ok($dialect->supports_returning_insert, 'INSERT supports RETURNING');
    ok($dialect->supports_returning_delete, 'DELETE supports RETURNING');
    ok($dialect->supports_on_conflict,      'PostgreSQL supports ON CONFLICT');
    is($dialect->supports_writable_views, 'native', 'simple views may be natively writable');

    ok($dialect->async_supported,        'PostgreSQL advertises async support');
    ok($dialect->async_cancel_supported, 'PostgreSQL advertises async cancellation');
    is({$dialect->async_prepare_args},      {pg_async => DBD::Pg::PG_ASYNC()}, 'async prepare uses the pg driver flag');
    is($dialect->async_ready,               'query ready',                     'readiness delegates to the database handle');
    is($dialect->async_result(sth => $sth), 'query result',                    'result collection delegates to the statement');
    is($dialect->async_cancel,              'query canceled',                  'cancellation delegates to the database handle');
};

subtest selected_database_assertion => sub {
    my $matching_dbh = Local::PostgreSQLSelectionHandle->new('quickdb');
    my $matching     = DBIx::QuickORM::Dialect::PostgreSQL->new(
        dbh     => $matching_dbh,
        db_name => 'quickdb',
    );
    is($matching->_assert_database_selection('quickdb'), 'quickdb', 'the matching selected database is accepted');
    is($matching_dbh->{probes},                          1,         'the live selection is probed exactly once');

    my $mismatch = DBIx::QuickORM::Dialect::PostgreSQL->new(
        dbh     => Local::PostgreSQLSelectionHandle->new('otherdb'),
        db_name => 'quickdb',
    );
    like(
        dies { $mismatch->_assert_database_selection('quickdb') },
        qr/selected database 'otherdb'.*asserted db_name 'quickdb'/,
        'a different selected PostgreSQL database is rejected',
    );

    my $undetermined = DBIx::QuickORM::Dialect::PostgreSQL->new(
        dbh     => Local::PostgreSQLSelectionHandle->new(undef),
        db_name => 'quickdb',
    );
    like(
        dies { $undetermined->_assert_database_selection('quickdb') },
        qr/did not report a selected database/,
        'an undetermined PostgreSQL selection is rejected clearly',
    );
};

subtest instead_of_trigger_write_trust => sub {
    my $trigger_dialect = bless {
        all_triggers => {
            trigger_view => [{instead_of => 1}],
            plain_view   => [{instead_of => 0}],
            mixed_view   => [
                {event => 'INSERT ', instead_of => 1},
                {event => 'UPDATE ', instead_of => 0},
            ],
        },
        trigger_catalog_available => 1,
    } => 'DBIx::QuickORM::Dialect::PostgreSQL';

    my $trigger_view = Local::PostgreSQLSource->new(
        is_view          => 1,
        name             => 'trigger_view',
        mutates_on_write => 0,
    );
    ok($trigger_dialect->source_write_is_trigger_handled($trigger_view),    'a known INSTEAD OF trigger handles the view write');
    ok(!$trigger_dialect->returning_reflects_write($trigger_view),          'its pseudo-RETURNING row remains untrusted despite explicit nonmutation');
    ok(!$trigger_dialect->source_affected_count_trustworthy($trigger_view), 'its affected count is untrustworthy for the same reason');

    my $plain_view = Local::PostgreSQLSource->new(
        is_view          => 1,
        name             => 'plain_view',
        mutates_on_write => 0,
    );
    ok(!$trigger_dialect->source_write_is_trigger_handled($plain_view), 'an ordinary view trigger is not INSTEAD OF handling');
    ok($trigger_dialect->returning_reflects_write($plain_view),         'explicitly nonmutating ordinary view RETURNING remains trusted');

    my $table = Local::PostgreSQLSource->new(is_view => 0, name => 'trigger_view', mutates_on_write => 0);
    ok(!$trigger_dialect->source_write_is_trigger_handled($table), 'a table is not trigger-handled by a same-named view entry');

    my $mixed_view = Local::PostgreSQLSource->new(
        is_view          => 1,
        name             => 'mixed_view',
        mutates_on_write => 0,
    );
    ok($trigger_dialect->source_write_is_trigger_handled($mixed_view, 'insert'),   'the matching INSTEAD OF INSERT event is trigger-handled');
    ok(!$trigger_dialect->source_write_is_trigger_handled($mixed_view, 'update'),  'an ordinary UPDATE trigger does not replace native view updates');
    ok(!$trigger_dialect->returning_reflects_write($mixed_view, 'insert'),         'INSERT pseudo-RETURNING remains untrusted');
    ok($trigger_dialect->returning_reflects_write($mixed_view, 'update'),          'the unrelated INSERT trigger does not distrust UPDATE RETURNING');
    ok($trigger_dialect->source_affected_count_trustworthy($mixed_view, 'update'), 'the unrelated INSERT trigger does not degrade UPDATE counts');
};

subtest native_types_and_json => sub {
    is($dialect->supports_type('UUID'),                'UUID',            'logical UUID maps case-insensitively');
    is($dialect->supports_type('timestamptz'),         'TIMESTAMPTZ',     'timestamp with timezone has a native mapping');
    is($dialect->supports_type('unknown'),             undef,             'unknown logical type is unsupported');
    is([$dialect->json_path_bind_values(['user', 0])], ['user', '0'],     'each PostgreSQL JSON path step is bound separately');
    is($dialect->json_bind_expression('?'),            'CAST(? AS JSON)', 'JSON values use an explicit cast');
    is(
        $dialect->json_path_expression(
            operation    => 'extract_text',
            document     => 'payload',
            placeholders => ['?', '?'],
        ),
        '(payload #>> ARRAY[CAST(? AS TEXT), CAST(? AS TEXT)])',
        'text extraction renders a bound PostgreSQL path array',
    );
    is(
        $dialect->json_contains_expression('payload', '?'),
        '(CAST(payload AS JSONB) @> CAST(? AS JSONB))',
        'containment compares JSONB values',
    );

    my $old = bless {} => 'Local::PostgreSQL93';
    my $new = bless {} => 'Local::PostgreSQL94';
    ok(!$old->supports_json_operation('containment'), 'PostgreSQL 9.3 does not advertise JSONB containment');
    ok($new->supports_json_operation('containment'),  'PostgreSQL 9.4 advertises JSONB containment');
};

subtest native_savepoint_api => sub {
    is($dialect->create_savepoint(savepoint => 'nested'),   'saved',       'create uses pg_savepoint');
    is($dialect->commit_savepoint(savepoint => 'nested'),   'released',    'commit uses pg_release');
    is($dialect->rollback_savepoint(savepoint => 'nested'), 'rolled back', 'rollback uses pg_rollback_to');
    is(
        $dbh->{calls},
        [
            [savepoint   => 'nested'],
            [release     => 'nested'],
            [rollback_to => 'nested'],
        ],
        'savepoint name is passed unchanged to the native driver API',
    );
};

done_testing;
