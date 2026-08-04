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
my $dsn = "dbi:SQLite:dbname=$dir/write-effects.sqlite";
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE events (id INTEGER PRIMARY KEY, name TEXT, label TEXT GENERATED ALWAYS AS (upper(name)) VIRTUAL)');
    $dbh->do('CREATE TRIGGER events_log AFTER INSERT ON events BEGIN SELECT NEW.id; END');
    $dbh->disconnect;
}

db write_effects_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) };
};

orm write_effects_orm => sub {
    db 'write_effects_db';
    autofill;
    schema write_effects_schema => sub {
        table events => sub {
            mutates_on_write(0);
            column label => sub { fills_on_insert(0) };
        };
    };
};

my $table = orm('write_effects_orm')->connect->schema->table('events');
ok($table->has_triggers, 'trigger presence survives the declared merge as factual metadata');
is($table->mutates_on_write,                 0, 'declared false mutates_on_write overrides trigger and generated inference');
is($table->column('label')->fills_on_insert, 0, 'declared false fills_on_insert overrides generated inference');

done_testing;
