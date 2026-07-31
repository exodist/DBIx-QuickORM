# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

{

    package My::InsertTenX;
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

    sub qorm_compare {
        my ($class, $left, $right) = @_;
        no warnings 'uninitialized';
        return $left == $right;
    }
}

use DBIx::QuickORM;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/insert-deflation.sqlite";

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE tracks (track_id INTEGER PRIMARY KEY, title TEXT UNIQUE, rating INTEGER)');
    $dbh->disconnect;
}

db insert_deflation_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) };
};

orm insert_deflation_orm => sub {
    db 'insert_deflation_db';
    autofill sub { };
    schema insert_deflation_schema => sub {
        table tracks => sub {
            column track_id => sub { primary_key; affinity 'numeric' };
            column title    => sub { affinity 'string' };
            column rating   => sub { type 'My::InsertTenX' };
        };
    };
};

sub db_rating {
    my ($title) = @_;
    my $dbh     = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    my ($value) = $dbh->selectrow_array('SELECT rating FROM tracks WHERE title = ?', undef, $title);
    $dbh->disconnect;
    return $value;
}

my $con = orm('insert_deflation_orm')->connect;

subtest insert => sub {
    my $row = $con->handle('tracks')->insert({title => 'first', rating => 6});

    is($row->field('rating'),            6,  'the inserted field is immediately correct');
    is($row->raw_stored_field('rating'), 60, 'the inserted row caches the deflated value');
    is(db_rating('first'),               60, 'insert sent the deflated value');
};

subtest upsert_insert_arm => sub {
    my $row = $con->handle('tracks')->upsert({track_id => 50, title => 'second', rating => 7});

    is($row->field('rating'),            7,  'upsert insert arm leaves the field correct');
    is($row->raw_stored_field('rating'), 70, 'upsert insert arm caches the deflated value');
    is(db_rating('second'),              70, 'upsert insert arm sent the deflated value');
};

subtest upsert_update_arm => sub {
    my $row = $con->handle('tracks')->upsert({track_id => 50, title => 'second', rating => 8});

    is($row->field('rating'),            8,  'upsert update arm leaves the field correct');
    is($row->raw_stored_field('rating'), 80, 'upsert update arm caches the deflated value');
    is(db_rating('second'),              80, 'upsert update arm sent the deflated value');
};

done_testing;
