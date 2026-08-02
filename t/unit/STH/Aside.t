# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::STH::Aside;

{

    package Local::AsideDBISTH;
    sub new    { bless {finished => 0}, shift }
    sub finish { $_[0]->{finished}++; return 1 }
}

{

    package Local::AsideConnection;
    sub new                  { bless {events => []}, shift }
    sub clear_aside          { push @{$_[0]->{events}} => ['clear_aside', $_[1]] }
    sub _release_private_dbh { push @{$_[0]->{events}} => ['release',     @_[1 .. 3]] }
}

my $dbi_sth    = Local::AsideDBISTH->new;
my $connection = Local::AsideConnection->new;
my $dbh        = bless {}, 'Local::AsideDBH';
my $aside      = bless {
    sth        => $dbi_sth,
    dbh        => $dbh,
    connection => $connection,
    owner_pid  => $$,
    },
    'DBIx::QuickORM::STH::Aside';

ok(!$aside->cancel_on_destroy, 'aside specialization drains instead of cancelling on destruction');
$aside->clear;
is($dbi_sth->{finished},            1,                              'aside clear finishes the private statement');
is($connection->{events}->[0]->[0], 'clear_aside',                  'aside clear releases the active aside slot');
is($connection->{events}->[1],      ['release', $dbh, 'aside', $$], 'aside clear returns the private handle with ownership metadata');
$aside->{done} = 1;

done_testing;
