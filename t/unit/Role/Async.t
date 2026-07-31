# Test origin: AI
use strict;
use warnings;

use Test2::V0;

{

    package Local::AsyncRoleProbe;
    use Role::Tiny::With qw/with/;

    sub new              { bless {owner => 1, ready => 1, done => 1}, shift }
    sub connection       { $_[0]->{connection} }
    sub source           { 'source' }
    sub row_source       { 'row_source' }
    sub row_identity     { 0 }
    sub only_one         { 0 }
    sub got_result       { 1 }
    sub result           { 1 }
    sub ready            { $_[0]->{ready} }
    sub done             { $_[0]->{done} }
    sub set_done         { $_[0]->{done} = 1 }
    sub clear            { }
    sub _next            { }
    sub row_scope        { }
    sub row_epoch        { }
    sub in_owner_process { $_[0]->{owner} }

    with 'DBIx::QuickORM::Role::Async';
}

my $probe = Local::AsyncRoleProbe->new;
ok($probe->DOES('DBIx::QuickORM::Role::STH'), 'async composition includes the statement-handle contract');
ok($probe->wait,                              'wait returns the successful readiness value');
ok($probe->assert_owner_process,              'owner-process guard accepts the creating process');

$probe->{owner} = 0;
like(
    dies { $probe->assert_owner_process },
    qr/different process than the one that created it/,
    'owner-process guard rejects an inherited handle',
);

done_testing;
