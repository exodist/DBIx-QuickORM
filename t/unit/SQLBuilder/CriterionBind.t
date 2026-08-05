# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::SQLBuilder::CriterionBind;

my $marker = DBIx::QuickORM::SQLBuilder::CriterionBind->new(
    value             => 'stored',
    representation    => 'raw',
    bind_args         => [12],
    guard_observation => 1,
);

is($marker->value,             'stored', 'marker retains the criterion value');
is($marker->representation,    'raw',    'marker retains value provenance');
is($marker->bind_args,         [12],     'marker retains DBI bind arguments');
is($marker->guard_observation, 1,        'marker retains exact guard-observation provenance');
like(
    dies { DBIx::QuickORM::SQLBuilder::CriterionBind->new(value => 1, representation => 'literal') },
    qr/representation must be 'ordinary' or 'raw'/,
    'unknown representation is rejected',
);
like(
    dies { DBIx::QuickORM::SQLBuilder::CriterionBind->new(value => 1, representation => 'raw', bind_args => {}) },
    qr/bind_args.*arrayref/,
    'bind arguments must have the transport shape',
);
like(
    dies { DBIx::QuickORM::SQLBuilder::CriterionBind->new(value => 1, representation => 'raw', guard_observation => 0) },
    qr/guard_observation.*exactly 1/,
    'guard observation has one unambiguous true value',
);

done_testing;
