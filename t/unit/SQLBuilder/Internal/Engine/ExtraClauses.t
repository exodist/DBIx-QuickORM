# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::SQLBuilder::Internal::Engine;

my $engine = DBIx::QuickORM::SQLBuilder::Internal::Engine->new;
my ($sql, @bind) = $engine->select({
    with   => [seed => {-select => {select => \1}}],
    select => '*',
    from   => 'seed',
    limit  => 3,
    offset => 2,
});

like($sql, qr/^WITH seed AS \(SELECT 1\) SELECT \* FROM seed/, 'extra-clause role renders a CTE');
like($sql, qr/LIMIT \? OFFSET \?$/,                            'extra-clause role appends pagination');
is(\@bind, [3, 2], 'pagination values remain ordered binds');

done_testing;
