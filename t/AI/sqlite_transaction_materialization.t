use Test2::V0;
use DBI;
use File::Temp qw/tempdir/;

# DBD::SQLite's begin_work does not issue BEGIN; it flips DBI's flags and defers
# the statement until the next ordinary query, and a SAVEPOINT does not flush
# that deferral. A savepoint issued as a transaction's first database statement
# therefore used to own the engine transaction: releasing the outermost savepoint
# committed durably and the transaction's own rollback silently did nothing,
# while the ORM reported a clean rollback.
#
# Every assertion below reads the database through an independent connection,
# because the ORM's in-memory view was already correct in all of these shapes --
# only the database diverged. Each rollback shape fails identically against the
# library this branch is based on, so the shapes are not branch regressions.

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;

my $dir     = tempdir(CLEANUP => 1);
my $next_db = 0;

sub fixture {
    my $dsn = "dbi:SQLite:dbname=$dir/materialize-" . ++$next_db . '.sqlite';
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, v TEXT)');
    $dbh->do(q{INSERT INTO items (id, v) VALUES (1, 'a'), (2, 'b')});
    $dbh->disconnect;

    my $con = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
    return ($con, $con->handle('items'), $dsn);
}

sub disk_rows {
    my ($dsn) = @_;
    my $dbh   = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    my $rows  = $dbh->selectall_arrayref('SELECT id, v FROM items ORDER BY id');
    $dbh->disconnect;
    return join(';', map { "$_->[0]=$_->[1]" } @$rows);
}

# A child row for a missing parent is accepted by every statement in the
# transaction and rejected by the COMMIT, which is a boundary failure the engine
# decides on its own, with no contention or timing.
sub fk_fixture {
    my ($raise) = @_;

    my $dsn = "dbi:SQLite:dbname=$dir/deferred-fk-" . ++$next_db . '.sqlite';
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE parents (id INTEGER PRIMARY KEY)');
    $dbh->do('CREATE TABLE kids (id INTEGER PRIMARY KEY, parent_id INTEGER REFERENCES parents(id) DEFERRABLE INITIALLY DEFERRED)');
    $dbh->do('INSERT INTO parents (id) VALUES (1)');
    $dbh->disconnect;

    my $con = DBIx::QuickORM->quick(
        credentials => {dsn => $dsn, attrs => {RaiseError => $raise, PrintError => 0}},
        on_connect  => sub { $_[0]->do('PRAGMA foreign_keys = ON') },
    );

    return ($con, $con->handle('kids'), $dsn);
}

