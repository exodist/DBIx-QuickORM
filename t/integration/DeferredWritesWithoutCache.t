# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/deferred.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT)');
$dbh->do(q{INSERT INTO items (id, name) VALUES (1, 'before'), (2, 'delete me')});
$dbh->disconnect;

my $connection = DBIx::QuickORM->quick(
    credentials => {dsn => $dsn},
    dedup       => 0,
    cache       => 0,
);
my $items = $connection->handle('items');

subtest forked_update_waits_for_success => sub {
    my $row = $items->by_id(1);
    my $sth = $items->row($row)->forked->update({name => 'after'});

    is($row->field('name'), 'before', 'row state is unchanged while the write is pending');
    $sth->set_done;
    is($row->field('name'), 'after', 'row state changes after successful completion');
};

subtest forked_delete_waits_for_success => sub {
    my $row = $items->by_id(2);
    my $sth = $items->row($row)->forked->delete;

    ok($row->is_valid, 'row remains valid while the delete is pending');
    $sth->set_done;
    ok(!$row->is_valid, 'row is invalidated after successful completion');
};

done_testing;
