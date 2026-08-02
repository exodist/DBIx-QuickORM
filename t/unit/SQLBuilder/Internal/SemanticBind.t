# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::SQLBuilder::Internal::SemanticBind;

my $tracked = DBIx::QuickORM::SQLBuilder::Internal::SemanticBind->new(
    value        => 'encoded',
    type         => 'raw',
    tracks_field => 1,
);

is("$tracked", 'encoded', 'semantic bind stringifies to its DBI-ready value');
is(
    $tracked->qorm_bind_spec('payload'),
    {value => 'encoded', type => 'raw', field => 'payload'},
    'tracked bind restores field provenance',
);

my $untracked = DBIx::QuickORM::SQLBuilder::Internal::SemanticBind->new(value => 4, type => 'untyped');
is($untracked->qorm_bind_spec('ignored'), {value => 4, type => 'untyped'}, 'untracked bind omits field provenance');

done_testing;
