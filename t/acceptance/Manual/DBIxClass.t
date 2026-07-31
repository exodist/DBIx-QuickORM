# Test origin: AI
use Test2::V0 '!meta', '!pass';
use lib 't/lib';
use DBIx::QuickORM::Test::SQLite;

use DBIx::QuickORM;

my $dsn = make_sqlite_db(
    'dbix-class-map' => sub {
        my ($dbh) = @_;
        $dbh->do('CREATE TABLE people (id INTEGER PRIMARY KEY, surname TEXT NOT NULL)');
        $dbh->do(q{INSERT INTO people (id, surname) VALUES (1, 'smith'), (2, 'jones')});
    }
);

my $con = DBIx::QuickORM->quick(credentials => {dsn => $dsn});

# Acceptance contract: DBIx::QuickORM::Manual::DBIxClass / CORE OBJECTS and QUICK REFERENCE
isa_ok($con, ['DBIx::QuickORM::Connection'], 'storage maps to a Connection');

my $handle = $con->handle(people => {surname => 'smith'});
isa_ok($handle, ['DBIx::QuickORM::Handle'], 'a ResultSet-like query maps to a Handle');

my $row = $handle->one;
isa_ok($row, ['DBIx::QuickORM::Row'], 'a Result-like record maps to a Row');
is($row->field('surname'), 'smith', 'the mapped search/one workflow returns the matching value');

my $iterator = $con->handle('people')->order_by('id')->iterator;
isa_ok($iterator, ['DBIx::QuickORM::Iterator'], 'row-at-a-time traversal uses an Iterator');
is($iterator->next->field('surname'), 'smith', 'iterator next returns a Row');

# Acceptance contract: DBIx::QuickORM::Manual::DBIxClass / TRANSACTIONS
my $txn = $con->txn(sub { $con->insert(people => {id => 3, surname => 'doe'}) });
ok($txn->committed, 'txn_do-like work maps to a committed txn callback');

done_testing;
