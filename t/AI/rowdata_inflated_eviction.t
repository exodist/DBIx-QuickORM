use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;
use DBIx::QuickORM::Connection::RowData qw/INFLATED STORED STORED_CLEAR PENDING_RAW TRANSACTION/;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/rowdata-inflated-eviction.sqlite";

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, a INTEGER, b INTEGER)');
    $dbh->do('INSERT INTO items (id, a, b) VALUES (1, 10, 100), (2, 20, 200), (3, 30, 300), (4, 40, 400), (5, 50, 500), (6, 60, 600)');
    $dbh->disconnect;
}

my $con = DBIx::QuickORM->quick(credentials => {dsn => $dsn});

sub fresh_rd {
    my ($id) = @_;
    my $row = $con->by_id(items => $id);
    return ($row, $row->row_data_obj);
}

subtest changed_field_is_evicted_alone => sub {
    my ($row, $rd) = fresh_rd(1);
    my $cached_b = {};
    $rd->{+INFLATED} = {a => {}, b => $cached_b};

    $rd->change_state({STORED() => {a => 11, b => 100}});

    ok(!exists($rd->{+INFLATED}->{a}), 'the changed field was evicted');
    ref_is($rd->{+INFLATED}->{b}, $cached_b, 'an identical field kept its cached inflation');
};

subtest identical_refresh_keeps_cache => sub {
    my ($row, $rd) = fresh_rd(2);
    my $cached_a = {};
    my $cached_b = {};
    $rd->{+INFLATED} = {a => $cached_a, b => $cached_b};

    $rd->change_state({STORED() => {a => 20, b => 200}});

    ref_is($rd->{+INFLATED}->{a}, $cached_a, 'an identical first field stays cached');
    ref_is($rd->{+INFLATED}->{b}, $cached_b, 'an identical second field stays cached');
};

subtest pending_only_frame_keeps_cache => sub {
    my ($row, $rd) = fresh_rd(3);
    my $cached_a = {};
    my $cached_b = {};
    $rd->{+INFLATED} = {a => $cached_a, b => $cached_b};

    my $txn = $con->txn;
    $rd->change_state({TRANSACTION() => $con->current_txn, PENDING_RAW() => {a => 31}});
    ref_is($rd->{+INFLATED}->{a}, $cached_a, 'staging a value does not evict its stored inflation');
    ref_is($rd->{+INFLATED}->{b}, $cached_b, 'staging leaves unrelated inflations alone');

    $txn->rollback;
    $rd->active;
    ref_is($rd->{+INFLATED}->{a}, $cached_a, 'rolling back a pending-only frame keeps the stored cache');
};

subtest rollback_evicts_restored_fields => sub {
    my ($row, $rd) = fresh_rd(4);
    my $cached_b = {};
    $rd->{+INFLATED} = {a => {}, b => $cached_b};

    my $txn = $con->txn;
    $rd->change_state({TRANSACTION() => $con->current_txn, STORED() => {a => 41}});
    ok(!exists($rd->{+INFLATED}->{a}), 'the transaction update evicted the old inflation');

    $rd->{+INFLATED}->{a} = {};
    $txn->rollback;
    $rd->active;

    ok(!exists($rd->{+INFLATED}->{a}), 'rollback evicted the inflation made from discarded raw state');
    ref_is($rd->{+INFLATED}->{b}, $cached_b, 'rollback kept an untouched field cached');
    is($rd->stored_data->{a}, 40, 'rollback restored the old raw value');
};

subtest commit_preserves_visible_inflation => sub {
    my ($row, $rd) = fresh_rd(5);
    my $committed = {};

    my $txn = $con->txn;
    $rd->change_state({TRANSACTION() => $con->current_txn, STORED() => {a => 51}});
    $rd->{+INFLATED}->{a} = $committed;
    $txn->commit;
    $rd->active;

    ref_is($rd->{+INFLATED}->{a}, $committed, 'commit keeps an inflation whose raw value stayed visible');
    is($rd->stored_data->{a}, 51, 'commit retained the transaction raw value');
};

subtest nested_commit_tracks_outer_rollback => sub {
    my ($row, $rd) = fresh_rd(6);
    my $cached_b = {};
    $rd->{+INFLATED} = {a => {}, b => $cached_b};

    my $outer = $con->txn;
    my $inner = $con->txn;
    $rd->change_state({TRANSACTION() => $con->current_txn, STORED() => {a => 61}});
    my $inner_value = $rd->{+INFLATED}->{a} = {};

    $inner->commit;
    $rd->active;
    ref_is($rd->{+INFLATED}->{a}, $inner_value, 'inner commit keeps the still-visible inflation');

    $outer->rollback;
    $rd->active;
    ok(!exists($rd->{+INFLATED}->{a}), 'outer rollback evicts a field changed by the committed inner frame');
    ref_is($rd->{+INFLATED}->{b}, $cached_b, 'nested resolution keeps an untouched field cached');
};

subtest rollback_evicts_inflation_made_after_stored_clear => sub {
    my ($row, $rd) = fresh_rd(2);
    my $cached_b = {};
    $rd->{+INFLATED} = {a => {}, b => $cached_b};

    my $txn = $con->txn;
    $rd->change_state({TRANSACTION() => $con->current_txn, STORED_CLEAR() => {a => 1}});
    ok(!exists($rd->{+INFLATED}->{a}), 'the clear immediately evicted its field');

    $rd->{+INFLATED}->{a} = {};
    $txn->rollback;
    $rd->active;

    ok(!exists($rd->{+INFLATED}->{a}), 'rollback evicted an inflation made after the clear');
    ref_is($rd->{+INFLATED}->{b}, $cached_b, 'rollback kept an unrelated inflation');
    is($rd->stored_data->{a}, 20, 'rollback restored the lower stored value');
};

subtest whole_state_clear_frees_cache => sub {
    my ($row, $rd) = fresh_rd(1);
    $rd->{+INFLATED} = {a => {}, b => {}};

    $rd->change_state({STORED() => undef});
    ok(!exists($rd->{+INFLATED}), 'clearing STORED clears the complete inflated view');
};

subtest projection_aliases_compare_without_column_metadata => sub {
    my ($row, $rd) = fresh_rd(1);
    $rd->change_state({STORED() => {computed => 1}});

    ok(
        lives { $rd->change_state({STORED() => {computed => 1}}) },
        'an identical SQL projection alias does not require source column metadata',
    );
    is($rd->stored_data->{computed}, 1, 'the projection value remains in stored raw data');
};

done_testing;
