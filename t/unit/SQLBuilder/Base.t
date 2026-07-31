# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::SQLBuilder::Base;

my $builder = DBIx::QuickORM::SQLBuilder::Base->new;

ok($builder->DOES('DBIx::QuickORM::Role::SQLBuilder'), 'base composes the SQL-builder transport contract');
is(
    $builder->qorm_envelope({statement => 'SELECT 1', bind => []}),
    {statement => 'SELECT 1', bind => []},
    'base preserves a valid execution envelope',
);
like(
    dies { $builder->qorm_select(source => 'things') },
    qr/does not support select/,
    'partial base reports an unsupported producer operation',
);

done_testing;
