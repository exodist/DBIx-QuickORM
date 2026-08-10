# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;

# SQLite writes a view only through an INSTEAD OF trigger and reports no
# primary key for one, so a view the user does not declare a key for is the
# ordinary shape of a trigger-handled keyless source. Such a write cannot be
# completed with a refresh, but it can still be performed.

my $dir   = tempdir(CLEANUP => 1);
my $db_id = 0;

sub fresh_connection {
    my $file = "$dir/keyless_trigger_" . ++$db_id . '.sqlite';
    my $dsn  = "dbi:SQLite:dbname=$file";
    my $dbh  = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE base (id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
    $dbh->do('CREATE VIEW keyless_view AS SELECT id, name FROM base');
    $dbh->do(q{
        CREATE TRIGGER keyless_view_insert INSTEAD OF INSERT ON keyless_view
        BEGIN INSERT INTO base (name) VALUES (upper(NEW.name)); END
    });
    $dbh->disconnect;

    return (
        DBIx::QuickORM->quick(credentials => {dsn => $dsn, attrs => {PrintError => 0}}),
        sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) },
    );
}

subtest keyless_trigger_insert_completes_detached => sub {
    my ($con, $raw) = fresh_connection();

    my $row = $con->handle('keyless_view')->insert({name => 'bob'});
    ok($row,             'the insert returned a row');
    ok(!$row->is_stored, 'a primary-key-free result is detached');

    my $dbh = $raw->();
    my $got = $dbh->selectall_arrayref('SELECT name FROM base', {Slice => {}});
    is($got, [{name => 'BOB'}], 'the trigger stored the row the write sent');
    $dbh->disconnect;
};

subtest explicit_refresh_through_a_keyless_source_is_rejected => sub {
    my ($con, $raw) = fresh_connection();

    like(
        dies { $con->handle('keyless_view')->insert_and_refresh({name => 'bob'}) },
        qr/Cannot refresh a row without a primary key/,
        'an explicitly requested refresh still reports the missing key',
    );

    my $dbh = $raw->();
    my ($count) = $dbh->selectrow_array('SELECT count(*) FROM base');
    is($count, 0, 'the rejected refresh wrote nothing');
    $dbh->disconnect;
};

done_testing;
