# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::STH;

{

    package Local::STHConnection;
    sub new               { bless {}, shift }
    sub _assert_row_scope { }
    sub dialect           { bless {}, 'Local::STHDialect' }
}

my @rows = ({id => 1}, {id => 2});
my $sth  = DBIx::QuickORM::STH->new(
    connection   => Local::STHConnection->new,
    dbh          => bless({}, 'Local::DBH'),
    sth          => bless({}, 'Local::DBISTH'),
    sql          => {statement => 'SELECT id FROM things'},
    source       => bless({}, 'Local::STHSource'),
    row_source   => bless({}, 'Local::STHRowSource'),
    row_identity => 0,
    result       => 2,
    on_ready     => sub {
        return sub { shift @rows }
    },
);

ok($sth->ready,      'synchronous statement is immediately ready');
ok($sth->got_result, 'synchronous statement owns its result at construction');
is($sth->result, 2,         'statement exposes the driver result');
is($sth->next,   {id => 1}, 'statement pulls the first row through its fetch callback');
is($sth->next,   {id => 2}, 'statement pulls the second row through its fetch callback');
is($sth->next,   undef,     'statement reports exhaustion');
ok($sth->done, 'exhaustion finalizes the statement');

done_testing;
