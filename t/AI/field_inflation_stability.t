use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
    skip_all "Cpanel::JSON::XS is required for these tests"
        unless eval { require Cpanel::JSON::XS; 1 };
}

{

    package My::StableTenX;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    our $COMPARES = 0;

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
        $COMPARES++;
        no warnings 'uninitialized';
        return $left == $right;
    }
}

use DBIx::QuickORM;
use DBIx::QuickORM::Connection::RowData qw/STORED/;

my $dir      = tempdir(CLEANUP => 1);
my $dsn      = "dbi:SQLite:dbname=$dir/field-stability.sqlite";
my $raw_json = '{"z": 1, "a": 2}';

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, rating INTEGER, meta TEXT)');
    $dbh->do('INSERT INTO items (id, rating, meta) VALUES (1, 60, ?)', undef, $raw_json);
    $dbh->disconnect;
}

db field_stability_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) };
};

orm field_stability_orm => sub {
    db 'field_stability_db';
    autofill sub { };
    schema field_stability_schema => sub {
        table items => sub {
            column id     => sub { primary_key; affinity 'numeric' };
            column rating => sub { type 'My::StableTenX' };
            column meta   => sub { type 'DBIx::QuickORM::Type::JSON'; affinity 'string' };
        };
    };
};

my $con = orm('field_stability_orm')->connect;
my $row = $con->by_id(items => 1);

subtest base_merge_compares_only_observed_fields => sub {
    my $fresh = orm('field_stability_orm')->connect->by_id(items => 1);

    $My::StableTenX::COMPARES = 0;
    $fresh->row_data_obj->change_state({STORED() => {id => 1, rating => 60, meta => $raw_json}});
    is($My::StableTenX::COMPARES, 0, 'an unobserved base merge performs no typed comparisons');

    $fresh->field('rating');
    $My::StableTenX::COMPARES = 0;
    $fresh->row_data_obj->change_state({STORED() => {id => 1, rating => 60, meta => $raw_json}});
    is($My::StableTenX::COMPARES, 1, 'a base merge compares the field with a cached inflation');
};

subtest repeated_stored_reads_are_stable => sub {
    is($row->field('rating'),            6,  'the first read inflates the database value');
    is($row->field('rating'),            6,  'the second read does not re-inflate the result');
    is($row->field('rating'),            6,  'later reads remain stable');
    is($row->raw_stored_field('rating'), 60, 'inflated reads do not change STORED');
};

subtest pending_reads_preserve_caller_format => sub {
    $row->field(rating => 8);

    is($row->field('rating'),             8,  'a pending value reads back as staged');
    is($row->field('rating'),             8,  'repeated reads do not mutate the pending views');
    is($row->pending_field('rating'),     8,  'the pending inflated cache retains caller format');
    is($row->raw_pending_field('rating'), 80, 'the pending raw view was deflated when staged');
    is($row->raw_field('rating'),         80, 'the combined raw reader prefers pending raw data');
    is($row->raw_stored_field('rating'),  60, 'staging does not change STORED');

    $row->save;
    is($row->field('rating'),            8,  'the saved value remains correct');
    is($row->raw_stored_field('rating'), 80, 'save places database format in STORED');
};

subtest inflated_reference_does_not_replace_raw_bytes => sub {
    is($row->raw_stored_field('meta'), $raw_json,        'STORED starts with the exact JSON bytes');
    is($row->field('meta'),            {z => 1, a => 2}, 'the field reader inflates JSON');
    is($row->raw_stored_field('meta'), $raw_json,        'the inflated view leaves the raw bytes intact');
};

done_testing;
