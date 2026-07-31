# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::SQLBuilder::SQLAbstractPlus;

my $builder = DBIx::QuickORM::SQLBuilder::SQLAbstractPlus->new;
my $caps    = $builder->qorm_capabilities;

ok($caps->{sqlabstract_plus},             'builder identifies the extended producer language');
ok($caps->{literal_expressions},          'builder advertises structured literal expressions');
ok($caps->{generated_select_projections}, 'builder advertises stable projection rendering');

my $literal = $builder->literal(sql => 'coalesce(?, 0)', binds => [5]);
is($literal->sql, 'coalesce(?, 0)', 'builder constructs its producer-owned literal value');

done_testing;
