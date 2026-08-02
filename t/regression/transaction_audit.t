# Test origin: AI
use Test2::V0;
use DBI;
use File::Temp qw/tempdir/;

# Regression tests for retry parsing, recoverable close guards, callback
# validation, repeated completion, and savepoint metadata.

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;

my $dir  = tempdir(CLEANUP => 1);
my $file = "$dir/transaction_audit.sqlite";
my $dsn  = "dbi:SQLite:dbname=$file";

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE things (thing_id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
    $dbh->disconnect;
}

sub connect_orm { DBIx::QuickORM->quick(credentials => {dsn => $dsn}, @_) }

subtest auto_retry_txn_forms => sub {
    my $con = connect_orm();

    my $calls = 0;
    my $txn   = $con->auto_retry_txn(sub { $calls++ });
    is($calls, 1, "single coderef form ran the action once");
    ok($txn->committed, "single coderef form committed");

    $calls = 0;
    my $done = 0;
    $txn = $con->auto_retry_txn({count => 2, on_completion => sub { $done++ }}, sub { $calls++ });
    is($calls, 1, "(\\\%params, sub) form ran the action once on success");
    is($done,  1, "(\\\%params, sub) form passed params through to txn()");
    ok($txn->committed, "(\\\%params, sub) form committed");

    $calls = 0;
    my $warnings = warns {
        $txn = $con->auto_retry_txn({count => 2, retry_if => sub { 1 }}, sub { die "boom\n" unless ++$calls > 2 });
    };
    is($calls,    3, "(\\\%params, sub) form respected count from the params hashref");
    is($warnings, 2, "warned once per retry");
    ok($txn->committed, "retried transaction eventually committed");

    $calls = 0;
    $done  = 0;
    $txn   = $con->auto_retry_txn(count => 2, on_completion => sub { $done++ }, action => sub { $calls++ });
    is($calls, 1, "(\%params with action) form ran the action once");
    is($done,  1, "(\%params with action) form passed params through to txn()");

    $calls = 0;
    $txn   = $con->auto_retry_txn(2, sub { $calls++ });
    is($calls, 1, "(\$count, sub) form ran the action once");

    $calls = 0;
    $txn   = $con->auto_retry_txn(2, {action => sub { $calls++ }});
    is($calls, 1, "(\$count, \\\%params) form ran the action once");

    my $err = dies { $con->auto_retry_txn(2, \"nope") };
    like($err, qr/requires an 'action' coderef/, "bad second argument croaks (no action resolved)");

    # Two-element flat form (action => sub): the first argument is not a count,
    # so it must be parsed as flat params and still retry, not be mistaken for
    # ($count='action', $cb) which numifies to 0 and never retries.
    $calls = 0;
    my $flat_warns = warns {
        $txn = $con->auto_retry_txn(retry_if => sub { 1 }, action => sub { die "boom\n" unless ++$calls > 1 });
    };
    is($calls,      2, "(action => sub) flat form retried instead of running once");
    is($flat_warns, 1, "(action => sub) flat form warned once on the retry");
    ok($txn->committed, "(action => sub) flat form eventually committed");
};

subtest auto_retry_reports_committed_callback_failure => sub {
    my $con            = connect_orm();
    my $callback_error = bless {} => 'Local::CommittedCallbackError';
    my $err            = dies {
        $con->auto_retry_txn(
            after_commit => sub { die $callback_error },
            action       => sub { $con->handle('things')->insert({name => 'callback committed'}) },
        );
    };

    ref_is($err, $callback_error, 'the exact post-commit callback failure propagates');
    is($con->handle('things')->where({name => 'callback committed'})->count, 1, 'callback failure does not hide the committed write');
};

subtest facade_construction_failure_recovers_boundary => sub {
    my $con = connect_orm();
    my $err;
    {
        no warnings qw/redefine once/;
        local *DBIx::QuickORM::Connection::_new_txn_facade = sub { die "facade construction failed\n" };
        $err = dies { $con->txn };
    }

    like($err, qr/facade construction failed/, 'the construction failure is reported');
    ok(!$con->dialect->in_txn, 'the database boundary is rolled back');
    is(scalar(@{$con->_row_scope_stack}), 1, 'the failed transaction scope is removed');
};

