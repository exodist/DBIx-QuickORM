# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::SQLBuilder::SQLAbstract::Adapter;

my $builder  = DBIx::QuickORM::SQLBuilder::SQLAbstract::Adapter->new;
my $envelope = $builder->qorm_select(
    source => 'people',
    fields => ['name'],
    where  => {status => {-in => [qw/active invited/]}},
);

like($envelope->{statement}, qr/^SELECT name FROM people WHERE/, 'integration role builds a producer-neutral select envelope');
is(
    [map { [$_->{field}, $_->{value}, $_->{param}, $_->{type}] } @{$envelope->{bind}}],
    [
        [status => 'active',  1, 'field'],
        [status => 'invited', 2, 'field'],
    ],
    'integration role normalizes ordered criteria into field bind specifications',
);
is($envelope->{source}, 'people', 'integration role retains the semantic source');

done_testing;
