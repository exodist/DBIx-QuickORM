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
    ok(!exists($child->{+INFLATED}),         'stored inflation cache starts empty');
    ok(!exists($child->{+PENDING_INFLATED}), 'pending inflation cache starts empty');

    $child->{+STORED}->{note}      = 'child only';
    $child->{+PENDING_RAW}->{name} = 'child pending';
    is($state->{+STORED}->{note},        'first',                       'stored maps are independent');
    is($state->{+PENDING_RAW}->{name},   'Augusta',                     'pending maps are independent');
    is($state->{+PENDING_BASIS}->{name}, {exists => 1, value => 'Ada'}, 'pending basis is retained');
    ref_is_not($state->{+PENDING_BASIS}->{name}, $child->{+PENDING_BASIS}->{name}, 'basis containers are independent');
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
};

done_testing;
