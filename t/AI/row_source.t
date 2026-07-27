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

package Local::SyntheticSource {
    use parent 'DBIx::QuickORM::Schema::Table';

    sub from {
        my $class = shift;
        my ($source, %params) = @_;
        return bless(
            {
                %$source,
                _local_row_source => $source,
                %params,
            },
            $class,
        );
    }

    sub row_source { $_[0]->{_local_row_source} }

    sub is_writable { 0 }
}

package main;

my $dir  = tempdir(CLEANUP => 1);
my $file = "$dir/row-source.sqlite";
my $dsn  = "dbi:SQLite:dbname=$file";

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
    $dbh->do(q{INSERT INTO items (id, name) VALUES (1, 'one'), (2, 'two')});
    $dbh->disconnect;
}

my $con        = DBIx::QuickORM->quick(credentials => {dsn => $dsn}, dedup => 1, cache => 1);
my $row_source = $con->source('items');
my $query      = Local::SyntheticSource->from($row_source);

subtest default_source_contract => sub {
    ref_is($row_source->row_source, $row_source, 'ordinary sources materialize themselves by default');
};

subtest complete_projection_uses_row_source_identity => sub {
    my $handle = $con->handle($query);
    my $sth    = $handle->_do_select;

    ref_is($sth->source,     $query,      'statement retains the structural query source');
    ref_is($sth->row_source, $row_source, 'statement carries the effective Row source explicitly');
    ok($sth->row_identity, 'complete projection authorizes identity-map placement');
    $sth->set_done;

    my $synthetic = $handle->one({id => 1});
    my $ordinary  = $con->handle($row_source)->one({id => 1});
    ref_is($synthetic->source, $row_source, 'materialized Row carries the effective source');
    ref_is($synthetic,         $ordinary,   'synthetic and ordinary reads share the RowScope identity entry');
};

subtest incomplete_projection_is_detached => sub {
    my $handle = $con->handle($query)->fields(['*']);
    my $sth    = $handle->_do_select;
    ok(!$sth->row_identity, 'opaque projection does not authorize identity placement');
    $sth->set_done;

    my $snapshot = $handle->one({id => 1});
    my $managed  = $con->handle($row_source)->one({id => 1});
    ref_is($snapshot->source, $row_source, 'detached result still carries the effective Row source');
    ok($snapshot->_detached, 'opaque result is an immutable detached snapshot');
    ref_is_not($snapshot, $managed, 'opaque result does not impersonate the canonical cached Row');
};

subtest ordinary_incomplete_projection_is_detached => sub {
    my $handle = $con->handle($row_source)->fields(['id AS id', 'name']);
    my $sth    = $handle->_do_select;
    ok(!$sth->row_identity, 'ordinary opaque projection does not authorize identity placement');
    $sth->set_done;

    my $snapshot = $handle->one({id => 1});
    my $managed  = $con->handle($row_source)->one({id => 1});
    ok($snapshot->_detached, 'ordinary opaque result is an immutable detached snapshot');
    ref_is_not(
        $snapshot->row_identity,
        $managed->row_identity,
        'a primary-key-labelled opaque output does not impersonate canonical identity',
    );
};

subtest cache_operations_use_effective_row_source => sub {
    my $handle = $con->handle($query);
    my $first  = $handle->by_id(2);
    $con->dbh->do(q{UPDATE items SET name = 'changed' WHERE id = 2});

    my $cached = $handle->by_id(2);
    ref_is(
        $cached->row_identity,
        $first->row_identity,
        'by_id through a synthetic source finds the effective Row source cache entry',
    );
    is($cached->field('name'), 'two', 'the cache hit avoids an unrequested refresh');

    $con->invalidate_rows($query, 2);
    my $fresh = $handle->by_id(2);
    ref_is_not($fresh, $cached, 'invalidation through a synthetic source retires the cached facade');
    is($fresh->field('name'), 'changed', 'the next lookup observes the database after invalidation');
};

subtest complete_projection_requires_primary_key => sub {
    like(
        dies { my $invalid = $con->handle($query)->fields(['name'])->one },
        qr/explicitly omits primary-key field 'id'/,
        'derived Row queries reject an enumerable projection missing a primary-key member',
    );

    like(
        dies { my $invalid = $con->handle($row_source)->fields(['name'])->one },
        qr/explicitly omits primary-key field 'id'/,
        'ordinary Row queries reject an enumerable projection missing a primary-key member',
    );
};

subtest non_select_operations_ignore_select_projection_identity => sub {
    my $partial = $con->handle($row_source)->fields(['name']);
    is($partial->distinct->count, 2, 'count accepts fields which omit the primary key');

    my $inserted = $partial->insert({name => 'three'});
    is($inserted->field('name'), 'three', 'insert accepts fields which omit the primary key');
    ok(defined($inserted->field('id')), 'insert materialization retains its returned primary key');

    my $upserted = $partial->upsert({id => 4, name => 'four'});
    is($upserted->field('name'), 'four', 'upsert accepts fields which omit the primary key');
    is($upserted->field('id'),   4,      'upsert materialization retains its supplied primary key');
};

done_testing;
