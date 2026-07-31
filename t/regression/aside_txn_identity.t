# Test origin: AI
use Test2::V0;
use DBI;
use File::Temp qw/tempdir/;
use lib 't/lib';

use constant HAVE_DBD_PG     => eval { require DBD::Pg;     1 };
use constant HAVE_DBD_SQLITE => eval { require DBD::SQLite; 1 };

# A base-scoped Row and an active transaction can hold the same database
# identity as two separate live cells: the base scope cannot see a
# transaction's provisional identity, so a base-born (aside/forked) result
# registers its own cell. Reading such a Row resolves through the current
# scope and must say so, naming both escapes.

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless HAVE_DBD_SQLITE;
}

require DBIx::QuickORM;

my $BASE_SCOPED = qr{This Row is base-scoped, outside the active transaction, which already holds a different live Row for this database identity; read the row inside the transaction, or collect aside and forked results after the transaction completes};

sub sqlite_connection {
    my $dir = tempdir(CLEANUP => 1);
    my $dsn = "dbi:SQLite:dbname=$dir/identity.sqlite";
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE example (id INTEGER PRIMARY KEY, name TEXT)');
    $dbh->do("INSERT INTO example (id, name) VALUES (1, 'a'), (2, 'b')");
    $dbh->disconnect;
    return DBIx::QuickORM->quick(credentials => {dsn => $dsn});
}

subtest base_scoped_row_names_the_situation => sub {
    my $con = sqlite_connection();

    my $base_row = $con->one(example => {id => 1});
    is($base_row->field('name'), 'a', "read the row outside any transaction");

    $con->txn(sub {
        $con->invalidate_rows(example => 1);
        my $txn_row = $con->one(example => {id => 1});
        ref_is_not($txn_row->row_identity, $base_row->row_identity, "the transaction holds a separate live identity");

        like(
            dies { $base_row->field('name') },
            $BASE_SCOPED,
            "reading the base-scoped Row names the situation and both escapes",
        );
    });
};

subtest unrelated_collisions_keep_the_general_message => sub {
    my $con = sqlite_connection();

    $con->txn(sub {
        my $root_row = $con->one(example => {id => 1});
        is($root_row->field('name'), 'a', "read the row in the root transaction");

        $con->txn(sub {
            $con->invalidate_rows(example => 1);
            my $savepoint_row = $con->one(example => {id => 1});
            ref_is_not($savepoint_row->row_identity, $root_row->row_identity, "the savepoint holds a separate live identity");

            like(
                dies { $root_row->field('name') },
                qr{This database identity now belongs to another live Row identity},
                "a collision with no base-scoped Row keeps the general diagnostic",
            );
        });
    });
};

subtest aside_collected_inside_a_transaction => sub {
    skip_all "DBD::Pg is required for the aside legs"
        unless HAVE_DBD_PG;

    require DBIx::QuickORM::Test;
    my $db         = DBIx::QuickORM::Test::psql() or skip_all "Could not provision a PostgreSQL database";
    my $db_cleanup = DBIx::QuickORM::Test::quiet_db_guard($db);

    {
        my $dbh = $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1);
        $dbh->do('CREATE TABLE example (id SERIAL PRIMARY KEY, name TEXT)');
        $dbh->do("INSERT INTO example (name) VALUES ('a'), ('b')");
        $dbh->disconnect;
    }

    my $con = DBIx::QuickORM->quick(
        connect => sub { $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1) },
    );

    $con->txn(sub {
        my $held = $con->one(example => {name => 'a'});
        is($held->field('name'), 'a', "the transaction holds the row");

        my $aside = $con->aside(example => (where => {name => 'a'}))->first;
        my $row   = DBIx::QuickORM::Test::wait_ready($aside);
        ok($row, "collected the base-scoped aside result inside the transaction");

        like(
            dies { $row->field('name') },
            $BASE_SCOPED,
            "the first read of the aside Row names the situation and both escapes",
        );

        my $other     = $con->aside(example => (where => {name => 'b'}))->first;
        my $other_row = DBIx::QuickORM::Test::wait_ready($other);
        is($other_row->field('name'), 'b', "an aside read of an untouched row still works inside the transaction");
    });

    my $after     = $con->aside(example => (where => {name => 'a'}))->first;
    my $after_row = DBIx::QuickORM::Test::wait_ready($after);
    is($after_row->field('name'), 'a', "collecting the same aside after the transaction completes works");
};

done_testing;
