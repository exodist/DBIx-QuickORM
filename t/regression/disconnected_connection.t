# Test origin: AI
use Test2::V0;
use DBI;
use File::Temp qw/tempdir/;

# A Connection that has been explicitly disconnected must report that clearly
# for every operation that needs a database handle, rather than failing deep in
# the driver (or producing an unknown-outcome transaction aggregate). An
# explicit reconnect must still restore normal use.

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;

my $dir  = tempdir(CLEANUP => 1);
my $file = "$dir/disconnected.sqlite";
my $dsn  = "dbi:SQLite:dbname=$file";

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE users (user_id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
    $dbh->disconnect;
}

my $con = DBIx::QuickORM->quick(credentials => {dsn => $dsn});

$con->disconnect;
ok(!$con->connected, "connection reports itself disconnected");

like(
    dies { $con->dbh_call(quote => 'x') },
    qr/Connection is not connected/,
    "dbh_call reports the disconnected connection"
);

my $start_txn = sub {
    $con->txn(sub { 1 });
};

my @warnings;
my $txn_error;
{
    local $SIG{__WARN__} = sub { push @warnings => $_[0] };
    $txn_error = dies { $start_txn->() };
}

like($txn_error, qr/not connected/, "txn reports the disconnected connection");
unlike($txn_error, qr/outcome is unknown/, "txn does not report an unknown outcome for simple misuse");
is(\@warnings, [], "txn emitted no driver warnings");

ok(lives { $con->reconnect }, "reconnect succeeds after an explicit disconnect") or diag($@);
ok($con->connected,           "connection is live again");

ok(lives { $start_txn->() }, "transactions work again after reconnect") or diag($@);
is($con->dbh_call(quote => 'x'), "'x'", "dbh_call works again after reconnect");

done_testing;
