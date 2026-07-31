# Test origin: AI
use Test2::V0 '!meta', '!pass';
use lib 't/lib';
use DBIx::QuickORM::Test::SQLite;

use DBIx::QuickORM;

my $dsn = make_sqlite_db(
    transactions => sub {
        my ($dbh) = @_;
        $dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
    }
);

my $con = DBIx::QuickORM->quick(credentials => {dsn => $dsn});

# Acceptance contract: DBIx::QuickORM::Manual::Transactions / BASIC TRANSACTIONS and THE TRANSACTION OBJECT
my @events;
my $committed = $con->txn(
    action        => sub { $con->insert(items => {id => 1, name => 'outer'}) },
    on_success    => sub { push @events => 'success' },
    on_completion => sub { push @events => 'completion' },
);

is($committed->state,  'committed',              'normal callback completion commits');
is($committed->result, 1,                        'committed transaction has a true result');
is(\@events,           [qw{success completion}], 'local callbacks run in documented FIFO outcome order');

# Acceptance contract: DBIx::QuickORM::Manual::Transactions / NESTED TRANSACTIONS
$con->txn(sub {
    $con->insert(items => {id => 2, name => 'kept'});
    my $inner = $con->txn(sub {
        my $txn = shift;
        $con->insert(items => {id => 3, name => 'discarded'});
        $txn->rollback('not wanted');
    });
    ok($inner->is_savepoint, 'a nested SQLite transaction uses a savepoint');
});

is([map { $_->field('name') } $con->handle('items')->order_by('id')->all], [qw{outer kept}], 'savepoint rollback discards only child work');

# Acceptance contract: DBIx::QuickORM::Manual::Transactions / LONG-LIVED TRANSACTIONS and INSPECTING THE CURRENT TRANSACTION
my $live = $con->txn;
ref_is($con->current_txn, $live, 'current_txn returns the active manual transaction');
ref_is($con->in_txn,      $live, 'in_txn returns the managed transaction object');
$live->rollback;
ok(!$con->in_txn, 'manual rollback closes the long-lived transaction');

done_testing;
