# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBI;
use DBIx::QuickORM ();

my $connect = sub {
    my $dbh = DBI->connect('dbi:SQLite:dbname=:memory:', '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE people (id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
    return $dbh;
};
my $connection = DBIx::QuickORM->quick(connect => $connect, dialect => 'SQLite');
my $row        = $connection->handle('people')->insert({name => 'Ada'});

isa_ok($row, ['DBIx::QuickORM::Row'], 'insert materializes a canonical Row facade');
ok($row->in_storage, 'inserted row has confirmed stored state');
is($row->stored_data,         {id => 1, name => 'Ada'}, 'row exposes a copied stored view');
is($row->primary_key_hashref, {id => 1},                'row derives its raw primary-key coordinate');

my $clone = $row->clone;
ref_is_not($clone, $row, 'clone creates an independent Row proposal');
ok(!$clone->in_storage, 'clone omits stored identity and is ready for a new insert');
is($clone->pending_data, {name => 'Ada'}, 'clone carries non-key data as a pending proposal');
$clone->field(name => 'Augusta');
is($clone->field('name'), 'Augusta', 'clone can change its pending proposal');
is($row->field('name'),   'Ada',     'clone mutation does not affect the stored source row');

my $snapshot = $row->snapshot;
ok($snapshot->_detached, 'snapshot is detached from canonical identity management');
like(dies { $snapshot->field(name => 'changed') }, qr/Detached row snapshots are immutable/, 'detached snapshot rejects mutation');

done_testing;
