# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;
use DBIx::QuickORM::RowState qw{
    COMPLETE
    DESYNC
    INFLATED
    PENDING_BASIS
    PENDING_INFLATED
    PENDING_LITERAL
    PENDING_RAW
    STORED
};

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/row-state.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE artists (id INTEGER PRIMARY KEY, name TEXT, note TEXT)');
$dbh->do('CREATE TABLE albums (id INTEGER PRIMARY KEY, title TEXT)');
$dbh->disconnect;

my $connection = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $source     = $connection->schema->table('artists');

sub build_state {
    return DBIx::QuickORM::RowState->new(
        connection => $connection,
        source     => $source,
        @_,
    );
}

subtest constructor_invariants => sub {
    my $empty = build_state(stored => {});
    ok(!$empty->has_stored, 'an empty stored map is not a database observation');

    like(
        dies {
            build_state(
                pending_raw     => {name => 'raw'},
                pending_literal => {name => 'literal'},
            );
        },
        qr/cannot be both raw and literal/,
        'constructor rejects conflicting pending provenance',
    );

    like(
        dies { build_state(pending_inflated => {name => 'typed'}) },
        qr/requires a pending raw value/,
        'constructor rejects an inflated cache without raw authority',
    );
};

subtest child_copy_is_independent => sub {
    my $state = build_state();
    $state->observe(stored => {id => 1, name => 'Ada', note => 'first'}, replace => 1);
    $state->{+INFLATED} = {name => 'inflated'};
    $state->stage_inflated(name => 'Augusta', 'typed Augusta');

    my $child = $state->clone_for_child;
    is($child->{+STORED},      {id => 1, name => 'Ada', note => 'first'}, 'stored observation is copied');
    is($child->{+COMPLETE},    {id => 1, name => 1,     note => 1},       'completeness is copied');
    is($child->{+PENDING_RAW}, {name => 'Augusta'}, 'pending proposal is copied');
    ok(!exists($child->{+INFLATED}), 'stored inflation cache starts empty');
    is($child->{+PENDING_INFLATED}, {name => 'typed Augusta'}, 'pending inflation follows the proposal');

    $child->{+STORED}->{note}      = 'child only';
    $child->{+PENDING_RAW}->{name} = 'child pending';
    is($state->{+STORED}->{note},        'first',                       'stored maps are independent');
    is($state->{+PENDING_RAW}->{name},   'Augusta',                     'pending maps are independent');
    is($state->{+PENDING_BASIS}->{name}, {exists => 1, value => 'Ada'}, 'pending basis is retained');
    ref_is_not($state->{+PENDING_BASIS}->{name}, $child->{+PENDING_BASIS}->{name}, 'basis containers are independent');

    $state->stage_inflated(note => ['raw'], ['typed']);
    $child = $state->clone_for_child;
    push @{$child->{+PENDING_RAW}->{note}}      => 'child raw';
    push @{$child->{+PENDING_INFLATED}->{note}} => 'child typed';
    is($state->{+PENDING_RAW}->{note},      ['raw'],   'mutable raw proposal values are independent');
    is($state->{+PENDING_INFLATED}->{note}, ['typed'], 'mutable typed proposal values are independent');
};

subtest observations_check_pending_basis => sub {
    my $state = build_state();
    $state->observe(stored => {id => 1, name => 'Ada'}, replace => 1);
    $state->stage_raw(name => 'Augusta');

    $state->observe(stored => {id => 1, name => 'Ada'}, replace => 1);
    ok(!exists($state->{+DESYNC}), 'the same database observation remains synchronized');
    is($state->{+PENDING_RAW}, {name => 'Augusta'}, 'the pending proposal survives observation');

    $state->observe(stored => {id => 1, name => 'Byron'}, replace => 1);
    is($state->{+DESYNC},      {name => 1},         'a changed basis marks the pending field desynchronized');
    is($state->{+PENDING_RAW}, {name => 'Augusta'}, 'desync does not discard the proposal');

    $state->clear_pending('name');
    ok(!$state->has_pending,              'the proposal can be cleared');
    ok(!exists($state->{+PENDING_BASIS}), 'clearing removes its basis');
    ok(!exists($state->{+DESYNC}),        'clearing removes its desync marker');
};

