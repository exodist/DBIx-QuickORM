# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBI;
use File::Temp qw/tempdir/;
use Scalar::Util qw/refaddr/;

use lib 't/lib';
use DBIx::QuickORM::Test::RowScopeProbe qw/scope_summary/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;

my $dir     = tempdir(CLEANUP => 1);
my $next_db = 0;

sub fixture {
    my (%params) = @_;
    my $dsn      = "dbi:SQLite:dbname=$dir/txn-" . ++$next_db . '.sqlite';
    my $dbh      = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, note TEXT)');
    $dbh->do(q{INSERT INTO items (id, name, note) VALUES (1, 'Ada', 'first'), (2, 'Grace', 'second')});
    $dbh->disconnect;

    my $connection = DBIx::QuickORM->quick(credentials => {dsn => $dsn}, %params);
    return ($connection, $connection->handle('items'), $dsn);
}

sub disk_value {
    my ($dsn, $field, $id) = @_;
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    my ($value) = $dbh->selectrow_array("SELECT $field FROM items WHERE id = ?", undef, $id);
    $dbh->disconnect;
    return $value;
}

subtest root_scope_queries_and_reuses_identity => sub {
    my ($connection, $items, $dsn) = fixture();
    my $row = $items->by_id(1);

    my $outside = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $outside->do(q{UPDATE items SET name = 'Augusta' WHERE id = 1});
    $outside->disconnect;

    $connection->txn(sub {
        is($row->field('name'), 'Augusta', 'first root use observes the database instead of copying base data');
        ref_is(
            $items->by_id(1)->row_identity,
            $row->row_identity,
            'the transaction view keeps the same Row identity',
        );
        is($row->stored_data, {id => 1, name => 'Augusta', note => 'first'}, 'root observation is complete');
    });

    is($row->field('name'), 'Augusta', 'committed root state replaces base state');
};

subtest nested_first_use_cannot_bypass_root_observation => sub {
    my ($connection, $items, $dsn) = fixture();
    my $row = $items->by_id(1);

    my $outside = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $outside->do(q{UPDATE items SET name = 'Augusta' WHERE id = 1});
    $outside->disconnect;

    my @sql;
    $connection->dbh->sqlite_trace(sub { push @sql => $_[0] });
    $connection->txn(sub {
        $connection->txn(sub {
            is($row->field('name'), 'Augusta', 'savepoint first use observes the database');
        });
    });
    is(scalar(grep { m/^SELECT\b/i } @sql), 1, 'savepoint first use performs one root-boundary query');
    $connection->dbh->sqlite_trace(undef);
};

subtest write_observation_does_not_promote_base_fields => sub {
    my ($connection, $items, $dsn) = fixture();
    my $row = $items->by_id(1);

    my $outside = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $outside->do(q{UPDATE items SET name = 'external' WHERE id = 1});
    $outside->disconnect;

    $connection->txn(sub {
        $items->where({id => 1})->update({note => 'written'});
        is($row->field('name'), 'external', 'an unwritten base field is fetched instead of promoted');
    });
};

subtest pending_state_isolated_across_root => sub {
    my ($connection, $items, $dsn) = fixture();
    my $row = $items->by_id(1);
    $row->field(name => 'pending name');

    my $outside = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $outside->do(q{UPDATE items SET name = 'changed basis' WHERE id = 1});
    $outside->disconnect;

    $connection->txn(sub {
        my $txn = shift;
        is($row->stored_data->{name}, 'changed basis',          'root state has a fresh stored observation');
        is($row->pending_data,        {name => 'pending name'}, 'pending proposal is copied into root state');
        ok($row->is_desynced, 'the changed proposal basis is detected');
        $txn->rollback;
    });

    is($row->stored_data->{name}, 'Ada',                    'rollback reveals the unchanged base observation');
    is($row->pending_data,        {name => 'pending name'}, 'rollback reveals the original base proposal');
    ok(!$row->is_desynced, 'child desync does not leak into base state');

    $row->discard;
    $connection->txn(sub {
        $row->field(note => 'pending note');
    });
    is($row->pending_data, {note => 'pending note'}, 'a committed pending proposal remains pending in base');
};

subtest pending_only_row_enters_a_transaction => sub {
    my ($connection, $items) = fixture();
    my $row = $items->vivify({id => 3, name => 'pending insert'});

    is($items->by_id(3), undef, 'a base lookup of a pending-only identity queries and reports the database miss');

    $connection->txn(sub {
        is($row->field('name'), 'pending insert', 'pending-only data is available in the transaction');
        $row->insert;
    });

    is($items->by_id(3)->field('name'), 'pending insert', 'the pending-only row can be inserted');
};

