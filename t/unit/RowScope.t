# Test origin: AI
use strict;
use warnings;

use lib 't/lib';

use Test2::V0;
use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;
use DBIx::QuickORM::RowScope;
use DBIx::QuickORM::RowIdentity;
use DBIx::QuickORM::RowState qw/STORED/;
use DBIx::QuickORM::Test::RowScopeProbe qw/scope_summary weak_state/;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/row-scope.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE artists (id INTEGER PRIMARY KEY, name TEXT, note TEXT)');
$dbh->disconnect;

my $connection   = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $source       = $connection->schema->table('artists');
my $next_id      = 0;
my $next_lineage = 0;

sub build_cell {
    return DBIx::QuickORM::RowIdentity->new(
        connection => $connection,
        source     => $source,
        lineage    => ++$next_lineage,
        epoch      => 1,
    );
}

sub build_scope {
    return DBIx::QuickORM::RowScope->new(
        connection => $connection,
        id         => ++$next_id,
        epoch      => 1,
        dedup      => 1,
        cache      => 1,
        @_,
    );
}

sub build_state {
    my ($stored) = @_;
    my $state = DBIx::QuickORM::RowState->new(connection => $connection, source => $source);
    $state->observe(stored => $stored, replace => 1) if $stored;
    return $state;
}

subtest weak_state_retention => sub {
    my $base  = build_scope(kind => 'base');
    my $row   = build_cell();
    my $state = build_state({id => 1, name => 'Ada'});
    $base->install_state($row, 'lineage-1', $state);

    my $weak = weak_state($base, $row);
    undef $state;
    ok($$weak, 'the facade keeps its scoped state alive');
    is(scope_summary($base)->{states}, 1, 'the live scoped state is counted');

    undef $row;
    ok(!$$weak, 'dropping the final facade releases full state');
    is(scope_summary($base)->{states}, 0, 'dead weak facade slots do not count as state');
};

subtest weak_lineage_sweep_is_bounded => sub {
    my $base  = build_scope(kind => 'base');
    my $count = 2_000;
    for my $id (1 .. $count) {
        my $row = build_cell();
        $base->install_state($row, "churn-$id", build_state());
    }

    my $summary = scope_summary($base);
    is($summary->{states}, 0, 'the scope retains no RowState without its facade');
    ok(
        $summary->{row_slots} < $count / 4,
        'amortized sweeping keeps dead lineage slots bounded',
    ) or diag explain $summary;
};

subtest weak_identity_sweep_is_bounded => sub {
    my $base  = build_scope(kind => 'base');
    my $count = 2_000;
    for my $id (1 .. $count) {
        my $row = build_cell();
        $base->register_identity($source, [$id], $row);
    }

    my $identity = scope_summary($base)->{identity};
    is($identity->{live}, 0, 'the identity map retains no facade strongly');
    ok(
        $identity->{dead} < $count / 4,
        'amortized sweeping keeps dead identity slots bounded',
    ) or diag explain $identity;
};

subtest repeated_identity_reads_keep_one_effect => sub {
    my $base  = build_scope(kind => 'base');
    my $child = build_scope(kind => 'root', parent => $base);
    my $row   = build_cell();

    $child->register_identity($source, [1], $row) for 1 .. 2_000;
    is(scope_summary($child)->{effects}, 1, 'repeated reads do not grow duplicate install effects');
};

subtest base_identity_tombstones_do_not_accumulate => sub {
    my $base  = build_scope(kind => 'base');
    my $count = 2_000;

    $base->tombstone_identity($source, [$_]) for 1 .. $count;
    is(
        scope_summary($base)->{identity}->{tombstones},
        0,
        'base identity removals do not retain tombstones',
    );

    my $row = build_cell();
    $base->register_identity($source, [0], $row);
    $base->move_identity($source, [$_ - 1], [$_], $row) for 1 .. $count;

    my $identity = scope_summary($base)->{identity};
    is($identity->{tombstones}, 0, 'base rekeys do not retain old identities as tombstones');
    is($identity->{live},       1, 'the final rekeyed identity remains live');
    ref_is($base->lookup_identity($source, [$count]), $row, 'the final identity resolves its facade');

    $base->invalidate_key($source, [$_]) for 1 .. $count;
    my $summary = scope_summary($base);
    is($summary->{identity}->{tombstones}, 0, 'base invalidations do not retain tombstones');
    is($summary->{invalidated_keys},       0, 'base invalidations do not retain ancestor masks');
};

subtest identity_ancestry_and_rollback => sub {
    my $base  = build_scope(kind => 'base');
    my $row   = build_cell();
    my $child = build_scope(kind => 'root', parent => $base);
    $base->register_identity($source, [1], $row);

    ref_is($child->lookup_identity($source, [1]), $row, 'child finds an ancestor identity');
    $child->tombstone_identity($source, [1], $row);
    is($child->lookup_identity($source, [1]), undef, 'child tombstone hides its ancestor');
    ref_is($base->lookup_identity($source, [1]), $row, 'child tombstone does not mutate parent');

    $child->finish_rollback;
    ref_is($base->lookup_identity($source, [1]), $row, 'rollback reveals unchanged parent identity');
    is(scope_summary($child)->{status}, 'rolled_back', 'child reports confirmed rollback');
};

