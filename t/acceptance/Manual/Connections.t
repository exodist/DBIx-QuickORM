# Test origin: AI
use Test2::V0 '!meta', '!pass';
use lib 't/lib';
use DBIx::QuickORM::Test::SQLite;

use DBIx::QuickORM;

my $dsn = make_sqlite_db(
    connections => sub {
        my ($dbh) = @_;
        $dbh->do('CREATE TABLE people (id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
        $dbh->do(q{INSERT INTO people (id, name) VALUES (1, 'Bob')});
    }
);

my $calls = 0;
my $con   = DBIx::QuickORM->quick(
    connect => sub {
        $calls++;
        return sqlite_dbh($dsn);
    },
);
my $orm = $con->orm;

# Acceptance contract: DBIx::QuickORM::Manual::Connections / GETTING A CONNECTION
ref_is($orm->connection, $con,             'the ORM memoizes its primary connection');
ref_is($orm->connection, $orm->connection, 'repeated connection calls return the same object');

my $independent = $orm->connect;
ref_is_not($independent, $con, 'connect returns a fresh independent Connection');
is($independent->one(people => {id => 1})->field('name'), 'Bob', 'the independent connection is usable');

# Acceptance contract: DBIx::QuickORM::Manual::Connections / RECONNECTING
my $old_row = $con->one(people => {id => 1});
my $old_dbh = $con->dbh;
$con->reconnect;
ref_is_not($con->dbh, $old_dbh, 'Connection reconnect replaces the DBI handle in place');
ok(!$old_row->is_valid, 'reconnect retires rows from the old epoch');
ok($calls >= 3,         'the connect callback supplies first, independent, and replacement handles');

done_testing;
