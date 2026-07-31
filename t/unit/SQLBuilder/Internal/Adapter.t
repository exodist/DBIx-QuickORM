# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::SQLBuilder::Internal::Adapter;

my $builder  = DBIx::QuickORM::SQLBuilder::Internal::Adapter->new;
my $envelope = $builder->qorm_where(source => 'things', where => {thing_id => 7});

like($envelope->{statement}, qr/thing_id = \?/, 'adapter renders Internal criteria');
is(
    $envelope->{bind},
    [{field => 'thing_id', value => 7, type => 'field', param => 1}],
    'adapter normalizes columns-shaped engine binds into execution metadata',
);
ok($builder->DOES('DBIx::QuickORM::Role::SQLBuilder'), 'adapter carries the producer transport role');

done_testing;
