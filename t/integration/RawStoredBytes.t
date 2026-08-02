# Test origin: AI
use Test2::V0 '!meta', '!pass';
use lib 't/lib';
use File::Temp qw/tempdir/;
use DBI ();

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
    skip_all "Cpanel::JSON::XS is required for these tests"
        unless eval { require Cpanel::JSON::XS; 1 };
}

use DBIx::QuickORM;

my $dir      = tempdir(CLEANUP => 1);
my $dsn      = "dbi:SQLite:dbname=$dir/raw_stored_bytes.sqlite";
my $original = '{"z": 1, "m": 2, "a": 3}';

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE docs (id INTEGER PRIMARY KEY, payload TEXT)');
    $dbh->do('INSERT INTO docs (id, payload) VALUES (1, ?)', undef, $original);
    $dbh->disconnect;
}

db raw_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) };
};

orm raw_orm => sub {
    db 'raw_db';
    autofill;
    schema raw_schema => sub {
        table docs => sub {
            column payload => sub { type 'DBIx::QuickORM::Type::JSON'; affinity 'string' };
        };
    };
};

my $con = orm('raw_orm')->connect;

subtest raw_bytes_survive_inflated_reads => sub {
    my $row = $con->by_id(docs => 1);

    is($row->raw_stored_field('payload'), $original,                'raw_stored_field starts with the exact database bytes');
    is($row->field('payload'),            {z => 1, m => 2, a => 3}, 'the inflated read parses the JSON');
    is($row->raw_stored_field('payload'), $original,                'the raw bytes survive an inflated read');

    $row->field('payload') for 1 .. 3;
    is($row->raw_stored_field('payload'),  $original, 'repeated inflated reads preserve the bytes');
    is($row->raw_stored_fields->{payload}, $original, 'the plural raw view preserves the bytes');
    is($row->stored_data->{payload},       $original, 'the stored view still holds the raw string');
};

done_testing;
