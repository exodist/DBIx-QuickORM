# Test origin: AI
use strict;
use warnings;

use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;

my $dir     = tempdir(CLEANUP => 1);
my $fixture = 0;

sub fixture {
    my %params = @_;
    my $dsn    = "dbi:SQLite:dbname=$dir/engine-rollback-" . ++$fixture . '.sqlite';
    my $dbh    = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT)');
    $dbh->do(q{INSERT INTO items (id, name) VALUES (1, 'before')});
    $dbh->do(<<'    SQL');
        CREATE TRIGGER rollback_item_update
        BEFORE UPDATE ON items
        BEGIN
            SELECT RAISE(ROLLBACK, 'engine rollback sentinel');
        END
    SQL
    $dbh->disconnect;

    my $connection = DBIx::QuickORM->quick(
        credentials => {dsn => $dsn},
        no_volatile => ['items'],
        %params,
    );
    return ($connection, $connection->handle('items'));
}

# The same engine-completed rollback with no trigger anywhere: a plain column
# constraint reaches it, which is what makes the path ordinary.
sub conflict_fixture {
    my %params = @_;
    my $dsn    = "dbi:SQLite:dbname=$dir/engine-rollback-" . ++$fixture . '.sqlite';
    my $dbh    = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT UNIQUE ON CONFLICT ROLLBACK)');
    $dbh->do(q{INSERT INTO items (id, name) VALUES (1, 'before')});
    $dbh->disconnect;

    my $connection = DBIx::QuickORM->quick(
        credentials => {dsn => $dsn},
        no_volatile => ['items'],
        %params,
    );
    return ($connection, $connection->handle('items'));
}

# An in-memory database lives entirely in the session, so any replacement handle
# would silently discard every committed row.
sub memory_dbh {
    my $dbh = DBI->connect('dbi:SQLite:dbname=:memory:', '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT)');
    $dbh->do(q{INSERT INTO items (id, name) VALUES (1, 'before')});
    $dbh->do(<<'    SQL');
        CREATE TRIGGER rollback_item_update
        BEFORE UPDATE ON items
        BEGIN
            SELECT RAISE(ROLLBACK, 'engine rollback sentinel');
        END
    SQL
    return $dbh;
}

# Both engine-rollback shapes owe the caller the same thing: the session they
# built before the transaction, exactly as they left it.
sub session_survives_the_boundary {
    my ($build, $break) = @_;

    my @lifecycle;
    my ($connection, $items) = $build->(
        on_connect    => sub { push @lifecycle => "connect:$_[1]->{purpose}" },
        on_disconnect => sub { push @lifecycle => "disconnect:$_[1]->{purpose}" },
    );

    $connection->dbh->do('CREATE TEMP TABLE scratch (note TEXT)');
    $connection->dbh->do(q{INSERT INTO scratch (note) VALUES ('session state')});
    $connection->dbh->do('PRAGMA cache_size = 12345');

    my $before = $items->by_id(1);
    my $handle = $connection->dbh;
    my $epoch  = $connection->_base_row_scope->epoch;

    my ($txn, $engine_error, $error);
    my $warnings = warnings {
        $error = dies {
            $connection->txn(sub {
                $txn          = shift;
                $engine_error = dies { $break->($items) };
                die $engine_error;
            });
        };
    };

    ref_is($error, $engine_error, 'the engine-rollback error surfaces unchanged');
    ok($txn->rolled_back, 'the boundary resolves as a confirmed rollback');
    ok(!$txn->unknown,    'the boundary is never degraded to unknown');
    is(scalar(@$warnings), 1, 'the boundary records one alignment warning');
    ok($connection->connected, 'the Connection stays connected');
    ref_is($connection->dbh, $handle, 'the same physical handle continues');
    is(\@lifecycle, ['connect:primary'], 'nothing is disconnected and no replacement handle is established');

    my ($note) = $connection->dbh->selectrow_array('SELECT note FROM scratch');
    is($note, 'session state', 'the TEMP table built before the transaction is still queryable');

    my ($cache_size) = $connection->dbh->selectrow_array('PRAGMA cache_size');
    is($cache_size, 12345, 'the session pragma override survives the boundary');

    is($connection->_base_row_scope->epoch, $epoch, 'the Row epoch does not advance');

    my $value;
    my $row_error = dies { $value = $before->field('name') };
    ok(!$row_error, 'a Row fetched before the transaction is still usable');
    is($value, 'before', 'the pre-transaction Row reports the rolled-back value');

    is(
        $items->where({id => 1})->data_only->one->{name},
        'before',
        'a fresh query on the same connection reads the rolled-back value',
    );

    return;
}

