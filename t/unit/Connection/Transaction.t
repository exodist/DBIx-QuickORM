# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::Connection::Transaction;

my @events;
my $txn = DBIx::QuickORM::Connection::Transaction->new(
    id            => 'txn-1',
    boundary      => 'root',
    on_success    => sub { push @events => 'success' },
    on_failure    => sub { push @events => 'failure' },
    on_completion => sub { push @events => 'completion' },
);

is($txn->state, 'active', 'transaction starts active');
ok(!$txn->complete, 'active transaction is incomplete');
is([$txn->terminate('committed')], [1, undef],               'clean callback termination succeeds');
is(\@events,                       [qw/success completion/], 'commit runs success then completion callbacks');
is($txn->state,                    'committed',              'confirmed outcome is retained');
ok($txn->committed,    'committed predicate reflects the outcome');
ok(!$txn->rolled_back, 'rolled-back predicate rejects a committed outcome');

my $failed = DBIx::QuickORM::Connection::Transaction->new(
    id         => 'txn-2',
    on_failure => sub { die "callback failure\n" },
);
my ($ok, $records) = $failed->terminate('rolled_back');
ok(!$ok, 'callback exception makes termination report failure');
is($records->[0]->{operation}, 'on_failure', 'callback failure records its queue family');
like($records->[0]->{value}, qr/callback failure/, 'callback failure preserves its exact diagnostic');

done_testing;
