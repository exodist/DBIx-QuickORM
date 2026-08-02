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
my $dsn = "dbi:SQLite:dbname=$dir/autorow.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE examples (id INTEGER PRIMARY KEY, snapshot TEXT)');
$dbh->do(q{INSERT INTO examples (id, snapshot) VALUES (1, 'column value')});
$dbh->disconnect;

my $connection = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $row        = $connection->handle('examples')->by_id(1);

is($row->field('snapshot'), 'column value', 'the colliding column remains available through field()');
my $snapshot = $row->snapshot;
isa_ok($snapshot, ['DBIx::QuickORM::Row'], 'the inherited snapshot method is not replaced by an autorow accessor');
is(ref($snapshot), ref($row), 'snapshot retains the source-specific Row subclass');

done_testing;
