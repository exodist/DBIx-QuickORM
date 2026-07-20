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
use DBIx::QuickORM::RowState qw/STORED/;
use DBIx::QuickORM::Test::RowScopeProbe qw/scope_summary weak_state/;

{

    package Local::ScopeRow;
    use Object::HashBase;
}

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/row-scope.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE artists (id INTEGER PRIMARY KEY, name TEXT, note TEXT)');
$dbh->disconnect;

my $connection = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $source     = $connection->schema->table('artists');
my $next_id    = 0;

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
    my $row   = Local::ScopeRow->new;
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
        my $row = Local::ScopeRow->new;
        $base->install_state($row, "churn-$id", build_state());
    }

    my $summary = scope_summary($base);
    is($summary->{states}, 0, 'the scope retains no RowState without its facade');
    ok(
        $summary->{row_slots} < $count / 4,
        'amortized sweeping keeps dead lineage slots bounded',
    ) or diag explain $summary;
};

subtest identity_ancestry_and_rollback => sub {
    my $base  = build_scope(kind => 'base');
    my $row   = Local::ScopeRow->new;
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

subtest exact_state_commit => sub {
    my $base         = build_scope(kind => 'base');
    my $row          = Local::ScopeRow->new;
    my $parent_state = build_state({id => 1, name => 'Ada', note => 'parent only'});
    $base->install_state($row, 'lineage-2', $parent_state);

    my $child       = build_scope(kind => 'root', parent => $base);
    my $child_state = $child->inherit_state($row, 'lineage-2');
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
    my $row          = Local::ScopeRow->new;
    my $parent_state = build_state({id => 1, name => 'Ada'});
    $base->install_state($row, 'lineage-3', $parent_state);

    my $child = build_scope(kind => 'savepoint', parent => $base);
    $child->inherit_state($row, 'lineage-3')->observe(stored => {id => 1, name => 'child'}, replace => 1);
    $child->doom('inner work failed');
    $child->finish_rollback;

    is($parent_state->{+STORED},        {id => 1, name => 'Ada'}, 'rollback leaves parent state untouched');
    is(scope_summary($child)->{states}, 0,                        'rolled-back child releases its state');
};

subtest identity_effect_commit => sub {
    my $base  = build_scope(kind => 'base');
    my $row   = Local::ScopeRow->new;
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
    my $old_row      = Local::ScopeRow->new;
    my $parent_state = build_state({id => 7, name => 'old'});
    $base->install_state($old_row, 'lineage-old-claim', $parent_state);
    $base->register_identity($source, [7], $old_row);
    $parent_state->clear_stored('id');

    my $child = build_scope(kind => 'root', parent => $base);
    $child->invalidate_all('fresh transaction observation');

    my $fresh_row   = Local::ScopeRow->new;
    my $fresh_state = build_state({id => 7, name => 'fresh'});
    $child->install_state($fresh_row, 'lineage-fresh-claim', $fresh_state);
    $child->register_identity($source, [7], $fresh_row);

    my $plan = $child->prepare_merge;
    ok(lives { $child->finish_commit($plan) }, 'preflighted invalidated claim applies without a late collision');
    ok(!$parent_state->valid,                  'the stale parent facade is invalidated');
    ref_is($base->lookup_identity($source, [7]), $fresh_row, 'the fresh facade owns the committed identity');
};

subtest unknown_outcome_discards_child => sub {
    my $base  = build_scope(kind => 'base');
    my $row   = Local::ScopeRow->new;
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
