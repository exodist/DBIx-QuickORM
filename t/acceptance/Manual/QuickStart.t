# Test origin: AI
use Test2::V0 '!meta', '!pass';
use lib 't/lib';
use DBIx::QuickORM::Test::SQLite;

use DBIx::QuickORM;

my $dsn = make_sqlite_db(
    'quick-start' => sub {
        my ($dbh) = @_;
        $dbh->do('CREATE TABLE users (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, email TEXT NOT NULL)');
        $dbh->do(q{INSERT INTO users (name, email) VALUES ('Alice', 'alice@example.test')});
    }
);

# Acceptance contract: DBIx::QuickORM::Manual::QuickStart / CONNECT and FETCH ROWS
my $con = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
isa_ok($con, ['DBIx::QuickORM::Connection']);

my $alice = $con->one(users => {email => 'alice@example.test'});
is($alice->field('name'), 'Alice', 'quick introspects the live table and fetches a Row');

# Acceptance contract: DBIx::QuickORM::Manual::QuickStart / INSERT ROWS and WORKING WITH ROWS
my $bob = $con->insert(users => {name => 'Bob', email => 'bob@example.test'});
ok($bob->field('id'), 'insert returns the generated primary key');

$bob->field(name => 'Robert');
ok($bob->has_pending, 'field assignment stages a pending value');
$bob->discard;
is($bob->field('name'), 'Bob', 'discard restores the stored value');

$bob->field(name => 'Robert');
$bob->save;
is($con->by_id(users => $bob->field('id'))->field('name'), 'Robert', 'save persists pending values');

# Acceptance contract: DBIx::QuickORM::Manual::QuickStart / RUN A TRANSACTION
my $txn = $con->txn(sub {
    $con->insert(users => {name => 'Carol', email => 'carol@example.test'});
});
ok($txn->committed, 'a normally returning transaction callback commits');
is($con->count('users'), 3, 'the committed row is visible');

done_testing;