subtest writes_preserve_unrelated_pending_fields => sub {
    my ($connection, $items) = fixture();

    my $bulk = $items->by_id(1);
    $bulk->field(note => 'pending bulk note');
    $connection->txn(sub {
        $items->where({id => 1})->update({name => 'bulk write'});
        is($bulk->pending_data, {note => 'pending bulk note'}, 'bulk update preserves unrelated pending data');
    });

    my $cas = $items->by_id(2);
    $cas->field(note => 'pending CAS note');
    $connection->txn(sub {
        ok($cas->cas('name', {name => 'CAS write'}), 'CAS wins');
        is($cas->pending_data, {note => 'pending CAS note'}, 'CAS preserves unrelated pending data');
    });
};

subtest writes_commit_and_rollback_by_scope => sub {
    my ($connection, $items, $dsn) = fixture();
    my $row = $items->by_id(1);

    $connection->txn(sub {
        my $txn = shift;
        $row->update({name => 'rolled back'});
        is($row->field('name'), 'rolled back', 'child sees its confirmed write');
        $txn->rollback;
    });
    is($row->field('name'),         'Ada', 'rollback reveals base state');
    is(disk_value($dsn, 'name', 1), 'Ada', 'rollback also restores the database');

    $connection->txn(sub { $row->update({name => 'committed'}) });
    is($row->field('name'),         'committed', 'commit merges the child observation');
    is(disk_value($dsn, 'name', 1), 'committed', 'commit persists the write');

    $connection->txn(sub {
        my $txn = shift;
        $row->delete;
        ok(!$row->is_valid, 'deleted row is invalid inside the child');
        $txn->rollback;
    });
    ok($row->is_valid, 'delete rollback restores the facade');

    my $rolled_back_insert;
    $connection->txn(sub {
        my $txn = shift;
        $rolled_back_insert = $items->insert({id => 3, name => 'temporary'});
        $txn->rollback;
    });
    ok(!$rolled_back_insert->is_valid, 'a rolled-back insert has no base state');
    is($items->by_id(3), undef, 'a rolled-back inserted identity is absent');

    $connection->txn(sub { $row->delete });
    ok(!$row->is_valid, 'committed delete invalidates the retained facade');
    is($items->by_id(1), undef, 'committed delete hides the old identity');
};

subtest savepoints_copy_and_merge_state => sub {
    my ($connection, $items) = fixture();
    my $row = $items->by_id(1);

    $connection->txn(sub {
        $row->update({name => 'outer'});

        $connection->txn(sub {
            my $inner = shift;
            is($row->field('name'), 'outer', 'savepoint starts from its parent state');
            $row->update({name => 'inner rollback'});
            $inner->rollback;
        });
        is($row->field('name'), 'outer', 'savepoint rollback reveals parent state');

        $connection->txn(sub { $row->update({name => 'inner commit'}) });
        is($row->field('name'), 'inner commit', 'savepoint commit replaces parent state');
    });

    is($row->field('name'), 'inner commit', 'nested state reaches base after root commit');
};

subtest invalidation_follows_transaction_outcome => sub {
    my ($connection, $items) = fixture();
    my $row = $items->by_id(1);

    $connection->txn(sub {
        my $txn = shift;
        $connection->dbh->do(q{UPDATE items SET name = 'raw rollback' WHERE id = 1});
        $connection->invalidate_rows('items', 1);
        is($row->field('name'), 'raw rollback', 'child invalidation forces a fresh child observation');
        $txn->rollback;
    });
    is($row->field('name'), 'Ada', 'rollback discards both raw write and invalidation');

    $connection->txn(sub {
        $connection->dbh->do(q{UPDATE items SET name = 'raw commit' WHERE id = 1});
        $connection->invalidate_rows('items');
        is($row->field('name'), 'raw commit', 'source invalidation also forces a fresh observation');
    });
    is($row->field('name'), 'raw commit', 'committed invalidation merges the fresh child state');
};