subtest rollback_intent_accepts_the_engine_completed_boundary => sub {
    my ($connection, $items) = fixture();
    my ($txn, $trigger_error, $error);
    my $warnings = warnings {
        $error = dies {
            $connection->txn(sub {
                $txn           = shift;
                $trigger_error = dies { $items->by_id(1)->update({name => 'after'}) };
                die $trigger_error;
            });
        };
    };

    ref_is($error, $trigger_error, 'the original trigger error surfaces without an alignment aggregate');
    like($error, qr/engine rollback sentinel/, "the error retains the trigger's message");
    ok($txn->rolled_back, 'the transaction reports a confirmed rollback');
    is(scalar(@$warnings), 1, 'the engine-completed boundary records one alignment warning');
    like($warnings->[0], qr/ended before QuickORM resolved its rollback boundary/, 'the warning describes the alignment loss');
    ok($connection->connected,                  'the connection is not quarantined');
    ok($connection->dbh->{AutoCommit},          'the driver returns to AutoCommit after the engine-completed rollback');
    ok(!$connection->dbh->{BegunWork},          'the driver no longer claims a begun transaction');
    ok($connection->dbh->sqlite_get_autocommit, 'the driver and engine both report autocommit');

    my $name;
    my $query_error = dies {
        $name = $items->where({id => 1})->data_only->one->{name};
    };
    ok(!$query_error, 'a subsequent Handle query works on the same connection');
    is($name, 'before', 'the engine discarded the attempted update');

    my ($later_txn, $later_name);
    my $later_error = dies {
        $connection->txn(sub {
            $later_txn  = shift;
            $later_name = $items->where({id => 1})->data_only->one->{name};
        });
    };
    ok(!$later_error,         'a later managed transaction works on the same connection');
    ok($later_txn->committed, 'the later managed transaction commits');
    is($later_name, 'before', 'the later transaction reads the rolled-back value');
};

subtest commit_intent_still_quarantines_a_swallowed_engine_rollback => sub {
    my ($connection, $items) = fixture();
    my ($txn, $trigger_error);
    my $error = dies {
        $connection->txn(sub {
            $txn           = shift;
            $trigger_error = dies { $items->by_id(1)->update({name => 'after'}) };
            return;
        });
    };

    like($trigger_error, qr/engine rollback sentinel/,     'the body observes the trigger error before swallowing it');
    like($error,         qr/ended outside DBIx::QuickORM/, 'commit intent reports the lost database boundary');
    ok($txn->unknown,           'the attempted commit retains an unknown outcome');
    ok(!$connection->connected, 'the commit-intent mismatch still quarantines the connection');
};

subtest a_quarantined_boundary_never_establishes_a_replacement_handle => sub {
    my @lifecycle;
    my ($connection, $items) = fixture(
        on_connect    => sub { push @lifecycle => "connect:$_[1]->{purpose}" },
        on_disconnect => sub { push @lifecycle => "disconnect:$_[1]->{purpose}" },
    );

    my ($txn, $trigger_error, $error);
    $error = dies {
        $connection->txn(sub {
            $txn           = shift;
            $trigger_error = dies { $items->by_id(1)->update({name => 'after'}) };
            return;
        });
    };

    like($trigger_error, qr/engine rollback sentinel/,     'the body observes the trigger error before swallowing it');
    like($error,         qr/ended outside DBIx::QuickORM/, 'commit intent reports the lost database boundary');
    ok($txn->unknown,           'the attempted commit retains an unknown outcome');
    ok(!$connection->connected, 'the commit-intent mismatch quarantines the connection');
    is(
        \@lifecycle,
        ['connect:primary', 'disconnect:primary'],
        'a quarantined boundary runs one connect lifecycle, with no hooks for a replacement handle',
    );
};

