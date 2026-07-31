# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

{

    package My::UpdateBinary;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    sub qorm_inflate {
        my $class  = shift;
        my %params = @_;
        return defined($params{value}) ? unpack('H*', $params{value}) : undef;
    }

    sub qorm_deflate {
        my $class  = shift;
        my %params = @_;
        return defined($params{value}) ? pack('H*', $params{value}) : undef;
    }

    sub qorm_affinity { 'binary' }

    sub qorm_value_type { 'inflated' }

    sub qorm_compare {
        my ($class, $left, $right) = @_;
        return 1 unless defined($left) || defined($right);
        return 0 unless defined($left) && defined($right);
        return $left eq $right;
    }
}

{

    package My::UpdateTenX;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    sub qorm_inflate {
        my $class  = shift;
        my %params = @_;
        return defined($params{value}) ? $params{value} / 10 : undef;
    }

    sub qorm_deflate {
        my $class  = shift;
        my %params = @_;
        return defined($params{value}) ? $params{value} * 10 : undef;
    }

    sub qorm_affinity { 'numeric' }

    sub qorm_value_type { 'inflated' }

    sub qorm_compare {
        my ($class, $left, $right) = @_;
        no warnings 'uninitialized';
        return $left == $right;
    }
}

use DBIx::QuickORM;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/update-deflation.sqlite";

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE tracks (track_id INTEGER PRIMARY KEY, title TEXT, rating INTEGER, payload BLOB)');
    $dbh->do(q{INSERT INTO tracks (track_id, title, rating) VALUES (1, 'one', 60), (2, 'two', 50)});
    $dbh->disconnect;
}

db update_deflation_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) };
};

orm update_deflation_orm => sub {
    db 'update_deflation_db';
    autofill sub { };
    schema update_deflation_schema => sub {
        table tracks => sub {
            column track_id => sub { primary_key; affinity 'numeric' };
            column title    => sub { affinity 'string' };
            column rating   => sub { type 'My::UpdateTenX' };
            column payload  => sub { type 'My::UpdateBinary' };
        };
    };
};

sub connect_orm {
    return orm('update_deflation_orm')->connect;
}

sub db_rating {
    my ($id)    = @_;
    my $dbh     = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    my ($value) = $dbh->selectrow_array('SELECT rating FROM tracks WHERE track_id = ?', undef, $id);
    $dbh->disconnect;
    return $value;
}

sub db_payload {
    my ($id)    = @_;
    my $dbh     = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    my ($value) = $dbh->selectrow_array('SELECT payload FROM tracks WHERE track_id = ?', undef, $id);
    $dbh->disconnect;
    return $value;
}

subtest bound_update => sub {
    my $con = connect_orm();
    my $row = $con->by_id(tracks => 1);

    is($row->field('rating'), 6, 'the fetched value inflates');
    $row->update({rating => 7});

    is($row->field('rating'),            7,  'the updated field is immediately correct');
    is($row->raw_stored_field('rating'), 70, 'STORED holds the value sent to the database');
    is(db_rating(1),                     70, 'the database holds the deflated value');
};

subtest bulk_cached_update => sub {
    my $con = connect_orm();
    my $row = $con->by_id(tracks => 2);

    $con->handle('tracks')->where({track_id => 2})->update({rating => 9});

    is($row->field('rating'),            9,  'a cached row reflects the bulk update');
    is($row->raw_stored_field('rating'), 90, 'the bulk path caches the deflated value');
    is(db_rating(2),                     90, 'the bulk update sent the deflated value');
};

subtest bound_primary_key_update_uses_set_bind => sub {
    my $con = connect_orm();
    my $row = $con->by_id(tracks => 2);

    $con->handle('tracks')->row($row)->update({track_id => 20});

    is($row->raw_stored_field('track_id'), 20,    'the cached primary key is the new SET value');
    is(db_rating(20),                      90,    'the database row moved to the new primary key');
    is(db_rating(2),                       undef, 'the old guarded primary key no longer exists');
    ref_is(
        $con->by_id(tracks => 20)->row_identity,
        $row->row_identity,
        'the identity cache moved to the new primary key',
    );
};

subtest cas_win => sub {
    my $con = connect_orm();
    my $row = $con->by_id(tracks => 1);
    $row->update({rating => 6});

    my $result = $row->cas({rating => 6}, {rating => 4});
    ok($result, 'CAS won');
    is($row->field('rating'),            4,  'CAS leaves the inflated field correct');
    is($row->raw_stored_field('rating'), 40, 'CAS caches the deflated value');
    is(db_rating(1),                     40, 'CAS sent the deflated value');
};

subtest rollback_restores_stored => sub {
    connect_orm()->by_id(tracks => 1)->update({rating => 7});

    my $con = connect_orm();
    my $row = $con->by_id(tracks => 1);
    my $txn = $con->txn;

    $row->refresh;
    $row->update({rating => 3});
    is($row->field('rating'), 3, 'the transaction sees its update');

    $txn->rollback;
    is($row->field('rating'),            7,  'rollback restores the old inflated value');
    is($row->raw_stored_field('rating'), 70, 'rollback restores the old database-format value');
    is(db_rating(1),                     70, 'the database update rolled back');
};

subtest forked_bound_update => sub {
    my $con = connect_orm();
    my $row = $con->by_id(tracks => 1);
    $row->update({rating => 6});

    {
        my $sth = $con->handle('tracks')->row($row)->forked->update({rating => 8});
        ok($sth->DOES('DBIx::QuickORM::Role::Async'), 'forked update returns an async handle');
    }

    is($row->field('rating'),            8,  'the parent uses the value bound by the child');
    is($row->raw_stored_field('rating'), 80, 'the relayed value is not deflated twice');
    is(db_rating(1),                     80, 'the child sent the deflated value');
};

subtest forked_binary_update => sub {
    my $con = connect_orm();
    my $row = $con->by_id(tracks => 1);

    {
        my $sth = $con->handle('tracks')->row($row)->forked->update({payload => '00ff80'});
        ok($sth->DOES('DBIx::QuickORM::Role::Async'), 'forked binary update returns an async handle');
    }

    is($row->field('payload'), '00ff80', 'the parent inflates the child-bound binary value');
    is(unpack('H*', $row->raw_stored_field('payload')), '00ff80', 'the relay preserves cached binary bytes');
    is(unpack('H*', db_payload(1)),                     '00ff80', 'the child sent the binary bytes to the database');
};

subtest forked_update_without_cache => sub {
    my $definition = orm('update_deflation_orm');

    require DBIx::QuickORM::ORM;
    my $plain_orm = DBIx::QuickORM::ORM->new(
        db       => $definition->db,
        schema   => $definition->schema,
        autofill => $definition->autofill,
        dedup    => 0,
        cache    => 0,
    );
    my $con = $plain_orm->connect;
    my $row = $con->by_id(tracks => 1);

    ok(!$con->dedup, 'deduplication is disabled');
    ok(!$con->cache, 'caching is disabled');
    {
        my $sth = $con->handle('tracks')->row($row)->forked->update({rating => 9});
        ok($sth->DOES('DBIx::QuickORM::Role::Async'), 'the uncached forked update is asynchronous');
    }

    is($row->field('rating'),            9,  'the bound row is maintained without a cache');
    is($row->raw_stored_field('rating'), 90, 'the uncached row receives the child-bound value');
    is(db_rating(1),                     90, 'the uncached forked update reached the database');
};

done_testing;
