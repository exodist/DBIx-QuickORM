# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::Iterator;

my @items    = qw/alpha beta/;
my $iterator = DBIx::QuickORM::Iterator->from_generator(
    generator => sub { shift @items },
    ready     => sub { 1 },
);

ok($iterator->DOES('DBIx::QuickORM::Role::Iterator'), 'shipped iterator composes the iterator contract');
ok($iterator->ready,                                  'role-selected constructor retains the readiness callback');
is($iterator->next,   'alpha',           'role-selected constructor retains the generator');
is([$iterator->list], ['alpha', 'beta'], 'iterator contract materializes the full cached sequence after a partial read');

done_testing;
