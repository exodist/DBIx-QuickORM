# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::STH::Async;

{

    package Local::AsyncDialect;
    sub async_cancel_supported { 1 }
    sub async_ready            { 1 }

    sub _dbi_call {
        my $self   = shift;
        my %params = @_;
        return 3 if $params{method} eq 'async_result';
        return 1;
    }
}

{

    package Local::AsyncConnection;
    sub new         { bless {cleared => 0, dialect => bless({}, 'Local::AsyncDialect')}, shift }
    sub dialect     { $_[0]->{dialect} }
    sub clear_async { $_[0]->{cleared}++ }
}

my $connection = Local::AsyncConnection->new;
my $sth        = DBIx::QuickORM::STH::Async->new(
    connection   => $connection,
    dbh          => bless({}, 'Local::AsyncDBH'),
    sth          => bless({}, 'Local::AsyncDBISTH'),
    sql          => {statement => 'SELECT 1'},
    source       => bless({}, 'Local::AsyncSource'),
    row_source   => bless({}, 'Local::AsyncRowSource'),
    row_identity => 0,
);

ok($sth->deferred_result,  'async specialization defers its driver result');
ok($sth->cancel_supported, 'async specialization delegates cancellation capability to the dialect');
ok($sth->ready,            'async readiness polls the dialect');
is($sth->result, 3, 'async result is obtained through the dialect DBI boundary');
$sth->set_done;
ok($sth->done, 'async statement reaches terminal state');
is($connection->{cleared}, 1, 'terminal async statement releases the active slot exactly once');

done_testing;
