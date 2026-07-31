# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::SQLBuilder::SQLAbstractPlus;

my $builder = DBIx::QuickORM::SQLBuilder::SQLAbstractPlus->new;
my $caps    = $builder->qorm_capabilities;

ok($builder->DOES('DBIx::QuickORM::Role::SQLBuilder::QuickORMExtensions'), 'extended builder consumes the umbrella role');
is(
    [sort grep { $caps->{$_} } qw/count derived_sources join_sources literal_sources structural_sources upsert/],
    [sort qw/count derived_sources join_sources literal_sources structural_sources upsert/],
    'umbrella composition contributes every reusable extension capability',
);
like($builder->qorm_count(source => 'items')->{statement}, qr/COUNT\(\*\)/, 'a contributed operation is executable');

done_testing;
