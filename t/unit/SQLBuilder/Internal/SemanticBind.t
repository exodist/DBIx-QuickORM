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
    'tracked bind restores field provenance without claiming an assignment',
);

my $assignment = DBIx::QuickORM::SQLBuilder::Internal::SemanticBind->new(
    value            => 'assigned',
    type             => 'raw',
    tracks_field     => 1,
    write_assignment => 1,
);
is(
    $assignment->qorm_bind_spec('payload'),
    {value => 'assigned', type => 'raw', field => 'payload', write_assignment => 1},
    'an explicit write marker adds complete-assignment provenance',
);

my $untracked = DBIx::QuickORM::SQLBuilder::Internal::SemanticBind->new(value => 4, type => 'untyped');
is($untracked->qorm_bind_spec('ignored'), {value => 4, type => 'untyped'}, 'untracked bind omits field provenance');

done_testing;
