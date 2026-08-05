# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::Connection;
use DBIx::QuickORM::Handle;
use DBIx::QuickORM::Schema::Table;
use DBIx::QuickORM::Schema::Table::Column;

{

    package Local::HandleConnection;
    use parent 'DBIx::QuickORM::Connection';
    sub _row_class      { 'DBIx::QuickORM::Row' }
    sub _iterator_class { 'DBIx::QuickORM::Iterator' }
    sub DESTROY         { }
}

{

    package Local::HandleDialect;
    sub quote_binary_data { undef }
}

{

    package Local::BindValue;
    use Role::Tiny::With qw/with/;
    use DBIx::QuickORM::Util qw/parse_conflate_args/;
    with 'DBIx::QuickORM::Role::Type';

    our ($ARGS, $RAW_ARGS, $DELEGATED_ARGS, $CALLS);
    sub new { bless {}, shift }

    sub qorm_deflate {
        my $self = shift;
        $CALLS++;
        $RAW_ARGS       = {@_};
        $ARGS           = parse_conflate_args($self, @_);
        $DELEGATED_ARGS = parse_conflate_args(
            value    => $RAW_ARGS->{value},
            field    => $RAW_ARGS->{field},
            source   => $RAW_ARGS->{source},
            dialect  => $RAW_ARGS->{dialect},
            affinity => $RAW_ARGS->{affinity},
        );
        return 'deflated';
    }
}

{

    package Local::CountingBindSource;
    use parent 'DBIx::QuickORM::Schema::Table';

    our $SQL_TYPE_CALLS;

    sub field_sql_type {
        my $self = shift;
        $SQL_TYPE_CALLS++;
        return $self->SUPER::field_sql_type(@_);
    }
}

{

    package Local::BindStatement;
    sub new        { bless {calls => []}, shift }
    sub bind_param { my $self = shift; push @{$self->{calls}} => [@_]; return 1 }
}

my $connection = bless {}, 'Local::HandleConnection';
my $column     = 'DBIx::QuickORM::Schema::Table::Column';
my $source     = DBIx::QuickORM::Schema::Table->new(
    name    => 'people',
    columns => {
        id   => $column->new(name => 'id',   order => 1, affinity => 'numeric'),
        name => $column->new(name => 'name', order => 2, affinity => 'string'),
    },
    primary_key => ['id'],
);
my $base = DBIx::QuickORM::Handle->new(connection => $connection, source => $source);

is($base->fields, [qw/id name/], 'handle initializes its default field projection from the source');
ok($base->is_sync,       'new handle defaults to synchronous execution');
ok(!$base->is_data_only, 'new handle does not use data-only results');
ok(!$base->is_distinct,  'new handle does not request distinct results');
is($base->where, undef, 'new handle has no optional criteria');
ok($base->check_row_source_storage, 'cross-source Row storage checking defaults on');

my $unchecked = $base->check_row_source_storage(0);
ref_is_not($unchecked, $base, 'storage checking returns an immutable successor when set');
ok(!$unchecked->check_row_source_storage,                             'a false argument disables storage checking');
ok($base->check_row_source_storage,                                   'changing storage checking does not mutate the original');
ok(!$base->check_row_source_storage(undef)->check_row_source_storage, 'an undef argument is normalized to false');
ok($base->check_row_source_storage('yes')->check_row_source_storage,  'a true argument is normalized to true');

$base->_row_materialization;
ok(exists($base->{row_source_cache}), 'materialization caches its Row-source decision');
my $cache_reset = $base->check_row_source_storage(0);
ok(!exists($cache_reset->{row_source_cache}), 'toggling storage checking clears the inherited compatibility cache');

my $filtered = $base->where({id => 4})->limit(1)->async;
ref_is_not($filtered, $base, 'builder operations return a distinct immutable handle');
is($filtered->where, {id => 4}, 'derived handle carries its criteria');
is($filtered->limit, 1,         'derived handle carries its limit');
ok($filtered->is_async, 'execution mode builder selects async');
ok(!$filtered->is_sync, 'async handle no longer reports synchronous mode');
is($base->where, undef, 'base handle remains unchanged after derivation');