subtest invalidation_can_replace_a_retained_facade => sub {
    my ($connection, $items) = fixture();
    my ($old, $fresh);

    $connection->txn(sub {
        $old = $items->by_id(1);
        $connection->dbh->do(q{UPDATE items SET name = 'raw replacement' WHERE id = 1});
        $connection->invalidate_rows('items', 1);
        $fresh = $items->by_id(1);
        ref_is_not($fresh, $old, 're-query after invalidation creates a fresh facade');
    });

    is($fresh->field('name'), 'raw replacement', 'the fresh facade commits without an identity collision');
    ok(!$old->is_valid, 'the retained superseded facade stays invalid');
};

subtest invalid_ancestor_is_queried_in_savepoint => sub {
    my ($connection, $items) = fixture();
    my $row = $items->by_id(1);

    $connection->txn(sub {
        $row->invalidate('refresh in child');
        $connection->txn(sub {
            is($row->field('name'), 'Ada', 'savepoint queries instead of cloning invalid root state');
        });
    });
};

subtest merge_copy_failure_rolls_back_before_commit => sub {
    my ($connection, $items, $dsn) = fixture();
    my $row = $items->by_id(1);

    like(
        dies {
            $connection->txn(sub {
                $row->update({name => 'must roll back'});
                $row->raw_field(note => sub { 'not cloneable' });
            });
        },
        qr/Could not copy mutable row state/,
        'an uncopyable child value rejects merge preflight',
    );
    is(disk_value($dsn, 'name', 1), 'Ada', 'the database transaction rolls back after preflight failure');
};

subtest external_transaction_boundaries => sub {
    my ($connection, $items) = fixture();
    my $row = $items->by_id(1);
    my @sql;
    $connection->dbh->sqlite_trace(sub { push @sql => $_[0] });
    $connection->dbh->begin_work;

    is($row->field('name'), 'Ada', 'local materialized data remains inspectable');
    like(
        dies { $items->by_id(1) },
        qr/external transaction.*does not manage/,
        'a cacheable lookup rejects an external transaction',
    );
    like(
        dies {
            $connection->txn(sub { })
        },
        qr/external transaction|not controlled/,
        'managed transaction start rejects an external transaction',
    );
    is([grep { m/^SELECT\b/i } @sql], [], 'rejected operations issue no query');

    $connection->dbh->rollback;
    $connection->dbh->sqlite_trace(undef);
};

subtest raw_transaction_control_quarantines_unknown_outcome => sub {
    my ($connection, $items) = fixture();
    my $row = $items->by_id(1);
    my $txn = $connection->txn;
    is($row->field('name'), 'Ada', 'row is materialized in the managed root');

    $connection->dbh->commit;
    is($row->field('name'), 'Ada', 'already materialized local data remains inspectable after mismatch');
    like(
        dies { $txn->commit },
        qr/ended outside|no longer matches/,
        'managed close reports an unknown database outcome',
    );
    is($txn->state, 'unknown', 'transaction records the unknown outcome');
    ok(!$connection->connected, 'the uncertain database handle is quarantined');
    ok(!$row->is_valid,         'old-epoch facade cannot perform managed operations');
};

subtest iterator_birth_scope => sub {
    my ($connection, $items) = fixture();
    my $base_iter = $items->where({id => 1})->iterator;
    my @sql;
    $connection->dbh->sqlite_trace(sub { push @sql => $_[0] });

    $connection->txn(sub {
        my $row = $base_iter->next;
        is($row->field('name'), 'Ada', 'base-born result resolves through root state');
    });
    is(scalar(grep { m/^SELECT\b/i } @sql), 1, 'ordinary root use performs its own transaction query');
    $connection->dbh->sqlite_trace(undef);

    my $child_iter;
    $connection->txn(sub {
        $connection->txn(sub {
            $child_iter = $items->iterator;
        });
        like(
            dies { $child_iter->next },
            qr/RowScope is no longer active/,
            'a child-born iterator cannot pull after its savepoint closes',
        );
    });

    my $exhausted;
    $connection->txn(sub {
        $exhausted = $items->where({id => 1})->iterator;
        ok($exhausted->next, 'transaction iterator returns its row');
        is($exhausted->next, undef, 'transaction iterator reaches exhaustion');
    });
    is($exhausted->next, undef, 'an exhausted iterator remains exhausted after its scope closes');

    my $forked = $items->where({id => 2})->forked->iterator;
    $connection->txn(sub {
        my $row = $forked->next;
        ok($connection->_base_row_scope->state_for($row), 'forked result materializes into its base birth scope');
        is($row->field('name'), 'Grace', 'the base-born row remains usable inside the transaction');
        ok($connection->_current_row_scope->state_for($row), 'ordinary use materializes independent root state');
    });
};

