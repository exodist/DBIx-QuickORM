# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/untrusted-returning.sqlite";

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE audit_log (id INTEGER PRIMARY KEY AUTOINCREMENT, msg TEXT)');
    $dbh->do('CREATE TABLE doomed (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT)');
    $dbh->do('CREATE TABLE kept (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT, tag TEXT)');
    $dbh->do(<<'    SQL');
        CREATE TRIGGER doomed_delete AFTER INSERT ON doomed
        BEGIN
            INSERT INTO audit_log (msg) VALUES ('inserted');
            DELETE FROM doomed WHERE id = NEW.id;
        END
    SQL
    $dbh->do(<<'    SQL');
        CREATE TRIGGER kept_tag AFTER INSERT ON kept
        BEGIN
            UPDATE kept SET tag = 'DB:' || NEW.name WHERE id = NEW.id;
        END
    SQL
    $dbh->disconnect;
}

my $con = DBIx::QuickORM->quick(credentials => {dsn => $dsn});

subtest synchronous_refresh_is_atomic => sub {
    like(
        dies { $con->handle('doomed')->insert_and_refresh({name => 'gone'}) },
        qr/Cannot refresh: this row no longer exists/i,
        'refresh failure propagates',
    );

    is($con->handle('doomed')->count,    0, 'the trigger-deleted row is absent');
    is($con->handle('audit_log')->count, 0, 'the failed refresh rolls back the trigger side effect');
};

subtest forked_refreshes_at_materialization => sub {
    my $row    = $con->handle('kept')->forked->insert_and_refresh({name => 'deferred'});
    my $stored = $row->stored_data;

    is($stored->{name}, 'deferred',    'forked materialization refreshed the submitted field');
    is($stored->{tag},  'DB:deferred', 'forked materialization refreshed the trigger-computed field');
};

done_testing;