my $data = $filtered->data_only;
ref_is($data->data_only, $data, 'data-only flag is represented by its idempotent accessor');
ok($data->is_data_only,                'data-only successor reports its state');
ok(!$data->is_distinct,                'data-only successor does not report unrelated distinct state');
ok(!$filtered->is_data_only,           'data_only does not mutate its source handle');
ok(!$base->is_data_only,               'data_only does not mutate the base handle');
ok(!$data->data_only(0)->is_data_only, 'a data-only successor can report the flag disabled again');

my $distinct = $filtered->distinct;
ref_is($distinct->distinct, $distinct, 'distinct flag is represented by its idempotent builder');
ok($distinct->is_distinct,               'distinct successor reports its state');
ok(!$distinct->is_data_only,             'distinct successor does not report unrelated data-only state');
ok(!$filtered->is_distinct,              'distinct does not mutate its source handle');
ok(!$base->is_distinct,                  'distinct does not mutate the base handle');
ok(!$distinct->distinct(0)->is_distinct, 'a distinct successor can report the flag disabled again');
is($data->fields('name')->fields, [qw/id name/], 'field append is idempotent for an existing projection field');

subtest bind_conflation_context => sub {
    my $dialect      = bless {}, 'Local::HandleDialect';
    my $con          = bless {dialect => $dialect}, 'Local::HandleConnection';
    my $typed_source = Local::CountingBindSource->new(
        name    => 'typed',
        columns => {
            value => $column->new(
                name     => 'value',
                order    => 1,
                affinity => 'string',
                sql_type => 'VARCHAR(40)',
            ),
        },
    );
    my $handle = DBIx::QuickORM::Handle->new(connection => $con, source => $typed_source);
    my $value  = Local::BindValue->new;
    my $sth    = Local::BindStatement->new;
    my $sql    = {
        source => $typed_source,
        bind   => [
            {
                field => 'value',
                value => $value,
                param => 1,
                type  => 'field',
            },
        ],
    };

    $Local::BindValue::CALLS = 0;
    my @prepared = $handle->_prepare_bind_item($sql->{bind}->[0], $typed_source);
    is(\@prepared, [1, 'deflated'], 'bind preparation returns the exact DBI arguments');
    $handle->_do_binds($sth, $sql);
    is(
        $Local::BindValue::ARGS,
        {
            affinity => 'string',
            class    => 'Local::BindValue',
            field    => 'value',
            dialect  => $dialect,
            source   => $typed_source,
            sql_type => 'VARCHAR(40)',
            value    => $value,
        },
        'per-value Type deflation receives affinity and concrete SQL type',
    );
    is($Local::CountingBindSource::SQL_TYPE_CALLS,    1,             'bind deflation probes a known concrete SQL type once');
    is($Local::BindValue::CALLS,                      1,             'DBI binding reuses the value from earlier bind preparation');
    is($Local::BindValue::DELEGATED_ARGS->{sql_type}, 'VARCHAR(40)', 'delegated bind deflation restores concrete SQL metadata');
    ok(!grep(m/^_/, keys %{$Local::BindValue::RAW_ARGS}), 'bind Type callbacks receive no private resolution arguments');
    is($sth->{calls}, [[1, 'deflated']], 'the deflated value is bound');

    $Local::CountingBindSource::SQL_TYPE_CALLS = 0;
    my $unknown_source = Local::CountingBindSource->new(
        name    => 'unknown_typed',
        columns => {
            value => $column->new(
                name     => 'value',
                order    => 1,
                affinity => 'string',
            ),
        },
    );
    $handle                          = DBIx::QuickORM::Handle->new(connection => $con, source => $unknown_source);
    $sql->{source}                   = $unknown_source;
    $sql->{bind}->[0]->{qorm_source} = $unknown_source;
    delete $sql->{bind}->[0]->{sent_value};
    $handle->_do_binds(Local::BindStatement->new, $sql);
    is($Local::CountingBindSource::SQL_TYPE_CALLS, 1, 'bind deflation probes an unknown concrete SQL type once');
    ok(!defined($Local::BindValue::ARGS->{sql_type}),           'an unavailable concrete SQL type remains undefined');
    ok(!defined($Local::BindValue::DELEGATED_ARGS->{sql_type}), 'delegated unavailable concrete SQL type remains undefined');
};

done_testing;
