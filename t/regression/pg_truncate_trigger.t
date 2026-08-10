# Test origin: AI
use Test2::V0 '!meta', '!pass';
use lib 't/lib';

use constant HAVE_DBD_PG => eval { require DBD::Pg; 1 };

# Write-effect derivation treats a trigger it cannot classify as a write
# trigger, so every event a dialect's catalog can report must be classified.
# PostgreSQL also supports statement-level TRUNCATE triggers, which cannot
# alter a written row and must not make their Table mutating.

BEGIN {
    skip_all "DBD::Pg is required for these tests"
        unless HAVE_DBD_PG;
}

use DBIx::QuickORM;
use DBIx::QuickORM::Test qw/psql quiet_db_guard/;

my $db         = psql() or skip_all "Could not provision a PostgreSQL database";
my $db_cleanup = quiet_db_guard($db);

{
    my $dbh = $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1);

    $dbh->do('CREATE TABLE truncated (id SERIAL PRIMARY KEY, name TEXT)');
    $dbh->do('CREATE TABLE audited   (id SERIAL PRIMARY KEY, name TEXT)');
    $dbh->do(<<'    SQL');
        CREATE FUNCTION note_truncate() RETURNS trigger AS $$
        BEGIN
            RETURN NULL;
        END;
        $$ LANGUAGE plpgsql;
    SQL
    $dbh->do(<<'    SQL');
        CREATE FUNCTION note_insert() RETURNS trigger AS $$
        BEGIN
            UPDATE audited SET name = 'DB' WHERE id = NEW.id;
            RETURN NULL;
        END;
        $$ LANGUAGE plpgsql;
    SQL
    $dbh->do('CREATE TRIGGER truncated_at AFTER TRUNCATE ON truncated FOR EACH STATEMENT EXECUTE PROCEDURE note_truncate()');
    $dbh->do('CREATE TRIGGER audited_ai AFTER INSERT ON audited FOR EACH ROW EXECUTE PROCEDURE note_insert()');
    $dbh->disconnect;
}

db truncate_trigger_db => sub {
    dialect 'PostgreSQL';
    db_name 'quickdb';
    connect sub { $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1) };
};

orm truncate_trigger_orm => sub {
    db 'truncate_trigger_db';
    autofill;
};

my $con = orm('truncate_trigger_orm')->connect;

subtest a_truncate_trigger_does_not_make_its_table_mutating => sub {
    my $table = $con->schema->table('truncated');
    ok(!$table->has_triggers,     'a TRUNCATE trigger is classified and excluded from write effects');
    ok(!$table->mutates_on_write, 'the table keeps its trusted write path');

    my $row = $con->handle('truncated')->insert({name => 'kept'});
    is($row->stored_data->{name}, 'kept', 'the written value stays trusted in stored state');
};

subtest a_write_trigger_still_marks_its_table => sub {
    my $table = $con->schema->table('audited');
    ok($table->has_triggers,     'an INSERT trigger is detected');
    ok($table->mutates_on_write, 'a write trigger makes the table mutating');

    my $row = $con->handle('audited')->insert({name => 'sent'});
    ok(!exists $row->stored_data->{name}, 'the untrusted written value is cleared for lazy readback');
    is($row->field('name'), 'DB', 'later access observes what the trigger stored');
};

done_testing;
