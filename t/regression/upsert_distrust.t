# Test origin: AI
use Test2::V0 '!meta', '!pass';
use lib 't/lib';
use File::Temp qw/tempdir/;
use DBI ();
use DBIx::QuickORM;

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/upsert_distrust.sqlite";
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE docs (id INTEGER PRIMARY KEY, name TEXT, guard TEXT)');
    $dbh->do('CREATE TRIGGER docs_upd AFTER UPDATE OF name ON docs ' . 'BEGIN UPDATE docs SET guard = \'DB:\' || NEW.name WHERE id = NEW.id; END');
    $dbh->disconnect;
}

db ud_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) };
};
orm ud_orm => sub {
    db 'ud_db';
    autofill;
    schema ud_schema => sub {
        table docs => sub {
            column guard => sub { volatile };
        };
    };
};

my $con = orm('ud_orm')->connect;

subtest volatile_conflict_distrusted => sub {
    my $row = $con->handle('docs')->insert({id => 1, name => 'v0', guard => 'old'});
    is($row->field('guard'), 'old', "the retained row starts with the caller-sent guard");

    my $upserted = $con->handle('docs')->upsert({id => 1, name => 'v1'});
    ref_is($upserted->row_identity, $row->row_identity, "the upsert reused the retained Row identity");
    is($row->field('name'),  'v1',    "the upsert change landed on the reused row");
    is($row->field('guard'), 'DB:v1', "the trigger-updated volatile column re-fetches fresh");
    is(
        $con->dbh->selectrow_arrayref('SELECT guard FROM docs WHERE id = 1')->[0],
        'DB:v1',
        "the database holds the trigger-computed guard",
    );
};

subtest fresh_insert_unaffected => sub {
    my $row = $con->handle('docs')->upsert({id => 2, name => 'n0', guard => 'g0'});
    is($row->field('name'), 'n0', "a fresh upsert inserts its row");
    is(
        $con->dbh->selectrow_arrayref('SELECT guard FROM docs WHERE id = 2')->[0],
        'g0',
        "the fresh insert stored the caller's guard unchanged",
    );
};

subtest forked_conflict_threads_distrust => sub {
    my $row = $con->handle('docs')->insert({id => 3, name => 'f0', guard => 'old'});
    is($row->field('guard'), 'old', "the retained row starts with its old guard");

    my $upserted = $con->handle('docs')->forked->upsert({id => 3, name => 'f1'});
    isa_ok($upserted, ['DBIx::QuickORM::Row::Async'], "the forked upsert returned an asynchronous row");
    is($upserted->field('name'), 'f1', "the forked upsert materialized its conflict result");
    ref_is($upserted->row_identity, $row->row_identity, "materialization reused the retained Row identity");
    is($row->field('guard'), 'DB:f1', "the asynchronous state path cleared and re-fetched the volatile field");
};

done_testing;