subtest facade_construction_failure_preserves_earlier_dead_slot => sub {
    my $con   = connect_orm();
    my $root  = $con->txn;
    my $child = $con->txn;

    $child->set_finalize(undef);
    undef $child;

    my $err;
    {
        no warnings qw/redefine once/;
        local *DBIx::QuickORM::Connection::_new_txn_facade = sub { die "facade construction failed\n" };
        $err = dies { $con->txn };
    }

    like($err, qr/facade construction failed/, 'the later construction failure is reported');
    is(scalar(@{$con->transactions}),     2, 'the earlier dead facade slot remains paired with its scope');
    is(scalar(@{$con->_row_scope_stack}), 3, 'only the newly-started scope is recovered');

    $con->_unwind_abandoned_scopes;
    is(scalar(@{$con->transactions}), 1, 'the preserved dead child can be unwound normally');
    ok(lives { $root->rollback }, 'the live root remains recoverable');
};

subtest nested_unknown_unwinds_all_dead_children => sub {
    my $con   = connect_orm();
    my $root  = $con->txn;
    my $outer = $con->txn;
    my $inner = $con->txn;

    $inner->set_finalize(undef);
    $outer->set_finalize(undef);
    undef $inner;
    undef $outer;

    {
        no warnings qw/redefine once/;
        local *DBIx::QuickORM::Connection::_txn_resolve_boundary = sub { return ('unknown', undef) };
        $con->_unwind_abandoned_scopes;
    }

    is(scalar(@{$con->transactions}), 1, 'every dead nested facade slot is removed');
    like($con->_row_scope_stack->[1]->rollback_only, qr/unknown outcome/, 'the live root is rollback-only');
    ok(lives { $root->rollback }, 'the live root remains available for recovery');
};

subtest nested_unknown_still_attempts_dead_root_rollback => sub {
    my $con   = connect_orm();
    my $epoch = $con->_current_row_scope->epoch;
    my $root  = $con->txn;
    my $outer = $con->txn;
    my $inner = $con->txn;

    $_->set_finalize(undef) for $root, $outer, $inner;
    undef $inner;
    undef $outer;
    undef $root;

    my $resolve = DBIx::QuickORM::Connection->can('_txn_resolve_boundary');
    my @attempted;
    {
        no warnings qw/redefine once/;
        local *DBIx::QuickORM::Connection::_txn_resolve_boundary = sub {
            my $self = shift;
            my ($boundary, $wanted) = @_;
            push @attempted => $boundary->{mode};
            return ('unknown', undef) unless $boundary->{mode} eq 'root';
            return $resolve->($self, $boundary, $wanted);
        };
        $con->_unwind_abandoned_scopes;
    }

    is(\@attempted,                       ['savepoint', 'root'], 'an unknown savepoint skips dead children but still reaches root rollback');
    is($con->transactions,                [],                    'all dead transaction slots are removed');
    is(scalar(@{$con->_row_scope_stack}), 1,                     'all abandoned transaction scopes are removed');
    ok(!$con->dialect->in_txn, 'root rollback resolves the database transaction');
    is($con->_current_row_scope->epoch, $epoch, 'confirmed root rollback does not quarantine the row epoch');
};

subtest dead_transaction_slots_do_not_block_reconnect => sub {
    my $con = connect_orm();
    $con->{transactions} = [undef];
    ok(lives { $con->reconnect }, 'a collected facade slot is not treated as an active transaction');
    is($con->transactions, [], 'reconnect clears dead transaction slots');
};

{

    package My::Test::FakeAsync;
    sub new      { my ($class, %p) = @_; return bless {%p}, $class }
    sub done     { $_[0]->{done} }
    sub set_done { $_[0]->{done} = $_[1] }
}

subtest failed_commit_is_recoverable => sub {
    my $con = connect_orm();

    my $txn = $con->txn();
    $con->handle('things')->insert({name => 'wedge'});

    my $fake = My::Test::FakeAsync->new(done => 0);
    $con->{in_async} = $fake;

    my $err = dies { $txn->commit };
    like($err, qr/Cannot stop a transaction while there is an active async query/, "commit during an active async query throws");

    ok(!$txn->complete, "transaction is still open after the failed commit");
    is(scalar(@{$con->transactions}), 1, "transaction is still on the stack");

    $fake->set_done(1);

    ok(lives { $txn->rollback }, "rollback still works after the async query completes") or diag $@;
    ok($txn->complete,           "transaction is complete after rollback");
    ok($txn->rolled_back,        "transaction rolled back");
    is(scalar(@{$con->transactions}), 0, "transaction stack is clean");
    ok(!$con->dialect->in_txn, "no transaction left open on the database");

    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    my ($count) = $dbh->selectrow_array("SELECT COUNT(*) FROM things WHERE name = 'wedge'");
    $dbh->disconnect;
    is($count, 0, "the insert really was rolled back");
};

subtest active_async_blocks_transaction_start => sub {
    my $con  = connect_orm();
    my $fake = My::Test::FakeAsync->new(done => 0);
    $con->{in_async} = $fake;

    like(
        dies {
            $con->txn(sub { })
        },
        qr/Cannot start a transaction while there is an active async query/,
        'primary-connection async work blocks transaction start',
    );

    $fake->set_done(1);
    $con->clear_async($fake);
};

