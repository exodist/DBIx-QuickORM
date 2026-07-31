# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::SQLBuilder::EmbeddedBind;

my $spec   = {value => 'nested', type => 'raw', bind_args => [4]};
my $marker = DBIx::QuickORM::SQLBuilder::EmbeddedBind->new($spec);

ref_is($marker->spec, $spec, 'trusted nested bind specification is carried by identity');
like(
    dies { DBIx::QuickORM::SQLBuilder::EmbeddedBind->new([]) },
    qr/specification must be a hashref/,
    'non-envelope input is rejected',
);
like(
    dies { DBIx::QuickORM::SQLBuilder::EmbeddedBind->new({value => 1, bind_args => 2}) },
    qr/bind_args.*arrayref/,
    'malformed nested DBI arguments are rejected',
);

done_testing;