subtest transaction_iterator_avoids_a_redundant_query => sub {
    my ($connection, $items) = fixture();
    my @sql;
    $connection->dbh->sqlite_trace(sub { push @sql => $_[0] });

    $connection->txn(sub {
        my $row = $items->where({id => 1})->iterator->next;
        is($row->field('name'), 'Ada', 'transaction-born result supplies current transaction state');
    });

    is(scalar(grep { m/^SELECT\b/i } @sql), 1, 'reading the materialized row issues no second query');
    $connection->dbh->sqlite_trace(undef);
};

subtest high_cardinality_stream_bounds_full_row_state => sub {
    my ($connection, $items, $dsn) = fixture();
    my $count   = 256;
    my $outside = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $outside->begin_work;
    my $insert = $outside->prepare('INSERT INTO items (id, name, note) VALUES (?, ?, ?)');
    $insert->execute($_, "item $_", 'initial') for 3 .. $count;
    $outside->commit;
    $outside->disconnect;

    my ($max_states, $max_slots) = (0, 0);
    my @sql;
    $connection->dbh->sqlite_trace(sub { push @sql => $_[0] });
    $connection->txn(sub {
        $items->iterate(sub {
            my ($row) = @_;
            $row->update({note => 'visited'});
            my $summary = scope_summary($connection->_current_row_scope);
            $max_states = $summary->{states}    if $summary->{states} > $max_states;
            $max_slots  = $summary->{row_slots} if $summary->{row_slots} > $max_slots;
        });

        is(scope_summary($connection->_current_row_scope)->{states}, 0, 'completed iterate retains no full RowState');
    });

    is(scalar(grep { m/^SELECT\b/i } @sql), 1, 'transaction-born iterate uses one select for every row');
    ok($max_states <= 1,        'streaming writes retain full state only for the live callback row');
    ok($max_slots < $count / 2, 'dead lineage slots are swept during a high-cardinality iterate');
    $connection->dbh->sqlite_trace(undef);

    ($connection, $items, $dsn) = fixture();
    $outside = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $outside->begin_work;
    $insert = $outside->prepare('INSERT INTO items (id, name, note) VALUES (?, ?, ?)');
    $insert->execute($_, "item $_", 'initial') for 3 .. 64;
    $outside->commit;
    $outside->disconnect;

    my $iterator = $items->iterator;
    @sql = ();
    $connection->dbh->sqlite_trace(sub { push @sql => $_[0] });
    $connection->txn(sub {
        while (my $row = $iterator->next) {
            $row->field('name');
        }
    });
    is(scalar(grep { m/^SELECT\b/i } @sql), 64, 'base-born rows each perform their root-first-use query');
    $connection->dbh->sqlite_trace(undef);
};

subtest cas_uses_only_scope_proven_observations => sub {
    my ($connection, $items, $dsn) = fixture();
    my $row        = $items->by_id(1);
    my $row_handle = $items->row($row);
    my @sql;
    $connection->dbh->sqlite_trace(sub { push @sql => $_[0] });

    $connection->txn(sub {
        my $result;
        my $warnings = warnings { $result = $row_handle->cas('note', {name => 'CAS success'}) };
        ok($result, 'CAS uses the closest materialized stored guard and wins');
        is($row->stored_data, {id => 1, name => 'CAS success', note => 'first'}, 'only proven and written values become root observations');
    });
    is(scalar(grep { m/^SELECT\b/i } @sql), 0, 'CAS does not query solely because it crossed the root boundary');
    $connection->dbh->sqlite_trace(undef);

    my ($loss_connection, $loss_items, $loss_dsn) = fixture();
    my $loss_row    = $loss_items->by_id(1);
    my $loss_handle = $loss_items->row($loss_row);
    my $outside     = DBI->connect($loss_dsn, '', '', {RaiseError => 1, PrintError => 0});
    $outside->do(q{UPDATE items SET note = 'changed elsewhere' WHERE id = 1});
    $outside->disconnect;

    $loss_connection->txn(sub {
        ok(!$loss_handle->cas('note', {note => 'ours'}), 'CAS reports a loss against changed stored data');
        is($loss_row->stored_data, {id => 1}, 'a loss retains the locator and distrusts the failed guard');
    });

    my ($refresh_connection, $refresh_items) = fixture();
    my $refresh_row = $refresh_items->by_id(1);
    my @refresh_sql;
    $refresh_connection->dbh->sqlite_trace(sub { push @refresh_sql => $_[0] });
    my $after_refresh;
    $refresh_connection->txn(sub {
        $refresh_row->refresh;
        $after_refresh = scalar grep { m/^SELECT\b/i } @refresh_sql;
        ok($refresh_row->cas('note', {note => 'after refresh'}), 'CAS can follow a transaction refresh');
        is(scalar(grep { m/^SELECT\b/i } @refresh_sql), $after_refresh, 'CAS adds no query after the refresh');
    });
    $refresh_connection->dbh->sqlite_trace(undef);
};