subtest root_commit_failure_recovery => sub {
    my $con = connect_orm();
    my $txn;
    my $err;
    {
        no warnings qw/redefine once/;
        local *DBIx::QuickORM::Dialect::SQLite::commit_txn = sub { die "commit failed\n" };
        $err = dies {
            $con->txn(sub {
                $txn = shift;
                $con->handle('things')->insert({name => 'recovered rollback'});
            });
        };
    }

    like($err, qr/commit failed/, 'commit failure is reported');
    ok($txn->rolled_back, 'successful recovery rollback confirms rolled_back state');
    ok($con->connected,   'confirmed rollback keeps the connection usable');
    is($con->handle('things')->where({name => 'recovered rollback'})->count, 0, 'recovery rollback removes the write');

    $con = connect_orm();
    my %seen;
    {
        no warnings qw/redefine once/;
        local *DBIx::QuickORM::Dialect::SQLite::commit_txn   = sub { die "commit failed\n" };
        local *DBIx::QuickORM::Dialect::SQLite::rollback_txn = sub { die "rollback failed\n" };
        $err = dies {
            $con->txn(
                on_success       => sub { $seen{success}++ },
                on_failure       => sub { $seen{failure}++ },
                on_completion    => sub { $seen{completion}++ },
                after_commit     => sub { $seen{after_commit}++ },
                after_rollback   => sub { $seen{after_rollback}++ },
                after_completion => sub { $seen{after_completion}++ },
                action           => sub { $txn = shift },
            );
        };
    }

    like($err, qr/commit failed.*rollback failed/s, 'failed recovery reports both boundary errors');
    ok($txn->unknown, 'failed recovery records an unknown outcome');
    is(\%seen, {completion => 1, after_completion => 1}, 'unknown outcome runs completion callbacks only');
    ok(!$con->connected, 'unknown root outcome quarantines the connection');
};

subtest unsupported_nested_mode_rejects_before_sql => sub {
    my $con  = connect_orm();
    my $root = $con->txn;
    my @sql;
    $con->dbh->sqlite_trace(sub { push @sql => $_[0] });

    my $err;
    {
        no warnings qw/redefine once/;
        local *DBIx::QuickORM::Dialect::SQLite::nested_txn_mode = sub { 'unsupported' };
        $err = dies {
            $con->txn(sub { })
        };
    }

    like($err, qr/does not support nested transactions/, 'unsupported nesting croaks clearly');
    is([grep { m/^SAVEPOINT\b/i } @sql], [], 'unsupported nesting issues no savepoint SQL');
    $con->dbh->sqlite_trace(undef);
    $root->rollback;
};

subtest failed_rollback_does_not_leak_a_silent_commit => sub {
    my $con = connect_orm();

    my $txn = $con->txn();
    $con->handle('things')->insert({name => 'sticky'});

    my $fake = My::Test::FakeAsync->new(done => 0);
    $con->{in_async} = $fake;

    my $err = dies { $txn->rollback };
    like($err, qr/Cannot stop a transaction while there is an active async query/, "rollback during an active async query throws");
    ok(!$txn->complete, "transaction is still open after the failed rollback");

    $fake->set_done(1);

    # The failed rollback left the transaction aborted-but-recoverable. A commit
    # must not silently issue a ROLLBACK and report success; it croaks so the
    # caller is not misled into thinking the data committed.
    my $cerr = dies { $txn->commit };
    like($cerr, qr/already been rolled back/, "commit after a failed rollback croaks instead of silently rolling back");
    ok(!$txn->complete, "transaction is still recoverable after the refused commit");

    ok(lives { $txn->rollback }, "an explicit rollback still resolves the transaction") or diag $@;
    ok($txn->rolled_back,        "transaction rolled back");
    is(scalar(@{$con->transactions}), 0, "transaction stack is clean");
};

subtest destroy_during_async_defers_rollback => sub {
    my $con = connect_orm();
    my $txn = $con->txn();
    $con->handle('things')->insert({name => 'async-abandoned'});

    my $fake = My::Test::FakeAsync->new(done => 0);
    $con->{in_async} = $fake;

    my $warnings = warnings { undef $txn };
    ok($con->dialect->in_txn, 'database transaction stays open while the async query is active');
    like(
        $warnings->[0],
        qr/will be rolled back after the active async query finishes/,
        'destructor warns without throwing while rollback is deferred',
    );

    $fake->set_done(1);
    $con->clear_async($fake);

    ok(!$con->dialect->in_txn, 'finishing the async query unwinds the abandoned transaction');
    is(scalar(@{$con->transactions}), 0, 'deferred destructor rollback clears the transaction stack');

    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    my ($count) = $dbh->selectrow_array("SELECT COUNT(*) FROM things WHERE name = 'async-abandoned'");
    $dbh->disconnect;
    is($count, 0, 'deferred destructor rollback does not persist transaction work');
};