subtest reconciliation_failure_makes_the_outcome_unknown => sub {
    my ($connection, $items) = fixture();
    my ($txn, $trigger_error, $error);
    {
        no warnings qw/redefine once/;
        local *DBIx::QuickORM::Dialect::SQLite::reconcile_ended_txn = sub {
            die "transaction reconciliation sentinel\n";
        };
        $error = dies {
            $connection->txn(sub {
                $txn           = shift;
                $trigger_error = dies { $items->by_id(1)->update({name => 'after'}) };
                die $trigger_error;
            });
        };
    }

    isa_ok($error, ['DBIx::QuickORM::Exception::Aggregate']);
    ref_is($error->errors->[0], $trigger_error, 'the original trigger error remains first');
    like($error, qr/transaction reconciliation sentinel/, 'the reconciliation error is preserved');
    is($error->operation, 'reconcile_transaction_state', 'reconciliation failure is the primary operation');
    ok($txn->unknown,           'failed reconciliation makes the transaction outcome unknown');
    ok(!$connection->connected, 'failed reconciliation quarantines the connection');
};

# A root that is about to be quarantined must not hand its callbacks a working
# Connection: the handle the quarantine is about to drop still carries the
# unreconciled transaction, so anything written through it would be discarded
# after the callback was told it succeeded.
subtest a_quarantined_boundary_keeps_callbacks_off_the_unsafe_handle => sub {
    my @lifecycle;
    my ($connection, $items) = fixture(
        on_connect    => sub { push @lifecycle => "connect:$_[1]->{purpose}" },
        on_disconnect => sub { push @lifecycle => "disconnect:$_[1]->{purpose}" },
    );
    my $dsn = $connection->orm->db->dsn;

    my ($txn, $trigger_error, $callback_ok, $callback_error, $error);
    {
        no warnings qw/redefine once/;
        local *DBIx::QuickORM::Dialect::SQLite::reconcile_ended_txn = sub {
            die "transaction reconciliation sentinel\n";
        };
        $error = dies {
            $connection->txn(sub {
                $txn = shift;
                $txn->on_completion(sub {
                    $callback_error = dies {
                        $connection->dbh_call('do', q{INSERT INTO items (id, name) VALUES (2, 'callback write')});
                    };
                    $callback_ok = $callback_error ? 0 : 1;
                });
                $trigger_error = dies { $items->by_id(1)->update({name => 'after'}) };
                die $trigger_error;
            });
        };
    }

    like($error, qr/transaction reconciliation sentinel/, 'the reconciliation failure reaches the caller');
    ok($txn->unknown,           'failed reconciliation leaves the root outcome unknown');
    ok(!$connection->connected, 'the unreconciled handle is quarantined');
    is(
        \@lifecycle,
        ['connect:primary', 'disconnect:primary'],
        'the quarantine is still the only handle transition the boundary makes',
    );

    my $check = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    my ($persisted) = $check->selectrow_array('SELECT name FROM items WHERE id = 2');
    $check->disconnect;

    ok(!$callback_ok, 'the completion callback cannot do ordinary work on the doomed handle');
    like(
        $callback_error,
        qr/unavailable until the engine-completed rollback boundary finishes/,
        'the freeze stays in force until the quarantine has released the handle',
    );
    ok(
        !$callback_ok || defined($persisted),
        'no callback is told its database work succeeded when the quarantine discarded it',
    );
};

