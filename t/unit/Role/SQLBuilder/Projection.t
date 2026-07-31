# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::SQLBuilder::SQLAbstractPlus;
use DBIx::QuickORM::Schema::Table;
use DBIx::QuickORM::Schema::Table::Column;

my $column = 'DBIx::QuickORM::Schema::Table::Column';
my $source = DBIx::QuickORM::Schema::Table->new(
    name    => 'people',
    db_name => 'person_records',
    columns => {
        id => $column->new(name => 'id', db_name => 'person_id', order => 1, affinity => 'numeric'),
    },
    primary_key => ['id'],
);
my $builder    = DBIx::QuickORM::SQLBuilder::SQLAbstractPlus->new;
my $projection = $source->_projection(['id'], undef);
my $envelope   = $builder->qorm_select(source => $source, fields => ['id'], projection => $projection, order_by => 'id');

like($envelope->{statement}, qr/"person_id" AS "id"/,                    'projection role gives a renamed physical field its stable output label');
like($envelope->{statement}, qr/ORDER BY "person_records"\."person_id"/, 'projection role orders against the qualified physical field');
ok(!exists($envelope->{projection}), 'producer metadata does not leak into the execution envelope');

done_testing;