subtest pending_provenance_and_clear_stored => sub {
    my $state = build_state();
    $state->observe(stored => {id => 1, name => 'Ada', note => 'basis'}, replace => 1);

    $state->stage_raw(name => 'raw');
    my $sql = q{upper('literal')};
    $state->stage_literal(name => \$sql);
    ok(!exists(($state->pending_raw_data // {})->{name}), 'raw provenance is removed when a literal replaces it');
    ref_is($state->pending_literal_data->{name}, \$sql, 'literal provenance is retained');

    $state->stage_raw(name => 'raw again');
    ok(!exists(($state->pending_literal_data // {})->{name}), 'literal provenance is removed when raw replaces it');

    $state->stage_raw(note => 'pending note');
    $state->clear_stored('note');
    is($state->desynced_data, {note => 1}, 'forgetting a pending field marks it desynchronized');
    $state->observe(stored => {note => 'basis'});
    ok(!exists($state->{+DESYNC}), 'observing the original basis clears desynchronization');
};

subtest undefined_observation_and_pending_clear => sub {
    my $state = build_state();
    $state->observe(stored => {id => 1, name => 'Ada'}, replace => 1);
    $state->stage_raw(name => 'pending');
    $state->observe(stored => undef);

    ok(!$state->has_stored, 'an undefined observation clears stored state');
    is($state->desynced_data, {name => 1}, 'the missing observation desynchronizes pending data');
    $state->observe(stored => {id => 1, name => 'Ada'}, replace => 1, clear_pending => 1);
    ok(!$state->has_pending, 'clear_pending removes the proposal during observation');
};

subtest replacement_and_clone_guards => sub {
    my $state = build_state();
    $state->observe(stored => {id => 1}, replace => 1);
    $state->invalidate('invalid');
    like(dies { $state->clone_for_child }, qr/Cannot copy invalid row state/, 'invalid state cannot be cloned into a child');

    my $albums       = $connection->schema->table('albums');
    my $other_source = DBIx::QuickORM::RowState->new(connection => $connection, source => $albums);
    like(dies { build_state()->replace_from($other_source) }, qr/another source/, 'replacement rejects another source');

    my $other_connection       = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
    my $other_connection_state = DBIx::QuickORM::RowState->new(connection => $other_connection, source => $source);
    like(dies { build_state()->replace_from($other_connection_state) }, qr/another connection/, 'replacement rejects another connection');
};

subtest affinity_comparison => sub {
    my $state = build_state();
    ok($state->compare_field('id',    {id   => '01'}, {id   => 1}), 'numeric affinity compares equivalent database values');
    ok(!$state->compare_field('name', {name => '01'}, {name => 1}), 'string affinity preserves distinct text');
};

subtest exact_replacement_and_child_apply => sub {
    my $parent = build_state();
    $parent->observe(stored => {id => 1, name => 'Ada', note => 'parent only'}, replace => 1);

    my $child = $parent->clone_for_child;
    $child->observe(stored => {id => 1, name => 'Ada'}, replace => 1);
    $child->{+INFLATED} = {name => 'typed Ada'};
    $parent->replace_from($child);

    is($parent->{+STORED},   {id => 1, name => 'Ada'}, 'child state replaces parent data exactly');
    is($parent->{+COMPLETE}, {id => 1, name => 1},     'child completeness replaces parent completeness');
    ok(!exists($parent->{+STORED}->{note}), 'a parent-only field is removed');
    is($parent->{+INFLATED}, {name => 'typed Ada'}, 'successful child inflation remains useful');

    $child->{+STORED}->{name} = 'changed after apply';
    is($parent->{+STORED}->{name}, 'Ada', 'replacement map containers are independent');
};

subtest exact_missing_field_desyncs_pending => sub {
    my $state = build_state();
    $state->observe(stored => {id => 1, note => 'known'}, replace => 1);
    $state->stage_raw(note => 'pending');
    $state->observe(stored => {id => 1}, replace => 1);

    is($state->{+DESYNC}, {note => 1}, 'an omitted field differs from a present pending basis');
    ok(!exists($state->{+STORED}->{note}), 'exact observation removes omitted stored data');
};

subtest invalidation_releases_data => sub {
    my $state = build_state();
    $state->observe(stored => {id => 1, name => 'Ada'}, replace => 1);
    $state->stage_raw(name => 'Augusta');
    $state->invalidate('connection outcome unknown');

    ok(!$state->valid, 'state is invalid');
    is($state->invalid, 'connection outcome unknown', 'invalidation reason is retained');
    ok(!exists($state->{+STORED}),        'stored data is released');
    ok(!exists($state->{+PENDING_RAW}),   'pending data is released');
    ok(!exists($state->{+PENDING_BASIS}), 'pending basis is released');

    $state->observe(stored => {});
    ok(!$state->valid,             'an empty extending observation does not revalidate state');
    ok(!exists($state->{+STORED}), 'an empty observation does not leave an empty stored map');

    $state->observe(stored => {id => 1});
    ok($state->valid, 'a substantive observation revalidates state');

    $state->invalidate(0);
    is($state->invalid, 0, 'a falsy invalidation reason remains distinguishable from valid state');
};

done_testing;