subtest raw_commit_cannot_be_reported_as_a_rollback => sub {
    my ($connection, $items) = fixture();
    my $dsn = $connection->orm->db->dsn;
    my ($txn, $error);
    $error = dies {
        $connection->txn(sub {
            $txn = shift;
            $items->insert({id => 2, name => 'committed outside QuickORM'});
            $connection->dbh->do('COMMIT');
            die "body after raw commit\n";
        });
    };

    isa_ok($error, ['DBIx::QuickORM::Exception::Aggregate']);
    like($error, qr/body after raw commit/,        'the body error remains in the aggregate');
    like($error, qr/ended outside DBIx::QuickORM/, 'the unobserved boundary is reported as an alignment loss');
    ok($txn->unknown,           'the transaction does not claim the durable row was rolled back');
    ok(!$txn->rolled_back,      'the transaction has no false confirmed-rollback state');
    ok(!$connection->connected, 'the uncertain connection is quarantined');

    my $check = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    is(
        $check->selectrow_array('SELECT name FROM items WHERE id = 2'),
        'committed outside QuickORM',
        'the raw commit really made the row durable',
    );
    $check->disconnect;
};

subtest a_trigger_rollback_leaves_the_whole_session_intact => sub {
    session_survives_the_boundary(\&fixture, sub { $_[0]->by_id(1)->update({name => 'after'}) });
};

subtest a_conflict_rollback_leaves_the_whole_session_intact => sub {
    session_survives_the_boundary(\&conflict_fixture, sub { $_[0]->insert({id => 2, name => 'before'}) });
};

subtest an_in_memory_database_keeps_its_committed_rows => sub {
    my $connects   = 0;
    my $connection = DBIx::QuickORM->quick(
        connect     => sub { $connects++; return memory_dbh() },
        no_volatile => ['items'],
    );
    my $items = $connection->handle('items');
    $items->insert({id => 99, name => 'durable-before-txn'});
    my $connects_before = $connects;

    my ($txn, $engine_error, $error);
    my $warnings = warnings {
        $error = dies {
            $connection->txn(sub {
                $txn          = shift;
                $engine_error = dies { $items->by_id(1)->update({name => 'after'}) };
                die $engine_error;
            });
        };
    };

    ref_is($error, $engine_error, 'the engine-rollback error surfaces unchanged');
    ok($txn->rolled_back, 'the boundary resolves as a confirmed rollback');
    is(scalar(@$warnings), 1,                'the boundary records one alignment warning');
    is($connects,          $connects_before, 'the connect callback is never called again');
    ok($connection->connected, 'the in-memory Connection is still usable');
    is(
        [map { "$_->{id}=$_->{name}" } $items->order_by('id')->data_only->all],
        ['1=before', '99=durable-before-txn'],
        'every row committed before the transaction is still in the in-memory database',
    );
};

subtest a_retained_raw_handle_is_outside_the_frozen_contract => sub {
    my ($connection, $items) = fixture();
    my $dsn      = $connection->orm->db->dsn;
    my $retained = $connection->dbh;
    my $epoch    = $connection->_base_row_scope->epoch;
    my ($txn, $trigger_error, $frozen_error, $raw_error, $error);
    my $warnings = warnings {
        $error = dies {
            $connection->txn(sub {
                $txn           = shift;
                $trigger_error = dies { $items->by_id(1)->update({name => 'after'}) };
                $frozen_error  = dies { $items->where({id => 1})->data_only->one };
                $raw_error     = dies {
                    $retained->do('BEGIN');
                    $retained->do(q{INSERT INTO items (id, name) VALUES (2, 'durable')});
                    $retained->do('COMMIT');
                };
                die $trigger_error;
            });
        };
    };

    ref_is($error, $trigger_error, 'the original engine-rollback error still surfaces');
    like(
        $frozen_error,
        qr/unavailable until the engine-completed rollback boundary finishes/,
        'the freeze blocks every ORM path until the boundary finishes',
    );
    is(scalar(@$warnings), 1, 'the confirmed engine rollback records one alignment warning');
    ok($txn->rolled_back, 'the transaction retains a confirmed rollback');
    ok(!$txn->unknown,    'the frozen window does not make the outcome unknown');

    # The freeze guards QuickORM's own paths. A raw DBI handle the caller
    # retained stays theirs to drive, so it keeps working, and anything it
    # commits inside the frozen window is outside the transaction contract.
    ok(!$raw_error, 'a retained raw handle keeps working through the frozen window');
    ref_is($connection->dbh, $retained, 'the physical handle is never invalidated or replaced');
    ok($connection->connected, 'the Connection continues on the same handle');
    is($connection->_base_row_scope->epoch, $epoch, 'nothing was replaced, so the Row epoch does not advance');

    my $check = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    is(
        scalar($check->selectrow_array('SELECT name FROM items WHERE id = 2')),
        'durable',
        'raw work committed during the frozen window is durable, outside anything QuickORM reports',
    );
    $check->disconnect;

    my $fresh = $connection->handle('items')->where({id => 1})->data_only->one;
    is($fresh->{name}, 'before', 'the connection observes the rolled-back value once the boundary finishes');
};

