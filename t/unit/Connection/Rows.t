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
use DBIx::QuickORM::Connection::Rows;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/stable-row.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE artists (id INTEGER PRIMARY KEY, name TEXT, note TEXT)');
$dbh->do('CREATE TABLE events (kind TEXT UNIQUE, detail TEXT)');
$dbh->do("INSERT INTO artists (id, name, note) VALUES (1, 'Ada', 'first')");
$dbh->do("INSERT INTO events (kind, detail) VALUES ('show', 'opening')");
$dbh->disconnect;

my $connection = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $scope      = $connection->_current_row_scope;
my $rows       = DBIx::QuickORM::Connection::Rows->new(connection => $connection);
my $artists    = $connection->schema->table('artists');
my $events     = $connection->schema->table('events');

subtest managed_identity_and_safe_views => sub {
    my $row = $rows->select(
        scope   => $scope,
        source  => $artists,
        fetched => {id => 1, name => 'Ada', note => 'first'},
    );

    isa_ok($row, ['DBIx::QuickORM::Row'], 'complete primary key produces a managed facade');
    ok(!$row->_detached, 'managed facade is not detached');
    is($row->field('name'), 'Ada', 'managed facade reads current scope state');

    my $again = $rows->select(
        scope   => $scope,
        source  => $artists,
        fetched => {id => 1, name => 'Ada'},
    );
    ref_is(
        $again->row_identity,
        $row->row_identity,
        'the same database identity returns facades over one shared Row identity',
    );

    my $stored = $row->stored_data;
    $stored->{name} = 'mutated copy';
    is($row->raw_stored_field('name'), 'Ada', 'public stored data cannot mutate RowState');

    $row->field(name => 'Augusta');
    is($row->pending_data, {name => 'Augusta'}, 'pending data is visible by copy');
    is($row->data->{name}, 'Augusta',           'combined data prefers pending values');
    $row->discard;
    is($row->field('name'), 'Ada', 'discard clears the current-scope proposal');
};

subtest detached_results_are_immutable => sub {
    my $partial = $rows->select(
        scope   => $scope,
        source  => $artists,
        fetched => {name => 'Ada'},
    );
    ok($partial->_detached, 'projection without the primary key is detached');
    is($partial->field('name'), 'Ada', 'detached projection owns its data');
    is($partial->field('note'), undef, 'detached projection does not fetch a missing field');
    ok($partial->is_valid, 'reading a missing detached field leaves the snapshot valid');
    like(
        dies { $partial->field(name => 'changed') },
        qr/Detached row snapshots are immutable/,
        'detached projection rejects field mutation',
    );
    like(
        dies { $partial->save },
        qr/Detached row snapshots are immutable/,
        'detached projection rejects save',
    );
    like(
        dies { $partial->insert_or_save },
        qr/Detached row snapshots are immutable/,
        'detached projection rejects insert_or_save',
    );

    my $event = $rows->select(
        scope   => $scope,
        source  => $events,
        fetched => {kind => 'show', detail => 'opening'},
    );
    ok($event->_detached,       'a primary-key-less table produces detached rows');
    ok($events->unique->{kind}, 'the detached table still has an arbitrary unique constraint');
    like(
        dies { $event->update(detail => 'closed') },
        qr/Detached row snapshots are immutable/,
        'detached table row rejects writes',
    );
};

subtest snapshot_is_detached => sub {
    my $row = $rows->select(
        scope   => $scope,
        source  => $artists,
        fetched => {id => 2, name => 'Grace', note => 'copy'},
    );
    my $snapshot = $row->snapshot;

    ref_is_not($snapshot, $row, 'snapshot creates another facade');
    ok($snapshot->_detached, 'snapshot is detached');
    is($snapshot->raw_fields, {id => 2, name => 'Grace', note => 'copy'}, 'snapshot retains current raw data');
    like(
        dies { $snapshot->delete },
        qr/Detached row snapshots are immutable/,
        'snapshot rejects database mutation',
    );

    my $pending = ['independent'];
    $row->raw_field(note => $pending);
    my $pending_snapshot = $row->snapshot;
    push @$pending => 'mutated';
    is($pending_snapshot->raw_field('note'), ['independent'], 'snapshot raw values are deeply independent');
    $row->discard;

    $row->literal_field(note => q{upper('computed')});
    like(
        dies { $row->snapshot },
        qr/Cannot snapshot a row with pending SQL literal fields/,
        'snapshot rejects a proposal whose value is not known until execution',
    );
};

done_testing;