subtest cas_never_guards_from_pending_across_scopes => sub {
    my ($connection, $items, $dsn) = fixture();
    my $row = $items->by_id(1);
    $row->field(note => 'pending guard');

    my $outside = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $outside->do(q{UPDATE items SET note = 'pending guard' WHERE id = 1});
    $outside->disconnect;

    $connection->txn(sub {
        ok(!$row->cas('note', {note => 'next guard', name => 'incorrect win'}), 'CAS guards from stored data, not matching pending data');
        is($row->pending_data, {note => 'pending guard'}, 'the pending proposal survives the CAS loss');
    });

    is(disk_value($dsn, 'name', 1), 'Ada', 'a pending-derived guard did not update the database');
};

subtest unavailable_operation_scopes_croak => sub {
    my ($connection, $items) = fixture();
    my $row = $items->by_id(1);

    like(
        dies { $connection->_row_update(scope => undef) },
        qr/RowScope is no longer available/,
        'an explicitly unavailable write scope never falls back to the current scope',
    );

    my $txn   = $connection->txn;
    my $scope = $connection->_current_row_scope;
    $txn->rollback;

    like(
        dies { $connection->_row_cas_lost(scope => $scope, row => $row, fields => ['note']) },
        qr/RowScope is no longer active/,
        'CAS loss maintenance rejects a closed birth scope',
    );
};

subtest child_state_wins_over_ancestor_iterator => sub {
    my ($connection, $items) = fixture();
    my $row = $items->by_id(1);

    $connection->txn(sub {
        my $iterator = $items->where({id => 1})->iterator;
        $connection->txn(sub {
            $row->update({name => 'child wins'});
            ref_is(
                $iterator->next->row_identity,
                $row->row_identity,
                'ancestor iterator materializes the same canonical Row identity',
            );
        });
        is($row->field('name'), 'child wins', 'child merge replaces the older ancestor observation');
    });
};

subtest delete_then_insert_same_identity => sub {
    my ($connection, $items) = fixture();
    my $old = $items->by_id(1);
    my $new;

    $connection->txn(sub {
        $old->delete;
        $new = $items->insert({id => 1, name => 'replacement', note => 'new'});
        ref_is_not($new, $old, 'replacement gets a distinct facade');
    });

    ok(!$old->is_valid, 'deleted facade remains invalid');
    ref_is(
        $items->by_id(1)->row_identity,
        $new->row_identity,
        'replacement owns the committed identity',
    );
    is($new->field('name'), 'replacement', 'replacement data survives commit');
};

subtest callbacks_and_manual_lifo => sub {
    my ($connection) = fixture();
    my @seen;

    $connection->txn(
        after_commit => sub { push @seen => 'root durable' },
        on_success   => sub { push @seen => 'root local' },
        action       => sub {
            $connection->txn(
                after_commit => sub { push @seen => 'child durable' },
                on_success   => sub { push @seen => 'child local' },
                action       => sub { },
            );
            is(\@seen, ['child local'], 'child local callback runs at the child boundary');
        },
    );
    is(
        \@seen,
        ['child local', 'root local', 'root durable', 'child durable'],
        'durable callbacks wait for root commit',
    );

    @seen = ();
    $connection->txn(sub {
        $connection->txn(
            after_commit   => sub { push @seen => 'should not run' },
            after_rollback => sub { push @seen => 'child rollback durable' },
            on_failure     => sub { push @seen => 'child failure' },
            action         => sub { $_[0]->rollback },
        );
    });
    is(\@seen, ['child failure'], 'rolled-back child discards durable queues');

    my $outer = $connection->txn;
    my $inner = $connection->txn;
    like(
        dies { $outer->commit },
        qr/outer transaction|innermost/,
        'manual transactions enforce LIFO resolution',
    );
    $inner->rollback;
    $outer->rollback;
};

done_testing;
