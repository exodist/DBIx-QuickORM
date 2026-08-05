# Test origin: AI
use Test2::V0;
use DBI;
use File::Temp qw/tempdir/;

# Regression: batch introspection sweeps the permanent (sqlite_master) and
# temporary (sqlite_temp_master) catalogs separately and joins the pragma table
# functions laterally with an UNQUALIFIED table name. When a temporary table
# shadows a permanent one of the same name, SQLite resolves the unqualified
# pragma call to the temp object on BOTH sweeps. If the sweeps keyed rows by
# bare name they would pile a shadowed table's rows under one key and double
# its primary-key / unique / index / foreign-key column lists. Keying by
# (is_temp, name) keeps them separate; the temporary table (which shadows)
# wins, exactly as a query against the unqualified name would.

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;

my $dir             = tempdir(CLEANUP => 1);
my $dsn             = "dbi:SQLite:dbname=$dir/shadow.sqlite";
my $aux_file        = "$dir/attached.sqlite";
my $unicode_table   = "caf\x{e9}";
my $unicode_trigger = "d\x{e9}clencheur";

# Permanent 'foo' with a DIFFERENT shape than the temp 'foo' created per
# connection below, so we can prove the temp table's metadata is what surfaces.
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE foo (perm_id INTEGER PRIMARY KEY, perm_val TEXT)');
    $dbh->do('CREATE TABLE bar (id INTEGER PRIMARY KEY, name TEXT)');
    $dbh->do('CREATE TABLE attached_only (id INTEGER PRIMARY KEY, name TEXT)');
    $dbh->do('CREATE TABLE untimed (id INTEGER PRIMARY KEY, name TEXT, stamp TEXT)');
    $dbh->do('CREATE TABLE "MiXeD" (id INTEGER PRIMARY KEY, name TEXT)');
    $dbh->do("CREATE TABLE $unicode_table (id INTEGER PRIMARY KEY, name TEXT)");
    $dbh->do(<<'    SQL');
        CREATE TRIGGER foo_permanent_trigger AFTER UPDATE ON foo
        BEGIN
            SELECT NEW.perm_id;
        END
    SQL
    $dbh->do(<<'    SQL');
        CREATE TRIGGER untimed_update -- SQLite preserves this comment in sqlite_master.sql
        UPDATE ON untimed
        WHEN NEW.stamp = OLD.stamp
        BEGIN
            UPDATE untimed SET stamp = upper(NEW.name) WHERE id = NEW.id;
        END
    SQL
    $dbh->do(<<'    SQL');
        CREATE TRIGGER mixed_case_insert AFTER INSERT ON mixed
        BEGIN
            UPDATE mixed SET name = upper(NEW.name) WHERE id = NEW.id;
        END
    SQL
    $dbh->do(<<"    SQL");
        CREATE TRIGGER $unicode_trigger AFTER INSERT ON $unicode_table
        BEGIN
            UPDATE $unicode_table SET name = upper(NEW.name) WHERE id = NEW.id;
        END
    SQL
    $dbh->do('ATTACH DATABASE ' . $dbh->quote($aux_file) . ' AS aux');
    $dbh->do('CREATE TABLE aux.attached_only (id INTEGER PRIMARY KEY, name TEXT)');
    $dbh->disconnect;
}

# Temp tables live on the connection, so create the shadowing temp 'foo' (and
# the table it references) on every introspection connection.
my $con = DBIx::QuickORM->quick(
    connect => sub {
        my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0, AutoCommit => 1});
        $dbh->do('ATTACH DATABASE ' . $dbh->quote($aux_file) . ' AS aux');
        $dbh->do('CREATE TEMP TABLE base (bid INTEGER PRIMARY KEY)');
        $dbh->do(<<'        EOT');
            CREATE TEMP TABLE foo (
                k1     INTEGER,
                k2     INTEGER,
                ref_id INTEGER REFERENCES base(bid),
                PRIMARY KEY (k1, k2),
                UNIQUE (ref_id)
            )
        EOT
        $dbh->do(<<'        EOT');
            CREATE TEMP TRIGGER bar_temp_trigger AFTER INSERT ON main.bar
            BEGIN
                UPDATE bar SET name = upper(NEW.name) WHERE id = NEW.id;
            END
        EOT
        $dbh->do(<<'        EOT');
            CREATE TEMP TRIGGER attached_only_aux_trigger AFTER INSERT ON aux.attached_only
            BEGIN
                SELECT NEW.id;
            END
        EOT
        return $dbh;
    },
);