sub disk_kids {
    my ($dsn) = @_;
    my $dbh   = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    my $rows  = $dbh->selectall_arrayref('SELECT id, parent_id FROM kids ORDER BY id');
    $dbh->disconnect;
    return join(';', map { "$_->[0]=" . ($_->[1] // '') } @$rows);
}

{

    package Local::Materialize::DBH;

    # A driver that reports a rejected statement the way DBI does with RaiseError
    # disabled: nothing raised, nothing returned, its own error state set.
    sub new { bless {Active => 1, @_[1 .. $#_]}, $_[0] }

    sub do     { return undef }
    sub errstr { $_[0]->{errstr} }
}

subtest a_nested_transaction_as_the_first_statement_rolls_back => sub {
    my ($con, $items, $dsn) = fixture();

    $con->txn(sub {
        my $txn = shift;
        $con->txn(sub { $items->insert({id => 5, v => 'five'}) });
        $txn->rollback;
    });

    is(disk_rows($dsn),  '1=a;2=b', 'the savepoint write is gone from the database');
    is($items->by_id(5), undef,     'and the ORM cannot find it either');

    my ($con2, $items2, $dsn2) = fixture();
    like(
        dies {
            $con2->txn(sub {
                $con2->txn(sub { $items2->insert({id => 5, v => 'five'}) });
                die "abort\n";
            });
        },
        qr/abort/,
        'an aborted outer body reports its own failure',
    );
    is(disk_rows($dsn2), '1=a;2=b', 'an aborted outer body discards the savepoint write too');
};

subtest an_internal_bulk_write_savepoint_rolls_back => sub {
    my ($con, $items, $dsn) = fixture();

    like(
        dies {
            $con->txn(sub {
                $con->handle('items')->where({id => 1})->update({v => 'bulk'});
                die "abort\n";
            });
        },
        qr/abort/,
        'the aborted transaction reports its failure',
    );

    is(disk_rows($dsn), '1=a;2=b', 'the ORM-internal savepoint around a cache-maintaining bulk update rolls back');
};

subtest work_after_a_released_savepoint_is_not_partially_committed => sub {
    my ($con, $items, $dsn) = fixture();

    $con->txn(sub {
        my $txn = shift;
        $con->txn(sub { $items->insert({id => 5, v => 'five'}) });
        $items->insert({id => 6, v => 'six'});
        $txn->rollback;
    });

    is(disk_rows($dsn), '1=a;2=b', 'neither the savepoint write nor the write after its release survives');
};

subtest a_cascade_of_savepoints_leaves_nothing_behind => sub {
    my ($con, $items, $dsn) = fixture();

    like(
        dies {
            $con->txn(sub {
                $con->txn(sub { $con->handle('items')->where({id => 1})->update({v => 'one'}) });
                $con->handle('items')->where({id => 2})->update({v => 'two'});
                die "abort\n";
            });
        },
        qr/abort/,
        'the aborted transaction reports its failure',
    );

    is(disk_rows($dsn), '1=a;2=b', 'a root whose every statement sits in a savepoint still rolls back');
};

subtest commits_still_commit => sub {
    my ($con, $items, $dsn) = fixture();
    $con->txn(sub {
        $con->txn(sub { $items->insert({id => 5, v => 'five'}) });
    });
    is(disk_rows($dsn), '1=a;2=b;5=five', 'a nested write commits with its root');

    my ($con2, $items2, $dsn2) = fixture();
    $con2->txn(sub {
        $con2->txn(sub {
            my $inner = shift;
            $items2->insert({id => 5, v => 'five'});
            $inner->rollback;
        });
        $items2->insert({id => 6, v => 'six'});
    });
    is(disk_rows($dsn2), '1=a;2=b;6=six', 'a rolled-back savepoint drops only its own work');

    my ($con3, $items3, $dsn3) = fixture();
    $con3->txn(sub { $con3->handle('items')->where({id => 1})->update({v => 'bulk'}) });
    is(disk_rows($dsn3), '1=bulk;2=b', 'a bulk update commits with its root');

    my ($con4, $items4, $dsn4) = fixture();
    $con4->txn(sub {
        my $txn = shift;
        $items4->insert({id => 5, v => 'five'});
        $txn->rollback;
    });
    is(disk_rows($dsn4), '1=a;2=b', 'a flat transaction still rolls back');
};

subtest the_engine_transaction_outlives_its_savepoints => sub {
    my ($con, $items) = fixture();
    my $dialect = $con->dialect;

    ok(!$dialect->in_txn,                'no transaction is reported outside txn()');
    ok($con->dbh->sqlite_get_autocommit, 'and the engine agrees');

    $con->txn(sub {
        ok($dialect->in_txn,                  'the managed root reports a transaction');
        ok(!$con->dbh->sqlite_get_autocommit, 'the engine transaction exists before any statement runs');

        $con->txn(sub { });
        ok(!$con->dbh->sqlite_get_autocommit, 'releasing a savepoint does not commit the transaction');
        ok($dialect->in_txn,                  'and the root is still in a transaction');
    });

    ok(!$dialect->in_txn,                'the transaction is over after txn() returns');
    ok($con->dbh->sqlite_get_autocommit, 'and the engine agrees again');
};

subtest a_failed_transaction_start_leaves_the_connection_usable => sub {
    # BEGIN IMMEDIATE takes the write lock at transaction start, so an
    # independent writer holding it makes start_txn fail. The driver flips DBI's
    # AutoCommit/BegunWork flags even for a BEGIN that failed, which reads back
    # exactly like an external transaction, so the failure path has to restore
    # them or every later operation reports a transaction nobody started.
    my $dsn = "dbi:SQLite:dbname=$dir/busy-" . ++$next_db . '.sqlite';
    my $set = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $set->do('CREATE TABLE items (id INTEGER PRIMARY KEY, v TEXT)');
    $set->do(q{INSERT INTO items (id, v) VALUES (1, 'a')});
    $set->disconnect;

    # The driver only honors its busy timeout when it is set through its own
    # method, so a connect hook sets it instead of waiting the 30s default.
    my $con = DBIx::QuickORM->quick(
        credentials => {dsn => $dsn, attrs => {PrintError => 0}},
        on_connect  => sub { $_[0]->sqlite_busy_timeout(100) },
    );
    my $items = $con->handle('items');

    my $holder = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $holder->do('BEGIN IMMEDIATE TRANSACTION');
    $holder->do(q{INSERT INTO items (id, v) VALUES (9, 'held')});

    my $error;
    my $warnings = warns {
        $error = dies {
            $con->txn(sub { $items->insert({id => 2, v => 'b'}) })
        };
    };

    like($error, qr/database is locked/, 'the contended transaction start reports the database lock');
    is($error->category, 'lock_timeout', 'and it is classified as a transient lock timeout');
    is($warnings,        0,              'restoring the driver flags warns about nothing');

    ok(!$con->dialect->in_txn,  'no transaction is reported after the failed start');
    ok($con->dbh->{AutoCommit}, 'the driver is back in autocommit');
    ok(!$con->dbh->{BegunWork}, 'and no longer claims begun work');
    is($items->by_id(1)->field('v'), 'a', 'a read still works while the lock is held');

    $holder->do('ROLLBACK');
    $holder->disconnect;

    ok(
        lives {
            $con->txn(sub { $items->insert({id => 2, v => 'b'}) })
        },
        'a plain caller retry succeeds once the lock clears, with no reconnect'
    );
    is(disk_rows($dsn), '1=a;2=b', 'and the retried write is committed');
};

subtest a_failed_transaction_start_is_detected_without_RaiseError => sub {
    # With RaiseError disabled the driver reports the rejected BEGIN only by
    # returning nothing, while poisoning the same flags, so a failure detected
    # by catching an exception alone would claim a transaction that never began
    # and every later operation would report an unmanaged transaction instead.
    my $dsn = "dbi:SQLite:dbname=$dir/busy-" . ++$next_db . '.sqlite';
    my $set = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $set->do('CREATE TABLE items (id INTEGER PRIMARY KEY, v TEXT)');
    $set->do(q{INSERT INTO items (id, v) VALUES (1, 'a')});
    $set->disconnect;

    my $con = DBIx::QuickORM->quick(
        credentials => {dsn => $dsn, attrs => {RaiseError => 0, PrintError => 0}},
        on_connect  => sub { $_[0]->sqlite_busy_timeout(100) },
    );
    my $items = $con->handle('items');

    my $holder = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $holder->do('BEGIN IMMEDIATE TRANSACTION');
    $holder->do(q{INSERT INTO items (id, v) VALUES (9, 'held')});

    my $error;
    my $warnings = warns {
        $error = dies {
            $con->txn(sub { $items->insert({id => 2, v => 'b'}) })
        };
    };

    like($error, qr/database is locked/, 'a non-raising driver still reports the database lock');
    ok($con->connected, 'and the connection is not quarantined for an unknown outcome');
    is($error->category, 'lock_timeout', 'the failure is still classified as a transient lock timeout');
    is($warnings,        0,              'restoring the driver flags warns about nothing');

    ok(!$con->dialect->in_txn,  'no transaction is reported after the failed start');
    ok($con->dbh->{AutoCommit}, 'the driver is back in autocommit');
    ok(!$con->dbh->{BegunWork}, 'and no longer claims begun work');
    is($items->by_id(1)->field('v'), 'a', 'a read still works while the lock is held');

    $holder->do('ROLLBACK');
    $holder->disconnect;

    ok(
        lives {
            $con->txn(sub { $items->insert({id => 2, v => 'b'}) })
        },
        'a plain caller retry succeeds once the lock clears, with no reconnect'
    );
    is(disk_rows($dsn), '1=a;2=b', 'and the retried write is committed');
};

subtest a_rejected_commit_is_detected_in_either_driver_mode => sub {
    # A deferred foreign key makes the engine reject the COMMIT itself, with no
    # contention or timing involved. With RaiseError disabled the driver reports
    # that rejection only by returning nothing, so a boundary deciding success by
    # catching an exception alone reports a confirmed commit for work the database
    # threw away: Row state is published for it and the engine keeps the
    # transaction open until the handle is released.
    for my $raise (0, 1) {
        my $label = "RaiseError => $raise";
        my ($con, $kids, $dsn) = fk_fixture($raise);

        my ($txn, $row, $error);
        my $warnings = warns {
            $error = dies {
                $con->txn(sub { $txn = shift; $row = $kids->insert({id => 1, parent_id => 99}) })
            };
        };

        like($error, qr/FOREIGN KEY constraint failed/, "$label: the rejected commit is reported to the caller");
        ok(!$txn->committed,  "$label: the transaction is not reported committed");
        ok($txn->rolled_back, "$label: a successful recovery rollback confirms a rollback instead");
        is(scalar @{$txn->errors // []}, 1, "$label: the boundary failure is recorded once");
        is($warnings,                    0, "$label: and nothing warns");
        isa_ok($error, ['DBIx::QuickORM::Exception::DB'], "$label: the failure is a classified database exception");
        is($error->category, 'foreign_key_violation', "$label: classified from the engine's own message");

        like(
            dies { $row->field('parent_id') },
            qr/no state in the current connection epoch/,
            "$label: Row state is not published for the discarded write",
        );
        is($kids->by_id(1), undef, "$label: and the ORM does not report the row as stored");

        ok(!$con->dialect->in_txn, "$label: no transaction is left open");
        ok(
            lives {
                $con->txn(sub { $kids->insert({id => 2, parent_id => 1}) })
            },
            "$label: the connection still runs a later transaction with no reconnect"
        );
        is(disk_kids($dsn), '2=1', "$label: only the accepted write is on disk");
    }
};

subtest a_rejected_boundary_statement_reports_the_drivers_error => sub {
    # commit_txn and rollback_txn have to answer to a driver that reports a
    # rejection only through its own error state. A ROLLBACK the engine refuses
    # cannot be produced on demand, so the statement's failure is driven directly.
    my ($con) = fixture();
    my $dialect = $con->dialect;

    for my $method (qw/commit_txn rollback_txn/) {
        my $reported = Local::Materialize::DBH->new(errstr => 'database is locked');
        like(
            dies { $dialect->$method(dbh => $reported) },
            qr/database is locked/,
            "$method fails with the error the driver only recorded in its error state",
        );

        my $silent = Local::Materialize::DBH->new();
        like(
            dies { $dialect->$method(dbh => $silent) },
            qr/neither success nor an error/,
            "$method still fails when the driver describes nothing",
        );

        my $blank = Local::Materialize::DBH->new(errstr => '');
        like(
            dies { $dialect->$method(dbh => $blank) },
            qr/neither success nor an error/,
            "$method describes the rejection when the driver's error state is an empty string",
        );

        my $falsey = Local::Materialize::DBH->new(errstr => '0');
        like(
            dies { $dialect->$method(dbh => $falsey) },
            qr/\A0 at /,
            "$method reports a falsey message the driver really recorded",
        );
    }

    ok(!$dialect->in_txn, 'a rejected statement on another handle leaves this handle out of a transaction');
    ok(
        lives {
            $con->txn(sub { })
        },
        'and the connection still runs its own transactions'
    );
};

subtest an_external_transaction_is_still_detected => sub {
    my ($con) = fixture();

    $con->dbh->begin_work;
    ok($con->dialect->in_txn, 'a deferred external begin_work is reported as a transaction');
    like(
        dies {
            $con->txn(sub { })
        },
        qr/external transaction|not controlled/,
        'a managed root refuses to join an unmanaged transaction',
    );
    $con->dbh->rollback;

    $con->dbh->do('BEGIN');
    ok($con->dialect->in_txn, 'a raw BEGIN is reported as a transaction');
    $con->dbh->do('ROLLBACK');
    ok(!$con->dialect->in_txn, 'and is no longer reported once it ends');
};

done_testing;
