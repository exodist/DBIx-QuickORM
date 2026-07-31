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
ok($base->is_sync, 'new handle defaults to synchronous execution');
is($base->where, undef, 'new handle has no optional criteria');

my $filtered = $base->where({id => 4})->limit(1)->async;
ref_is_not($filtered, $base, 'builder operations return a distinct immutable handle');
is($filtered->where, {id => 4}, 'derived handle carries its criteria');
is($filtered->limit, 1,         'derived handle carries its limit');
ok($filtered->is_async, 'execution mode builder selects async');
ok(!$filtered->is_sync, 'async handle no longer reports synchronous mode');
is($base->where, undef, 'base handle remains unchanged after derivation');

my $data = $filtered->data_only;
ref_is($data->data_only, $data, 'data-only flag is represented by its idempotent accessor');
is($data->fields('name')->fields, [qw/id name/], 'field append is idempotent for an existing projection field');

done_testing;
