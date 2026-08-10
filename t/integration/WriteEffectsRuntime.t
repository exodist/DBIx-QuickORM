# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

# Runtime behavior of direct write effects: generated/defaulted omitted fields
# are unknown until observed, while a mutating Table distrusts every submitted
# non-primary-key value independently of selection-only C<omit> metadata.

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;

my $dir = tempdir(CLEANUP => 1);

subtest generated_write_effects_lazy_readback => sub {
    my $dsn = "dbi:SQLite:dbname=$dir/gen.sqlite";
    {
        my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
        $dbh->do('CREATE TABLE gen (id INTEGER PRIMARY KEY, name TEXT, label TEXT GENERATED ALWAYS AS (\'L:\' || name) VIRTUAL)');
        $dbh->disconnect;
    }

    my $con   = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
    my $table = $con->schema->table('gen');
    ok($table->mutates_on_write,                 'a generated column makes its Table mutating');
    ok($table->column('label')->fills_on_insert, 'a generated column fills on insert');

    my $row = $con->handle('gen')->insert({name => 'x'});
    ok(!exists $row->stored_data->{name},  'a mutating Table does not trust the submitted plain value');
    ok(!exists $row->stored_data->{label}, 'the omitted generated value is not synthesized');
    is($row->field('label'), 'L:x', 'access lazily observes the database-generated value');

    $con->handle('gen')->row($row)->update({name => \'upper(name)'});
    is($row->stored_data->{name},  'X',   'the follow-up read publishes the literal-written field it observed');
    is($row->stored_data->{label}, 'L:X', 'the same trusted read observes the generated field');
};

subtest fills_on_insert_uses_final_payload_omission => sub {
    my $dsn = "dbi:SQLite:dbname=$dir/defaults.sqlite";
    {
        my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
        $dbh->do(q{CREATE TABLE defaults (id INTEGER PRIMARY KEY, name TEXT, stamp TEXT DEFAULT 'DB')});
        $dbh->disconnect;
    }

    my $con   = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
    my $table = $con->schema->table('defaults');
    my $h     = $con->handle($table);
    ok(!$table->mutates_on_write,                'a server default alone does not make the Table mutating');
    ok($table->column('stamp')->fills_on_insert, 'the real server default marks insert filling');

    my $omitted = $h->insert({id => 1, name => 'plain'});
    is($omitted->stored_data->{name}, 'plain', 'a plain submitted value stays trusted on a nonmutating Table');
    ok(!exists $omitted->stored_data->{stamp}, 'the omitted fillable field is absent until observed');
    is($omitted->field('stamp'), 'DB', 'lazy access observes the server default');

    my $conflict = $h->upsert({id => 1, name => 'changed'});
    ref_is($conflict->row_identity, $omitted->row_identity, 'upsert reuses the cached Row identity');
    ok(!exists $omitted->stored_data->{stamp}, 'an omitted fillable field is cleared when the upsert arm is unknown');
    is($omitted->field('stamp'), 'DB', 'the cleared field lazily observes the retained database value');

    my $null = $h->insert({id => 2, name => 'null', stamp => undef});
    ok(exists $null->stored_data->{stamp}, 'explicit undef counts as a supplied field');
    is($null->stored_data->{stamp}, undef, 'explicit undef is trusted as SQL NULL');

    my $supplied = $h->insert({id => 3, name => 'supplied', stamp => 'CALLER'});
    is($supplied->stored_data->{stamp}, 'CALLER', 'a supplied plain value is trusted when the Table is not mutating');

    my $pending = $h->vivify({id => 4, name => 'pending'});
    $pending->insert;
    ok(!exists $pending->stored_data->{stamp}, 'a supplied Row also leaves its omitted fillable field unknown');
    is($pending->field('stamp'), 'DB', 'the supplied Row lazily observes its server default');

    my $supplied_conflict = $h->upsert({id => 1, name => 'changed again', stamp => 'UPSERT'});
    ref_is($supplied_conflict->row_identity, $omitted->row_identity, 'the supplied upsert still reuses the cached Row identity');
    is($omitted->stored_data->{stamp}, 'UPSERT', 'a supplied plain upsert field remains trusted on a nonmutating Table');

    my $refreshed = $h->omit('stamp')->insert_and_refresh({id => 5, name => 'refreshed'});
    is($refreshed->stored_data->{stamp}, 'DB', 'insert_and_refresh returns an omitted default through trusted RETURNING');

    my $upsert_refreshed = $h->omit('stamp')->upsert_and_refresh({id => 5, name => 'upsert refreshed'});
    is($upsert_refreshed->stored_data->{stamp}, 'DB', 'upsert_and_refresh returns every field through trusted RETURNING');

    my $auto_refreshed = $h->omit('stamp')->auto_refresh->insert({id => 6, name => 'auto refreshed'});
    is($auto_refreshed->stored_data->{stamp}, 'DB', 'auto_refresh also overrides the ordinary Handle projection');
};

