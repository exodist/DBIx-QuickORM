# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/literal-primary-key.sqlite";

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, version INTEGER)');
    $dbh->do('CREATE TABLE untrusted (id INTEGER PRIMARY KEY, name TEXT)');
    $dbh->do(<<'    SQL');
        CREATE TRIGGER untrusted_upper AFTER INSERT ON untrusted
        BEGIN
            UPDATE untrusted SET name = upper(NEW.name) WHERE id = NEW.id;
        END
    SQL
    $dbh->disconnect;
}

my $con = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $h   = $con->handle('items');

subtest trusted_returning_can_relocate_identity => sub {
    my $insert_sql = '40 + 2';
    my $inserted   = $h->insert({id => \$insert_sql, name => 'inserted', version => 1});
    is($inserted->field('id'), 42, 'insert observes the computed primary key');
    ref_is($h->by_id(42)->row_identity, $inserted->row_identity, 'insert publishes the Row under the observed identity');

    my $upsert_sql = '40 + 3';
    my $upserted   = $h->upsert({id => \$upsert_sql, name => 'upserted', version => 1});
    is($upserted->field('id'), 43, 'upsert observes the computed primary key');
    ref_is($h->by_id(43)->row_identity, $upserted->row_identity, 'upsert publishes the Row under the observed identity');

    my $row        = $h->insert({id => 1, name => 'before', version => 1});
    my $update_sql = '100 + 1';
    $h->row($row)->update({id => \$update_sql});
    is($row->field('id'), 101, 'synchronous Row update observes the computed primary key');
    ref_is($h->by_id(101)->row_identity, $row->row_identity, 'synchronous Row update relocates the cached identity');
    ok(!$h->where({id => 1})->data_only->one, 'the old database identity is gone');

    my $normalized = $h->insert({id => 6, name => 'before-normalization', version => 1});
    my $name_sql   = q{upper('normalized')};
    $h->row($normalized)->update({id => '0007', name => \$name_sql});
    is($normalized->raw_stored_field('id'), 7,            'trusted UPDATE RETURNING replaces a bound key with its normalized database value');
    is($normalized->field('name'),          'NORMALIZED', 'the companion literal assignment is returned from the same update');
    ref_is($h->by_id(7)->row_identity, $normalized->row_identity, 'the identity cache uses the normalized returned key');
};

subtest paths_without_exact_observation_reject_before_sql => sub {
    my $bulk     = $h->insert({id => 2, name => 'bulk', version => 1});
    my $bulk_sql = '200 + 2';
    like(
        dies { $h->where({id => 2})->update({id => \$bulk_sql}) },
        qr/Cannot update\(\).*cannot observe the computed key/,
        'bulk update rejects a computed primary key',
    );
    ref_is($h->by_id(2)->row_identity, $bulk->row_identity, 'bulk rejection leaves the database identity unchanged');

    my $forked     = $h->insert({id => 3, name => 'forked', version => 1});
    my $forked_sql = '300 + 3';
    like(
        dies { $h->row($forked)->forked->update({id => \$forked_sql}) },
        qr/Cannot update\(\).*cannot observe the computed key/,
        'forked Row update rejects a computed primary key',
    );
    ref_is($h->by_id(3)->row_identity, $forked->row_identity, 'forked rejection leaves the database identity unchanged');

    my $cas     = $h->insert({id => 4, name => 'cas', version => 1});
    my $cas_sql = '400 + 4';
    like(
        dies { $h->row($cas)->cas('version', {id => \$cas_sql, version => 2}) },
        qr/Cannot cas\(\).*cannot observe the computed key/,
        'CAS rejects a computed primary key',
    );
    ref_is($h->by_id(4)->row_identity, $cas->row_identity, 'CAS rejection leaves the database identity unchanged');

    my $insert_sql = '500 + 5';
    like(
        dies { $con->handle('untrusted')->insert({id => \$insert_sql, name => 'insert'}) },
        qr/Cannot insert\(\).*cannot observe the computed key/,
        'insert rejects a computed key when RETURNING is untrusted',
    );

    my $upsert_sql = '600 + 6';
    like(
        dies { $con->handle('untrusted')->upsert({id => \$upsert_sql, name => 'upsert'}) },
        qr/Cannot upsert\(\).*cannot observe the computed key/,
        'upsert rejects a computed key when RETURNING is untrusted',
    );
    is($con->handle('untrusted')->count, 0, 'rejected insert and upsert execute no SQL');
};

subtest forked_literal_clears_unobserved_result => sub {
    my $row     = $h->insert({id => 5, name => 'before', version => 1});
    my $literal = q{upper('forked')};

    {
        my $sth = $h->row($row)->forked->update({name => \$literal});
        ok($sth->DOES('DBIx::QuickORM::Role::Async'), 'forked literal update returns an asynchronous handle');
    }

    ok(!exists $row->stored_data->{name}, 'forked completion clears the unobserved literal result');
    is($row->field('name'), 'FORKED', 'later access observes the database-computed value');
};

done_testing;
