# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::SQLBuilder::SQLAbstract::Adapter;

my $builder = DBIx::QuickORM::SQLBuilder::SQLAbstract::Adapter->new(quote_char => '`');
my $where   = $builder->qorm_where(source => 'people', where => {person_id => 9});

is($where->{statement}, ' WHERE ( `person_id` = ? )', 'adapter preserves explicit upstream quoting');
is(
    $where->{bind},
    [{field => 'person_id', value => 9, type => 'field', param => 1}],
    'adapter converts upstream columns binds to QuickORM metadata',
);

my ($sql, @bind) = $builder->select('people', ['person_id'], {active => 1});
like($sql, qr/^SELECT `person_id` FROM `people` WHERE/, 'direct upstream producer API remains available');
is(\@bind, [1], 'direct API retains flat upstream binds');

done_testing;