subtest pkless_insert_applies_stored_clear_to_detached_row => sub {
    my $dsn = "dbi:SQLite:dbname=$dir/pkless.sqlite";
    {
        my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
        $dbh->do('CREATE TABLE pkless (name TEXT)');
        $dbh->do(q{CREATE TRIGGER pkless_ins AFTER INSERT ON pkless BEGIN UPDATE pkless SET name = upper(NEW.name) WHERE rowid = NEW.rowid; END});
        $dbh->disconnect;
    }

    my $con = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
    my $row = $con->handle('pkless')->insert({name => 'mixed'});

    ok($row->_detached,                            'a result without a database identity is detached');
    ok(!exists(($row->stored_data // {})->{name}), 'the detached Row does not retain the distrusted submitted value');
    is($con->dbh->selectrow_array('SELECT name FROM pkless'), 'MIXED', 'the trigger still stores its different value');
};

my $dsn = "dbi:SQLite:dbname=$dir/vol.sqlite";
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE things (id INTEGER PRIMARY KEY, name TEXT, secret TEXT, log TEXT)');
    # AFTER triggers change columns the caller sent; lazy SELECT observes them.
    $dbh->do('CREATE TRIGGER things_ins AFTER INSERT ON things BEGIN UPDATE things SET secret = \'DB:\' || NEW.name WHERE id = NEW.id; END');
    $dbh->do('CREATE TRIGGER things_upd AFTER UPDATE OF name ON things BEGIN UPDATE things SET log = \'U:\' || NEW.name WHERE id = NEW.id; END');
    $dbh->disconnect;
}

# A declared schema (no autofill) exercises the explicit Table assertion.
db voldb => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) };
};
orm volorm => sub {
    db 'voldb';
    schema volsch => sub {
        table things => sub {
            mutates_on_write;
            column id     => sub { primary_key; affinity 'numeric' };
            column name   => sub { affinity 'string' };
            column secret => sub { affinity 'string'; omit };
            column log    => sub { affinity 'string'; omit };
        };
    };
};

subtest mutating_insert_clears_plain_values => sub {
    my $con = orm('volorm')->connect;

    my $table = $con->schema->table('things');
    ok(!defined($table->has_triggers),                   'the declared schema has no introspected trigger fact');
    ok(!$con->dialect->returning_reflects_write($table), 'explicit Table mutation makes RETURNING untrustworthy');

    my $row = $con->handle('things')->insert({name => 'alice', secret => 'SENT'});

    ok(!exists $row->stored_data->{name},   'the submitted ordinary field is cleared');
    ok(!exists $row->stored_data->{secret}, 'the submitted omitted field is cleared by the same Table rule');
    is($row->field('secret'), 'DB:alice', 'next access lazily fetches the real database value');

    my $refreshed = $con->handle('things')->insert_and_refresh({id => 11, name => 'eve', secret => 'SENT'});
    is($refreshed->stored_data->{secret}, 'DB:eve', 'insert_and_refresh reads an omitted field through the unreported trigger');

    my $forked = $con->handle('things')->forked->insert_and_refresh({id => 12, name => 'forked eve', secret => 'SENT'});
    is($forked->stored_data->{secret}, 'DB:forked eve', 'deferred insert_and_refresh reads every field during materialization');
};

subtest mutating_update_clears_non_primary_values => sub {
    my $con = orm('volorm')->connect;

    my $row = $con->handle('things')->insert({name => 'bob'});
    $row->update({name => 'bob2'});

    is([sort keys %{$row->stored_data}], ['id'],   'only primary-key state remains trusted after update');
    is($row->field('log'),               'U:bob2', 'next access lazily fetches the trigger-updated value');

    my $forked_row = $con->handle('things')->insert({id => 10, name => 'before fork'});
    my $forked     = $con->handle('things')->row($forked_row)->forked->update({name => 'after fork'});
    $forked->result;
    is([sort keys %{$forked_row->stored_data}], ['id'],         'fork completion applies the same all-non-primary-key clear');
    is($forked_row->field('log'),               'U:after fork', 'later access observes the forked trigger result');
};

done_testing;