subtest doomed_root_rolls_back_savepoint => sub {
    my $con  = connect_orm();
    my $root = $con->txn();
    my %seen;
    my $inner = $con->txn(
        on_success => sub { $seen{success}++ },
        on_failure => sub { $seen{failure}++ },
    );

    $con->_doom_managed_root('nested work made the root unsafe');
    my $error = dies { $inner->commit };
    like($error, qr/rollback-only: nested work made the root unsafe/, 'savepoint close reports the doomed root');
    ok($inner->rolled_back, 'savepoint is rolled back under a doomed root');
    is(\%seen, {failure => 1}, 'savepoint runs failure callbacks instead of success callbacks');

    ok(lives { $root->rollback }, 'the doomed root remains recoverable by rollback');
};

subtest rollback_only_blocks_base_born_results => sub {
    my $con = connect_orm();
    $con->handle('things')->insert({name => 'base-born'});

    my $stream = $con->handle('things', where => {name => 'base-born'})->data_only->iterator;
    my $root   = $con->txn();
    $con->_doom_managed_root('nested work made the root unsafe');

    like(
        dies { $stream->next },
        qr/managed transaction is rollback-only: nested work made the root unsafe/,
        'a rollback-only root blocks base-born result consumption',
    );

    $root->rollback;
    is($stream->next->{name}, 'base-born', 'the base-born stream resumes after rollback');
};

subtest relative_callbacks_are_rejected => sub {
    my $con = connect_orm();
    like(
        dies {
            $con->txn(on_parent_success => sub { }, action => sub { })
        },
        qr/Unknown transaction parameter.*on_parent_success/,
        'relative parent callbacks are not part of the transaction API',
    );
    like(
        dies {
            $con->txn(on_root_success => sub { }, action => sub { })
        },
        qr/Unknown transaction parameter.*on_root_success/,
        'relative root callbacks are not part of the transaction API',
    );
};

subtest already_complete_croaks => sub {
    my $con = connect_orm();

    my $txn = $con->txn();
    $txn->commit;
    ok($txn->complete, "transaction completed");

    my $err = dies { $txn->commit };
    like($err, qr/Transaction is already complete/, "second commit croaks instead of 'Label not found'");

    $err = dies { $txn->rollback };
    like($err, qr/Transaction is already complete/, "rollback after completion croaks too");
};

subtest savepoint_metadata_survives_completion => sub {
    my $con = connect_orm();

    my $saw;
    $con->txn(sub {
        $con->txn(
            on_completion => sub { my $t = shift; $saw = $t->is_savepoint },
            action        => sub { 1 },
        );
    });

    is($saw, 1, "post-completion callbacks still see is_savepoint true for a savepoint txn");
};

subtest cannot_resolve_outer_txn_from_nested_action => sub {
    my $con = connect_orm();

    # Committing/rolling back an OUTER transaction object from inside a nested
    # action used to unwind (via last QORM_TRANSACTION) to the innermost label
    # and resolve the wrong (inner) transaction. It now croaks, and the whole
    # structure rolls back cleanly.
    my $err = dies {
        $con->txn(sub {
            my $outer = shift;
            $con->txn(sub { $outer->commit });
            $con->handle('things')->insert({name => 'should_not_persist'});
        });
    };
    like($err, qr/outer transaction from within a nested transaction/, "committing an outer txn from a nested action croaks");

    my $err2 = dies {
        $con->txn(sub {
            my $outer = shift;
            $con->txn(sub { $outer->rollback });
        });
    };
    like($err2, qr/outer transaction from within a nested transaction/, "rolling back an outer txn from a nested action croaks");

    ok(!$con->in_txn, "no lingering transaction after the refusals");

    ok(
        lives {
            $con->txn(sub {
                $con->txn(sub { $con->handle('things')->insert({name => 'nested_ok'}) });
            });
        },
        "ordinary nested transactions still work"
    );

    my $dbh    = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    my ($bad)  = $dbh->selectrow_array("SELECT COUNT(*) FROM things WHERE name = 'should_not_persist'");
    my ($good) = $dbh->selectrow_array("SELECT COUNT(*) FROM things WHERE name = 'nested_ok'");
    $dbh->disconnect;
    is($bad,  0, "the refused transaction did not persist anything");
    is($good, 1, "the ordinary nested transaction persisted");
};

done_testing;