my $schema        = $con->schema;
my $foo           = $schema->table('foo');
my $bar           = $schema->table('bar');
my $attached_only = $schema->table('attached_only');
my $untimed       = $schema->table('untimed');
my $mixed         = $schema->table('MiXeD');
my $unicode       = $schema->table($unicode_table);

subtest temp_shadows_permanent => sub {
    ok($foo->is_temp, "the temporary 'foo' shadows the permanent one");
    is([sort $foo->column_names], [qw/k1 k2 ref_id/], "temp table's columns surface (not the permanent table's)");
    ok(!$foo->has_triggers,     'a permanent-table trigger does not contaminate the same-named temporary table');
    ok(!$foo->mutates_on_write, 'the trigger-free temporary table is not marked mutating');
};

subtest no_doubling => sub {
    is($foo->primary_key,           ['k1', 'k2'], "composite primary key has exactly its 2 columns, not doubled");
    is(scalar @{$foo->primary_key}, 2,            "primary key length is 2 (doubling would make it 4)");

    ok($foo->unique->{'ref_id'}, "UNIQUE(ref_id) recorded");
    ok($foo->unique->{'k1, k2'}, "composite primary key recorded as a unique key with its real signature");

    for my $idx (@{$foo->indexes}) {
        my %seen;
        $seen{$_}++ for @{$idx->{columns}};
        my ($dupe) = grep { $seen{$_} > 1 } keys %seen;
        ok(!$dupe, "index '$idx->{name}' has no duplicated columns")
            or diag("columns: @{$idx->{columns}}");
    }

    my @links = @{$foo->links};
    is(scalar @links,            1,          "exactly one foreign-key link (not duplicated)");
    is($links[0]->local_columns, ['ref_id'], "link local columns not doubled");
    is($links[0]->other_table,   'base',     "link points at the referenced table");
};

subtest temp_trigger_on_permanent_table => sub {
    ok(!$bar->is_temp,         'bar is the permanent target relation');
    ok($bar->has_triggers,     'a TEMP trigger targeting main.bar is discovered');
    ok($bar->mutates_on_write, 'the permanent target is conservatively mutating');

    my $row = $con->handle('bar')->insert({id => 1, name => 'mixed'});
    ok(!exists $row->stored_data->{name}, 'the submitted value is not trusted');
    is($row->field('name'), 'MIXED', 'lazy readback observes the TEMP-trigger result');
};

subtest temp_trigger_on_attached_table_does_not_contaminate_main => sub {
    ok(!$attached_only->has_triggers,     'an attached-table TEMP trigger is not associated with a same-named main table');
    ok(!$attached_only->mutates_on_write, 'the unrelated main table retains ordinary write trust');
};

subtest trigger_without_timing_clause => sub {
    ok($untimed->has_triggers,     'a trigger without an explicit timing clause is discovered');
    ok($untimed->mutates_on_write, 'its Table is conservatively mutating');

    my $row = $con->handle('untimed')->insert({id => 1, name => 'before', stamp => 'before'});
    $con->handle('untimed')->row($row)->update({name => 'mixed'});
    ok(!exists $row->stored_data->{stamp}, 'the submitted state is not trusted after the untimed trigger runs');
    is($row->field('stamp'), 'MIXED', 'lazy readback observes the untimed trigger result');
};

subtest trigger_with_unquoted_non_ascii_identifiers => sub {
    ok($unicode->has_triggers,     'a trigger with unquoted non-ASCII identifiers is discovered');
    ok($unicode->mutates_on_write, 'its Table is conservatively mutating');

    my $row = $con->handle($unicode_table)->insert({id => 1, name => 'mixed'});
    ok(!exists $row->stored_data->{name}, 'the submitted value is not trusted');
    is($row->field('name'), 'MIXED', 'lazy readback observes the non-ASCII-named trigger result');
};

subtest trigger_target_case_is_sqlite_insensitive => sub {
    ok($mixed->has_triggers,     'a differently cased trigger target is associated with its Table');
    ok($mixed->mutates_on_write, 'the mixed-case Table is conservatively mutating');

    my $row = $con->handle('MiXeD')->insert({id => 1, name => 'mixed'});
    ok(!exists $row->stored_data->{name}, 'the differently cased trigger result is not trusted');
    is($row->field('name'), 'MIXED', 'lazy readback observes the differently cased trigger result');
};

done_testing;
