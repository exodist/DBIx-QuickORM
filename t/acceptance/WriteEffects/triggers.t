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
my $dsn = "dbi:SQLite:dbname=$dir/triggers.sqlite";
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE audit_log (id INTEGER PRIMARY KEY, msg TEXT)');
    $dbh->do('CREATE TABLE audited (id INTEGER PRIMARY KEY, name TEXT, rev INTEGER)');
    $dbh->do('CREATE TABLE evented (id INTEGER PRIMARY KEY, name TEXT)');
    $dbh->do(<<'    SQL');
        CREATE TRIGGER audited_bump AFTER INSERT ON audited
        BEGIN
            UPDATE audited SET rev = rev + 1 WHERE id = NEW.id;
        END
    SQL
    $dbh->do(<<'    SQL');
        CREATE TRIGGER evented_log AFTER INSERT ON evented
        BEGIN
            INSERT INTO audit_log (msg) VALUES ('inserted');
        END
    SQL
    $dbh->disconnect;
}

my $con = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
for my $name (qw/audited evented/) {
    my $table = $con->schema->table($name);
    ok($table->has_triggers,     "$name records factual trigger presence");
    ok($table->mutates_on_write, "$name is conservatively mutating as a whole Table");
}
ok(!$con->schema->table('audit_log')->mutates_on_write,             'a trigger-free ordinary Table is not mutating');
ok(!$con->schema->table('audited')->column('rev')->fills_on_insert, 'trigger detection does not guess a per-Column insert effect');

db trigger_override_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) };
};
orm trigger_override_orm => sub {
    db 'trigger_override_db';
    autofill;
    schema trigger_override_schema => sub {
        table evented => sub { mutates_on_write(0) };
    };
};

my $asserted_con = orm('trigger_override_orm')->connect;
my $asserted     = $asserted_con->schema->table('evented');
ok($asserted->has_triggers, 'the explicit false override does not erase factual trigger metadata');
is($asserted->mutates_on_write, 0, 'the explicit false override wins over trigger inference');
ok($asserted_con->dialect->returning_reflects_write($asserted), 'the assertion permits ordinary trigger-table RETURNING trust');

done_testing;
