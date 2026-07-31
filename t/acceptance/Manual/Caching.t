# Test origin: AI
use Test2::V0 '!meta', '!pass';
use lib 't/lib';
use DBIx::QuickORM::Test::SQLite;

use DBIx::QuickORM;
use Scalar::Util qw/weaken/;

my $dsn = make_sqlite_db(
    caching => sub {
        my ($dbh) = @_;
        $dbh->do('CREATE TABLE people (id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
        $dbh->do(q{INSERT INTO people (id, name) VALUES (1, 'Bob')});
    }
);

# Acceptance contract: DBIx::QuickORM::Manual::Caching / CONFIGURATION
my $con = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
ok($con->dedup, 'dedup defaults on');
ok($con->cache, 'cache defaults on');

like(
    dies { DBIx::QuickORM->quick(credentials => {dsn => $dsn}, dedup => 0, cache => 1) },
    qr/caching requires deduplication/i,
    'cache without stable identity is rejected',
);

# Acceptance contract: DBIx::QuickORM::Manual::Caching / ROW IDENTITY and PER-CONNECTION, NOT GLOBAL
my $first  = $con->handle('people')->by_id(1);
my $second = $con->handle('people')->by_id(1);
ref_is($first->row_identity, $second->row_identity, 'one connection reuses the canonical row identity');

$first->field(name => 'Robert');
is($second->field('name'), 'Robert', 'facades over one identity share pending state');

my $other = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $third = $other->handle('people')->by_id(1);
ref_is_not($first->row_identity, $third->row_identity, 'another connection has an independent row identity');

# Acceptance contract: DBIx::QuickORM::Manual::Caching / WEAK REFERENCES: NO LEAKS
subtest 'an opaque identity token retains no ORM objects' => sub {
    my ($token, $weak_row, $weak_identity, $weak_connection);
    {
        my $connection = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
        my $row        = $connection->handle('people')->by_id(1);

        $token    = $row->row_identity;
        $weak_row = $row;
        # Observe collection without making the private cell's shape part of the contract.
        $weak_identity   = $row->_identity_cell;
        $weak_connection = $connection;
        weaken($weak_row);
        weaken($weak_identity);
        weaken($weak_connection);

        # Break the ORM's ordinary connection cache so only the token can retain
        # objects after this scope. Connection->disconnect alone leaves that
        # separate ORM/Connection ownership graph intact.
        $connection->orm->disconnect;
    }

    ok(ref($token),       'row_identity returns an opaque comparison token');
    ok(!$weak_row,        'keeping only the token does not retain the Row facade');
    ok(!$weak_identity,   'keeping only the token does not retain the identity cell or its state graph');
    ok(!$weak_connection, 'keeping only the token does not retain the Connection');
};

done_testing;
