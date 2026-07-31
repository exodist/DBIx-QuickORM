# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::Schema::Table::Column;

my $column = DBIx::QuickORM::Schema::Table::Column->new(
    name     => 'payload',
    db_name  => 'payload_json',
    order    => 2,
    type     => \q{JSON},
    nullable => 1,
);

is($column->affinity,             'string', 'column derives affinity from its SQL type');
is($column->_projection_affinity, 'string', 'column exposes usable projection affinity metadata');
$column->mark_volatile;
ok($column->volatile, 'column can be marked volatile after introspection');
$column->clear_volatile;
ok(!$column->volatile, 'column volatility can be cleared by an authoritative hook');

my $copy = $column->clone(name => 'document');
is($copy->name,    'document',     'clone applies caller metadata overrides');
is($copy->db_name, 'payload_json', 'clone retains independent physical naming');
is($column->name,  'payload',      'clone does not mutate the source column');

done_testing;