subtest transaction_inheritance_stops_before_base => sub {
    my $base  = build_scope(kind => 'base');
    my $root  = build_scope(kind => 'root', parent => $base);
    my $row   = build_cell();
    my $state = build_state({id => 1, name => 'base only'});
    $base->install_state($row, 'base-lineage', $state);

    my $savepoint = build_scope(kind => 'savepoint', parent => $root);
    is(
        $savepoint->inherit_state($row, 'base-lineage'),
        undef,
        'a nested transaction does not inherit through an empty root into base',
    );

    my $root_state = $state->clone_for_child;
    $root_state->invalidate('stale root observation');
    $root->install_state($row, 'base-lineage', $root_state);
    is(
        $savepoint->inherit_state($row, 'base-lineage'),
        undef,
        'an invalid transaction ancestor is not cloned',
    );
};

subtest visible_state_respects_invalidation_barriers => sub {
    my $base  = build_scope(kind => 'base');
    my $root  = build_scope(kind => 'root', parent => $base);
    my $row   = build_cell();
    my $state = build_state({id => 1, name => 'base observation'});
    $base->install_state($row, 'visible-lineage', $state);

    ref_is(
        $root->visible_state_for($row),
        $state,
        'the nearest unmasked ancestor state is visible',
    );

    $root->invalidate_key($source, [1], 'transaction-local invalidation');
    is(
        $root->visible_state_for($row),
        undef,
        'an intervening identity invalidation hides ancestor state',
    );
    ref_is(
        $root->recoverable_state_for($row),
        $state,
        're-query recovery may use an older valid ancestor identity',
    );
};

subtest exact_state_commit => sub {
    my $base         = build_scope(kind => 'base');
    my $row          = build_cell();
    my $parent_state = build_state({id => 1, name => 'Ada', note => 'parent only'});
    $base->install_state($row, 'lineage-2', $parent_state);

    my $child       = build_scope(kind => 'root', parent => $base);
    my $child_state = $parent_state->clone_proposal_for_child;
    $child->install_state($row, 'lineage-2', $child_state);
    $child_state->observe(stored => {id => 1, name => 'Augusta'}, replace => 1);
    $child_state->stage_raw(name => 'pending name');

    my $plan = $child->prepare_merge;
    is(
        $parent_state->{+STORED},
        {id => 1, name => 'Ada', note => 'parent only'},
        'merge preflight does not mutate parent state',
    );

    $child->finish_commit($plan);
    is($parent_state->{+STORED}, {id => 1, name => 'Augusta'}, 'successful close replaces parent state exactly');
    ok(!exists($parent_state->{+STORED}->{note}), 'parent-only fields disappear');
    is($parent_state->pending_raw_data, {name => 'pending name'}, 'pending proposal survives successful close');
    is(scope_summary($child)->{states}, 0,                        'committed child releases its full state');
    is(scope_summary($child)->{status}, 'committed',              'child reports confirmed commit');
};

subtest rollback_discards_state => sub {
    my $base         = build_scope(kind => 'base');
    my $row          = build_cell();
    my $parent_state = build_state({id => 1, name => 'Ada'});
    $base->install_state($row, 'lineage-3', $parent_state);

    my $root = build_scope(kind => 'root', parent => $base);
    $root->install_state($row, 'lineage-3', $parent_state->clone_for_child);
    my $child = build_scope(kind => 'savepoint', parent => $root);
    $child->inherit_state($row, 'lineage-3')->observe(stored => {id => 1, name => 'child'}, replace => 1);
    $child->doom('inner work failed');
    $child->finish_rollback;

    is($parent_state->{+STORED},        {id => 1, name => 'Ada'}, 'rollback leaves parent state untouched');
    is(scope_summary($child)->{states}, 0,                        'rolled-back child releases its state');
};

subtest identity_effect_commit => sub {
    my $base  = build_scope(kind => 'base');
    my $row   = build_cell();
    my $child = build_scope(kind => 'root', parent => $base);
    $base->register_identity($source, [1], $row);

    $child->move_identity($source, [1], [2], $row);
    my $plan = $child->prepare_merge;
    ref_is($base->lookup_identity($source, [1]), $row, 'preflight leaves the parent key unchanged');

    $child->finish_commit($plan);
    is($base->lookup_identity($source, [1]), undef, 'successful rekey hides the old identity');
    ref_is($base->lookup_identity($source, [2]), $row, 'successful rekey installs the new identity');
};