subtest manual_root_can_finish_an_observed_rollback => sub {
    my ($connection, $items) = fixture();
    my $txn           = $connection->txn;
    my $trigger_error = dies { $items->by_id(1)->update({name => 'after'}) };
    my $resolve_error;
    my $warnings = warnings {
        $resolve_error = dies { $txn->rollback('accept the engine rollback') };
    };

    like($trigger_error, qr/engine rollback sentinel/, 'the manual transaction observes the trigger failure');
    ok(!$resolve_error,        'manual rollback can finish while ordinary Connection use remains frozen');
    ok($txn->rolled_back,      'the manual root reports the confirmed rollback');
    ok($connection->connected, 'manual root teardown leaves the connection usable');
    is(scalar(@$warnings), 1, 'manual rollback records one alignment warning');
    is(
        $items->where({id => 1})->data_only->one->{name},
        'before',
        'the unfrozen connection sees the rolled-back value',
    );
};

subtest action_local_rollback_can_finish_an_observed_rollback => sub {
    my ($connection, $items) = fixture();
    my ($txn, $trigger_error);
    my $error;
    my $warnings = warnings {
        $error = dies {
            $connection->txn(sub {
                $txn           = shift;
                $trigger_error = dies { $items->by_id(1)->update({name => 'after'}) };
                $txn->rollback('accept the engine rollback');
                die "explicit rollback unexpectedly returned to the action\n";
            });
        };
    };

    like($trigger_error, qr/engine rollback sentinel/, 'the action observes the trigger failure');
    ok(!$error,                'explicit rollback exits and finishes the action transaction');
    ok($txn->rolled_back,      'the action transaction reports the confirmed rollback');
    ok($connection->connected, 'action-local teardown leaves the connection usable');
    is(scalar(@$warnings), 1, 'action-local rollback records one alignment warning');
};

subtest nested_manual_rollbacks_can_finish_the_frozen_root => sub {
    my ($connection, $items) = fixture();
    my $outer         = $connection->txn;
    my $inner         = $connection->txn;
    my $trigger_error = dies { $items->by_id(1)->update({name => 'after'}) };
    my ($inner_error, $outer_error);
    my $warnings = warnings {
        $inner_error = dies { $inner->rollback('accept the ended savepoint') };
        $outer_error = dies { $outer->rollback('accept the ended root') };
    };

    like($trigger_error, qr/engine rollback sentinel/, 'the nested transaction observes the trigger failure');
    ok(!$inner_error,          'the innermost manual facade can resolve through the freeze');
    ok(!$outer_error,          'the manual root facade can then finish teardown');
    ok($inner->rolled_back,    'the nested facade reports rollback');
    ok($outer->rolled_back,    'the root facade reports rollback');
    ok($connection->connected, 'root teardown leaves the connection usable');
    is(scalar(@$warnings), 2, 'each already-ended managed boundary records its alignment warning');
};

done_testing;
