# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::SQLBuilder::Internal::Engine;

my $engine = DBIx::QuickORM::SQLBuilder::Internal::Engine->new(bindtype => 'columns');
my ($sql, @bind) = $engine->where({status => 'ready', score => {'>' => 10}});

like($sql, qr/status = \?/, 'engine expands equality criteria');
like($sql, qr/score > \?/,  'engine expands comparison criteria');
is([map { $_->[1] } @bind], bag { item 'ready'; item 10; end }, 'engine retains both bound values');

my $clone = $engine->clone;
ref_is_not($clone, $engine, 'engine clone is a distinct producer');
$clone->{render_op}->{test_only} = '_render_op';
ok(!exists($engine->{render_op}->{test_only}), 'engine clone copies mutable dispatch tables');

done_testing;