subtest invalidated_claim_apply_matches_preflight => sub {
    my $base         = build_scope(kind => 'base');
    my $old_row      = build_cell();
    my $parent_state = build_state({id => 7, name => 'old'});
    $base->install_state($old_row, 'lineage-old-claim', $parent_state);
    $base->register_identity($source, [7], $old_row);
    $parent_state->clear_stored('id');

    my $child = build_scope(kind => 'root', parent => $base);
    $child->invalidate_all('fresh transaction observation');

    my $fresh_row   = build_cell();
    my $fresh_state = build_state({id => 7, name => 'fresh'});
    $child->install_state($fresh_row, 'lineage-fresh-claim', $fresh_state);
    $child->register_identity($source, [7], $fresh_row);

    my $plan = $child->prepare_merge;
    ok(lives { $child->finish_commit($plan) }, 'preflighted invalidated claim applies without a late collision');
    ok(!$parent_state->valid,                  'the stale parent facade is invalidated');
    ref_is($base->lookup_identity($source, [7]), $fresh_row, 'the fresh facade owns the committed identity');
};

subtest deferred_identity_transitions => sub {
    my $base  = build_scope(kind => 'base');
    my $row_a = build_cell();
    my $row_b = build_cell();
    $base->register_identity($source, [1], $row_a);
    $base->register_identity($source, [2], $row_b);

    my $swap = build_scope(kind => 'root', parent => $base);
    $swap->move_identity($source, [1], [2], $row_a);
    $swap->move_identity($source, [2], [1], $row_b);
    $swap->finish_commit($swap->prepare_merge);
    ref_is($base->lookup_identity($source, [1]), $row_b, 'a complete key swap installs the second facade');
    ref_is($base->lookup_identity($source, [2]), $row_a, 'a complete key swap installs the first facade');

    my $replace = build_scope(kind => 'root', parent => $base);
    $replace->tombstone_identity($source, [1], $row_b);
    $replace->move_identity($source, [2], [1], $row_a);
    $replace->finish_commit($replace->prepare_merge);
    ref_is($base->lookup_identity($source, [1]), $row_a, 'a delete can vacate the destination of a rekey');
    is($base->lookup_identity($source, [2]), undef, 'the replaced source identity stays hidden');
};

subtest nested_effects_reach_base => sub {
    my $base = build_scope(kind => 'base');
    my $row  = build_cell();
    $base->register_identity($source, [1], $row);

    my $root = build_scope(kind => 'root', parent => $base);
    $root->move_identity($source, [1], [2], $row);
    my $savepoint = build_scope(kind => 'savepoint', parent => $root);
    $savepoint->move_identity($source, [2], [3], $row);
    $savepoint->finish_commit($savepoint->prepare_merge);
    $root->finish_commit($root->prepare_merge);

    is($base->lookup_identity($source, [1]), undef, 'the original key remains vacated');
    is($base->lookup_identity($source, [2]), undef, 'the intermediate key remains vacated');
    ref_is($base->lookup_identity($source, [3]), $row, 'the final nested identity reaches base');
};

subtest invalidation_is_transactional => sub {
    my $base  = build_scope(kind => 'base');
    my $row   = build_cell();
    my $state = build_state({id => 1, name => 'Ada'});
    $base->install_state($row, 'lineage-invalidation', $state);
    $base->register_identity($source, [1], $row);

    my $rollback = build_scope(kind => 'root', parent => $base);
    my $local    = $state->clone_for_child;
    $rollback->install_state($row, 'lineage-invalidation', $local);
    $rollback->invalidate_key($source, [1]);
    ok(!$local->valid, 'key invalidation reaches inherited local state');
    ok($state->valid,  'child invalidation does not mutate parent state');
    $rollback->finish_rollback;
    ref_is($base->lookup_identity($source, [1]), $row, 'rollback preserves the parent identity');

    my $commit = build_scope(kind => 'root', parent => $base);
    $commit->install_state($row, 'lineage-invalidation', $state->clone_for_child);
    $commit->invalidate_key($source, [1]);
    $commit->finish_commit($commit->prepare_merge);
    ok(!$state->valid, 'committed invalidation reaches parent state');
    is($base->lookup_identity($source, [1]), undef, 'committed invalidation hides the parent identity');
};

subtest unknown_outcome_discards_child => sub {
    my $base  = build_scope(kind => 'base');
    my $row   = build_cell();
    my $child = build_scope(kind => 'root', parent => $base);
    $child->install_state($row, 'lineage-4', build_state({id => 4, name => 'unknown'}));
    $child->finish_unknown;

    is(scope_summary($child)->{status}, 'unknown', 'uncertain outcome is explicit');
    is(scope_summary($child)->{states}, 0,         'uncertain state is not retained or merged');
    is($base->state_for($row),          undef,     'uncertain state never reaches the parent');
};

subtest policy_validation => sub {
    like(
        dies {
            DBIx::QuickORM::RowScope->new(
                connection => $connection,
                id         => ++$next_id,
                kind       => 'base',
                epoch      => 1,
                dedup      => 0,
                cache      => 1,
            );
        },
        qr/caching requires deduplication/,
        'cache without dedup is rejected',
    );

    my $base = build_scope(kind => 'base');
    like(
        dies { build_scope(kind => 'root', parent => $base, cache => 0) },
        qr/cannot change cache policy/,
        'child cannot change connection-epoch policy',
    );
};

done_testing;
