# Test origin: AI
use strict;
use warnings;

use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

use constant HAVE_DBD_DUCKDB  => eval { require DBD::DuckDB;  1 };
use constant HAVE_DBD_MARIADB => eval { require DBD::MariaDB; 1 };
use constant HAVE_DBD_MYSQL   => eval { require DBD::mysql;   1 };
use constant HAVE_DBD_PG      => eval { require DBD::Pg;      1 };
use constant HAVE_DBD_SQLITE  => eval { require DBD::SQLite;  1 };

# Views are writable sources and the database adjudicates: PostgreSQL and the
# MySQL family write a simple view natively, SQLite writes one only through an
# INSTEAD OF trigger, and DuckDB cannot write a view at all. Only the
# categorical case is preflighted; everywhere else the engine's own error is
# reported unchanged.

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless HAVE_DBD_SQLITE;
}

use lib 't/lib';
use DBIx::QuickORM;
use DBIx::QuickORM::DB;
use DBIx::QuickORM::ORM;
use DBIx::QuickORM::Schema::Autofill;
use DBIx::QuickORM::Dialect;
use DBIx::QuickORM::Dialect::PostgreSQL;
use DBIx::QuickORM::Dialect::SQLite;

{

    package Local::FailingPgTriggerCatalogDialect;
    use parent 'DBIx::QuickORM::Dialect::PostgreSQL';

    sub _query_trigger_catalog {
        my $self = shift;
        return $self->SUPER::_query_trigger_catalog('SELECT * FROM qorm_missing_trigger_catalog');
    }
}

my $dir = tempdir(CLEANUP => 1);

sub sqlite_connection {
    my ($name) = @_;
    my $dsn    = "dbi:SQLite:dbname=$dir/$name.sqlite";
    my $dbh    = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE widgets (id INTEGER PRIMARY KEY, name TEXT)');
    $dbh->do(q{INSERT INTO widgets (id, name) VALUES (1, 'original')});
    $dbh->do('CREATE VIEW plain_view AS SELECT id, name FROM widgets');
    $dbh->do('CREATE VIEW trigger_view AS SELECT id, name FROM widgets');
    $dbh->do(q{
        CREATE TRIGGER trigger_view_update INSTEAD OF UPDATE ON trigger_view
        BEGIN UPDATE widgets SET name = NEW.name WHERE id = OLD.id; END
    });
    $dbh->disconnect;
    return DBIx::QuickORM->quick(credentials => {dsn => $dsn, attrs => {PrintError => 0}});
}

# SQLite performs every write a view accepts with an INSTEAD OF trigger, so the
# statement reports the view's NEW pseudo-row and an affected-row count that says
# nothing about what the trigger stored. A declared primary key makes these views
# cachable and Row-writable, which is what exercises those paths.
my $trigger_dsn = "dbi:SQLite:dbname=$dir/trigger_views.sqlite";

sub trigger_view_dbh { DBI->connect($trigger_dsn, '', '', {RaiseError => 1, PrintError => 0}) }

{
    my $dbh = trigger_view_dbh();
    $dbh->do('CREATE TABLE parts (id INTEGER PRIMARY KEY, name TEXT)');
    $dbh->do(q{INSERT INTO parts (id, name) VALUES (1, 'original'), (2, 'original'), (3, 'original')});

    $dbh->do('CREATE VIEW keyed_view AS SELECT id, name FROM parts');
    $dbh->do(q{
        CREATE TRIGGER keyed_view_update INSTEAD OF UPDATE ON keyed_view
        BEGIN UPDATE parts SET name = NEW.name WHERE id = OLD.id; END
    });
    $dbh->do(q{
        CREATE TRIGGER keyed_view_insert INSTEAD OF INSERT ON keyed_view
        BEGIN INSERT INTO parts (id, name) VALUES (NEW.id, upper(NEW.name)); END
    });

    # The trigger lets the base table generate the key, which SQLite cannot
    # report back through the view's RETURNING clause.
    $dbh->do('CREATE VIEW generated_view AS SELECT id, name FROM parts');
    $dbh->do(q{
        CREATE TRIGGER generated_view_insert INSTEAD OF INSERT ON generated_view
        BEGIN INSERT INTO parts (name) VALUES (upper(NEW.name)); END
    });

    # The trigger stores a row this view's own filter hides, so the refresh that
    # completes an insert through it cannot find the row again.
    $dbh->do(q{CREATE VIEW filtered_view AS SELECT id, name FROM parts WHERE name NOT LIKE 'hidden%'});
    $dbh->do(q{
        CREATE TRIGGER filtered_view_insert INSTEAD OF INSERT ON filtered_view
        BEGIN INSERT INTO parts (id, name) VALUES (NEW.id, 'hidden-' || NEW.name); END
    });

    # A trigger body whose effects are opaque; Table-level trigger detection
    # deliberately does not parse assignments.
    $dbh->do('CREATE VIEW unparsed_view AS SELECT id, name FROM parts');
    $dbh->do(q{
        CREATE TRIGGER unparsed_view_update INSTEAD OF UPDATE ON unparsed_view
        BEGIN
            DELETE FROM parts WHERE id = OLD.id;
            INSERT INTO parts (id, name) VALUES (OLD.id, upper(NEW.name));
        END
    });
    $dbh->disconnect;
}

db trigger_view_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { trigger_view_dbh() };
};

orm trigger_view_orm => sub {
    db 'trigger_view_db';
    autofill sub { autoskip table => 'unparsed_view' };
    schema trigger_view_schema => sub {
        table keyed_view => sub {
            column id   => sub { primary_key; affinity 'numeric' };
            column name => sub { affinity 'string' };
        };
        table generated_view => sub {
            mutates_on_write(0);
            column id   => sub { primary_key; affinity 'numeric' };
            column name => sub { affinity 'string' };
        };
        table filtered_view => sub {
            mutates_on_write(0);
            column id   => sub { primary_key; affinity 'numeric' };
            column name => sub { affinity 'string' };
        };
    };
};

orm mutation_view_orm => sub {
    db 'trigger_view_db';
    autofill sub {
        autoskip table => 'generated_view';
    };
    schema mutation_view_schema => sub {
        table unparsed_view => sub {
            mutates_on_write;
            column id   => sub { primary_key; affinity 'numeric' };
            column name => sub { affinity 'string' };
        };
    };
};

subtest dialect_capability_grades => sub {
    is(DBIx::QuickORM::Dialect->supports_writable_views,             0,         "the base dialect is conservatively false");
    is(DBIx::QuickORM::Dialect::PostgreSQL->supports_writable_views, 'native',  "PostgreSQL writes views natively");
    is(DBIx::QuickORM::Dialect::SQLite->supports_writable_views,     'trigger', "SQLite needs an INSTEAD OF trigger");

    SKIP: {
        skip 'DBD::DuckDB is required for the DuckDB capability check' unless HAVE_DBD_DUCKDB;
        require DBIx::QuickORM::Dialect::DuckDB;
        is(DBIx::QuickORM::Dialect::DuckDB->supports_writable_views, 0, "DuckDB has no path at all");
    }

    SKIP: {
        skip 'DBD::MariaDB or DBD::mysql is required for MySQL capability checks'
            unless HAVE_DBD_MARIADB || HAVE_DBD_MYSQL;
        require DBIx::QuickORM::Dialect::MySQL;
        is(DBIx::QuickORM::Dialect::MySQL->supports_writable_views, 'native', "the MySQL family writes views natively");

        for my $flavor (qw/MariaDB Percona Community/) {
            my $class = "DBIx::QuickORM::Dialect::MySQL::$flavor";
            ok(eval "require $class; 1", "loaded $class") or next;
            is($class->supports_writable_views, 'native', "$flavor inherits native view writes");
        }
    }
};

subtest views_remain_writable_sources => sub {
    my $con = sqlite_connection('writable');
    ok($con->source('plain_view')->is_writable, "a view source is writable");
    ok($con->source('plain_view')->is_view,     "and still reports itself as a view");
};

subtest sqlite_reports_the_engine_error_for_a_plain_view => sub {
    my $con   = sqlite_connection('plain');
    my $error = dies { $con->handle('plain_view')->update({name => 'changed'}) };

    isa_ok($error, ['DBIx::QuickORM::Exception::DB']);
    like($error, qr/cannot modify plain_view because it is a view/, "SQLite's own error is reported unchanged");
    is($con->handle('widgets')->one({id => 1})->field('name'), 'original', "the underlying table is untouched");
};

subtest sqlite_writes_a_view_through_its_instead_of_trigger => sub {
    my $con = sqlite_connection('trigger');
    ok(lives { $con->handle('trigger_view')->update({name => 'through the trigger'}) }, "the trigger-backed view accepted the write")
        or note $@;
    is($con->handle('widgets')->one({id => 1})->field('name'), 'through the trigger', "the underlying table was updated");
};

subtest cas_through_a_trigger_backed_view_is_never_a_confirmed_loss => sub {
    my $con = orm('trigger_view_orm')->connect;
    my $row = $con->handle('keyed_view')->one({id => 1});
    is($row->field('name'), 'original', 'fetched the row through the view');

    my $result = $row->cas([qw/name/], {name => 'through the trigger'});
    is($result->state, 'unknown', 'a trigger-handled write cannot report a confirmed loss');
    ok($result->unknown, 'the result says so');
    ok(!$result->lost,   'and is never a loss');
    ok(!$result,         'the win is not confirmed either, so it stays boolean-false');

    is(
        trigger_view_dbh()->selectrow_array('SELECT name FROM parts WHERE id = 1'),
        'through the trigger',
        'the write landed in the base table',
    );
    is($row->field('name'), 'original', 'and Row state was left untouched');
};

subtest cas_through_a_table_still_reports_won_and_lost => sub {
    my $con = orm('trigger_view_orm')->connect;
    my $row = $con->handle('parts')->one({id => 2});

    my $won = $row->cas([qw/name/], {name => 'first'});
    is($won->state,         'won',   'an ordinary table CAS still confirms a win');
    is($row->field('name'), 'first', 'and advances the Row');

    trigger_view_dbh()->do(q{UPDATE parts SET name = 'somebody else' WHERE id = 2});
    my $lost = $row->cas([qw/name/], {name => 'second'});
    is($lost->state, 'lost', 'a stale guard is still a confirmed loss');
    is(
        trigger_view_dbh()->selectrow_array('SELECT name FROM parts WHERE id = 2'),
        'somebody else',
        'and the losing write did not land',
    );
};

subtest a_generated_key_trigger_view_insert_croaks_before_sql => sub {
    my $con    = orm('trigger_view_orm')->connect;
    my $before = $con->handle('parts')->count;

    for my $method (qw/insert insert_and_refresh/) {
        my $error = dies { $con->handle('generated_view')->$method({name => 'hello'}) };
        like(
            $error,
            qr/Cannot insert\(\) through a view without a complete primary key.*Provide plain values for 'id'/s,
            "$method through a trigger view that generates its own key croaks",
        );
        isnt(ref($error), 'DBIx::QuickORM::Exception::DB', "$method failed before reaching the database");
    }

    is($con->handle('parts')->count, $before, 'nothing was committed');
};

subtest a_supplied_key_trigger_view_insert_returns_stored_data => sub {
    my $con = orm('trigger_view_orm')->connect;

    my $refreshed = $con->handle('keyed_view')->insert_and_refresh({id => 11, name => 'hello'});
    is($refreshed->field('id'),   11,      'the returned Row carries the supplied identity');
    is($refreshed->field('name'), 'HELLO', 'and the value the trigger actually stored');
    is(
        trigger_view_dbh()->selectrow_array('SELECT name FROM parts WHERE id = 11'),
        'HELLO',
        'which is what the base table holds',
    );

    my $plain = $con->handle('keyed_view')->insert({id => 12, name => 'plain'});
    is($plain->field('id'),   12,      'a plain insert through the view returns a Row with its identity');
    is($plain->field('name'), 'PLAIN', 'a plain trigger-handled insert refreshes the value the trigger stored');
    is(
        trigger_view_dbh()->selectrow_array('SELECT name FROM parts WHERE id = 12'),
        'PLAIN',
        'and the trigger stored its transformed value',
    );
};

subtest a_literal_sql_key_trigger_view_insert_croaks_before_sql => sub {
    my $con    = orm('trigger_view_orm')->connect;
    my $before = $con->handle('parts')->count;

    my $error = dies { $con->handle('keyed_view')->insert({id => \'2 + 3', name => 'literal key'}) };
    like(
        $error,
        qr/Cannot insert\(\) through a view without a complete primary key.*Provide plain values for 'id'/s,
        'a literal-SQL primary key cannot seed the refresh, so it is rejected before SQL',
    );
    isnt(ref($error), 'DBIx::QuickORM::Exception::DB', 'the write failed before reaching the database');
    is($con->handle('parts')->count, $before, 'nothing was written');

    my $row = $con->handle('keyed_view')->insert({id => 31, name => 'plain key'});
    is($row->field('id'),            31,          'a plain supplied key still inserts through the view');
    is($con->handle('parts')->count, $before + 1, 'and really wrote one row');
};

subtest a_trigger_view_refresh_failure_rolls_the_write_back => sub {
    my $con    = orm('trigger_view_orm')->connect;
    my $before = $con->handle('parts')->count;

    like(
        dies { $con->handle('filtered_view')->insert({id => 21, name => 'x'}) },
        qr/Cannot refresh: this row no longer exists in the database/,
        'an ordinary trigger-handled insert reports the failure of its completing refresh',
    );
    is($con->handle('parts')->count, $before, 'and the write it could not confirm was rolled back');
};

subtest a_mutating_trigger_view_clears_submitted_state => sub {
    my $con;
    my $warnings = warnings { $con = orm('mutation_view_orm')->connect };
    is($warnings, [], 'opaque trigger bodies need no assignment-parser warning');

    ok($con->source('unparsed_view')->mutates_on_write, 'the explicit Table mutation marker survived view construction');

    my $row = $con->handle('unparsed_view')->one({id => 3});
    $row->update({name => 'mixed'});
    is($row->field('name'), 'MIXED', 'the next read fetched the value the trigger stored');
};

subtest duckdb_rejects_view_writes_before_sql => sub {
    skip_all "DBD::DuckDB is required for the DuckDB leg"
        unless HAVE_DBD_DUCKDB;

    require DBIx::QuickORM::Dialect::DuckDB;
    require DBIx::QuickORM::Test;
    my $db         = DBIx::QuickORM::Test::duckdb() or skip_all "Could not provision a DuckDB database";
    my $db_cleanup = DBIx::QuickORM::Test::quiet_db_guard($db);

    {
        my $dbh = $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1);
        $dbh->do('CREATE TABLE widgets (id INTEGER PRIMARY KEY, name TEXT)');
        $dbh->do(q{INSERT INTO widgets (id, name) VALUES (1, 'original')});
        $dbh->do('CREATE VIEW widget_view AS SELECT id, name FROM widgets');
        $dbh->disconnect;
    }

    my $con = DBIx::QuickORM->quick(
        connect => sub { $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1) },
    );

    for my $op (
        ['update', sub { $_[0]->handle('widget_view')->update({name => 'changed'}) }], ['delete', sub { $_[0]->handle('widget_view')->delete }],
        ['insert', sub { $_[0]->handle('widget_view')->insert({id   => 2, name => 'new'}) }]
        )
    {
        my ($name, $code) = @$op;
        my $error = dies { $code->($con) };
        like(
            $error,
            qr/Cannot use \Q$name\E\(\) through a view, the 'DuckDB' database flavor does not support writing to views/,
            "$name through a DuckDB view croaks before SQL",
        );
        isnt(ref($error), 'DBIx::QuickORM::Exception::DB', "$name failed before reaching the database");
    }

    is($con->handle('widgets')->one({id => 1})->field('name'), 'original', "the underlying table is untouched");
    is($con->handle('widgets')->count,                         1,          "and no row was inserted");
};

subtest live_postgresql_writes_a_simple_view => sub {
    skip_all "DBD::Pg is required for the live PostgreSQL leg"
        unless HAVE_DBD_PG;

    require DBIx::QuickORM::Test;
    my $db         = DBIx::QuickORM::Test::psql() or skip_all "Could not provision a PostgreSQL database";
    my $db_cleanup = DBIx::QuickORM::Test::quiet_db_guard($db);

    {
        my $dbh = $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1);
        $dbh->do('CREATE TABLE widgets (id SERIAL PRIMARY KEY, name TEXT)');
        $dbh->do(q{INSERT INTO widgets (name) VALUES ('original'), ('null original'), ('new original'), ('lost original'), ('statement original'), ('catalog original')});
        $dbh->do('CREATE VIEW widget_view AS SELECT id, name FROM widgets');
        $dbh->do('CREATE VIEW cas_null_view AS SELECT id, name FROM widgets');
        $dbh->do('CREATE VIEW cas_new_view AS SELECT id, name FROM widgets');
        $dbh->do('CREATE VIEW generated_insert_view AS SELECT id, name FROM widgets');
        $dbh->do('CREATE VIEW statement_view AS SELECT id, name FROM widgets');
        $dbh->do(q{
            CREATE FUNCTION cas_null_update() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
                UPDATE widgets SET name = NEW.name WHERE id = OLD.id;
                RETURN NULL;
            END
            $$
        });
        $dbh->do(q{
            CREATE FUNCTION cas_new_update() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
                UPDATE widgets SET name = NEW.name WHERE id = OLD.id;
                RETURN NEW;
            END
            $$
        });
        $dbh->do('CREATE TRIGGER cas_null_update INSTEAD OF UPDATE ON cas_null_view FOR EACH ROW EXECUTE FUNCTION cas_null_update()');
        $dbh->do('CREATE TRIGGER cas_new_update INSTEAD OF UPDATE ON cas_new_view FOR EACH ROW EXECUTE FUNCTION cas_new_update()');
        $dbh->do(q{
            CREATE FUNCTION generated_insert() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
                INSERT INTO widgets (name) VALUES (upper(NEW.name));
                RETURN NEW;
            END
            $$
        });
        $dbh->do('CREATE TRIGGER generated_insert INSTEAD OF INSERT ON generated_insert_view FOR EACH ROW EXECUTE FUNCTION generated_insert()');
        $dbh->do(q{
            CREATE FUNCTION statement_view_update() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
                IF FALSE THEN
                    NEW.name := NEW.name;
                END IF;
                RETURN NULL;
            END
            $$
        });
        $dbh->do('CREATE TRIGGER statement_view_update AFTER UPDATE ON statement_view FOR EACH STATEMENT EXECUTE FUNCTION statement_view_update()');
        $dbh->do('CREATE SCHEMA qorm_visible');
        $dbh->do('CREATE SCHEMA qorm_hidden');
        $dbh->do('CREATE TABLE qorm_visible.shadow_parts (id INTEGER PRIMARY KEY, name TEXT)');
        $dbh->do(q{INSERT INTO qorm_visible.shadow_parts (id, name) VALUES (1, 'visible original')});
        $dbh->do('CREATE VIEW qorm_visible.shadow_view AS SELECT id, name FROM qorm_visible.shadow_parts');
        $dbh->do('CREATE TABLE qorm_hidden.shadow_parts (id INTEGER PRIMARY KEY, name TEXT)');
        $dbh->do(q{INSERT INTO qorm_hidden.shadow_parts (id, name) VALUES (1, 'hidden original')});
        $dbh->do('CREATE VIEW qorm_hidden.shadow_view AS SELECT id, name FROM qorm_hidden.shadow_parts');
        $dbh->do(q{
            CREATE FUNCTION qorm_hidden.shadow_view_update() RETURNS trigger LANGUAGE plpgsql AS $$
            BEGIN
                UPDATE qorm_hidden.shadow_parts SET name = NEW.name WHERE id = OLD.id;
                RETURN NULL;
            END
            $$
        });
        $dbh->do('CREATE TRIGGER shadow_view_update INSTEAD OF UPDATE ON qorm_hidden.shadow_view FOR EACH ROW EXECUTE FUNCTION qorm_hidden.shadow_view_update()');
        $dbh->disconnect;
    }

    my $connect = sub {
        my $dbh = $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1, pg_bool_tf => 1);
        $dbh->do('SET search_path TO qorm_visible, qorm_hidden, public');
        return $dbh;
    };
    my $orm = DBIx::QuickORM::ORM->new(
        db       => DBIx::QuickORM::DB->new(dialect => 'DBIx::QuickORM::Dialect::PostgreSQL', db_name => 'quickdb', connect => $connect),
        autofill => DBIx::QuickORM::Schema::Autofill->new(
            hooks => {
                post_table => [
                    sub {
                        my %args  = @_;
                        my $table = $args{table};
                        my $name  = $table->{name} // '';
                        $table->{primary_key} = ['id']
                            if $name =~ m/^(?:cas_(?:null|new)_view|generated_insert_view|shadow_view|statement_view)$/;
                        $table->{mutates_on_write} = 0 if $name eq 'generated_insert_view';
                        return $table;
                    },
                ],
            },
        ),
    );
    my $con = $orm->connection;

    ok($con->source('widget_view')->is_view, "the view was introspected as a view");

    my $generated_insert = $con->source('generated_insert_view');
    ok(!$generated_insert->mutates_on_write,                              'the generated-key view carries the explicit nonmutation assertion');
    ok($con->dialect->source_write_is_trigger_handled($generated_insert), 'its known INSTEAD OF trigger still classifies the write as trigger handled');
    ok(!$con->dialect->returning_reflects_write($generated_insert),       'the INSTEAD OF pseudo-row is never trusted as final stored state');

    my $before_generated_insert = $con->handle('widgets')->count;
    my $generated_insert_error  = dies { $con->handle($generated_insert)->insert({name => 'generated'}) };
    like(
        $generated_insert_error,
        qr/Cannot insert\(\) through a view without a complete primary key.*Provide plain values for 'id'/s,
        'an INSTEAD OF trigger that generates the base identity is rejected before PostgreSQL RETURNING can publish its pseudo-key',
    );
    isnt(ref($generated_insert_error), 'DBIx::QuickORM::Exception::DB', 'the generated-key view insert failed before SQL');
    is($con->handle('widgets')->count, $before_generated_insert, 'the rejected PostgreSQL view insert wrote nothing');

    ok(lives { $con->handle('widget_view')->where({id => 1})->update({name => 'written through the view'}) }, "PostgreSQL accepted an update through the view")
        or note $@;
    my $data = $con->handle('widget_view')->data_only->one({id => 1});
    is($data->{name},                                                    'written through the view', "the write is visible when read back through the view");
    is($con->handle('widgets')->one({id => $data->{id}})->field('name'), 'written through the view', "and through the underlying table");

    my $null_row = $con->handle('cas_null_view')->one({id => 2});
    my $unknown  = $null_row->cas([qw/name/], {name => 'null landed'});
    is($unknown->state,                                                        'unknown',       'an INSTEAD OF trigger returning NULL cannot turn a landed CAS into a confirmed loss');
    is($null_row->field('name'),                                               'null original', 'an unknown result leaves Row state untouched');
    is($connect->()->selectrow_array('SELECT name FROM widgets WHERE id = 2'), 'null landed',   'the NULL-returning trigger really changed the base row');

    my $new_row = $con->handle('cas_new_view')->one({id => 3});
    my $won     = $new_row->cas([qw/name/], {name => 'new landed'});
    is($won->state,             'won',        'the same capability does not degrade a positive affected count');
    is($new_row->field('name'), 'new landed', 'a confirmed trigger-view win synchronizes the Row');

    my $lost_row = $con->handle('widgets')->one({id => 4});
    $connect->()->do(q{UPDATE widgets SET name = 'lost elsewhere' WHERE id = 4});
    my $lost = $lost_row->cas([qw/name/], {name => 'must not land'});
    is($lost->state, 'lost', 'a genuine plain-table guard miss remains a confirmed loss');

    my $shadow_source = $con->source('shadow_view');
    ok(
        $con->dialect->source_affected_count_trustworthy($shadow_source),
        'a hidden same-named trigger view does not contaminate the visible plain view',
    );
    my $shadow_row = $con->handle('shadow_view')->one({id => 1});
    $connect->()->do(q{UPDATE qorm_visible.shadow_parts SET name = 'visible elsewhere' WHERE id = 1});
    my $shadow_lost = $shadow_row->cas([qw/name/], {name => 'must not land'});
    is($shadow_lost->state, 'lost', 'a guard miss through the visible plain view stays a confirmed loss');

    ok(
        $con->dialect->source_affected_count_trustworthy($con->source('statement_view')),
        'pg_bool_tf does not turn an ordinary statement-level trigger into an INSTEAD OF trigger',
    );
    my $statement_row = $con->handle('statement_view')->one({id => 5});
    $connect->()->do(q{UPDATE widgets SET name = 'statement elsewhere' WHERE id = 5});
    my $statement_lost = $statement_row->cas([qw/name/], {name => 'must not land'});
    is($statement_lost->state, 'lost', 'a genuine guard miss with an ordinary view trigger stays a confirmed loss');

    my $failing_catalog_orm = DBIx::QuickORM::ORM->new(
        db => DBIx::QuickORM::DB->new(
            dialect => 'Local::FailingPgTriggerCatalogDialect',
            db_name => 'quickdb',
            connect => $connect,
        ),
        autofill => DBIx::QuickORM::Schema::Autofill->new(
            hooks => {
                post_table => [
                    sub {
                        my %args  = @_;
                        my $table = $args{table};
                        $table->{primary_key} = ['id']
                            if ($table->{name} // '') eq 'cas_null_view';
                        return $table;
                    },
                ],
            },
        ),
    );

    my ($catalog_result, $catalog_row);
    my $catalog_warnings = warnings {
        my $failing_catalog_con = $failing_catalog_orm->connection;
        $catalog_row    = $failing_catalog_con->handle('cas_null_view')->one({id => 6});
        $catalog_result = $catalog_row->cas([qw/name/], {name => 'catalog landed'});
    };
    ok(
        scalar(grep { m/Could not read the trigger catalog/ } @$catalog_warnings),
        'the controlled PostgreSQL catalog failure was exercised',
    );
    is($catalog_result->state,                                                 'unknown',          'unavailable trigger metadata cannot turn a landed view CAS into a confirmed loss');
    is($catalog_row->field('name'),                                            'catalog original', 'the unknown catalog-failure result leaves Row state untouched');
    is($connect->()->selectrow_array('SELECT name FROM widgets WHERE id = 6'), 'catalog landed',   'the trigger changed the base row despite the zero count');
};

subtest live_mariadb_writes_a_simple_view => sub {
    skip_all "DBD::MariaDB or DBD::mysql is required for the live MariaDB leg"
        unless HAVE_DBD_MARIADB || HAVE_DBD_MYSQL;

    require DBIx::QuickORM::Dialect::MySQL;
    require DBIx::QuickORM::Test;
    my $db         = DBIx::QuickORM::Test::mariadb() or skip_all "Could not provision a MariaDB database";
    my $db_cleanup = DBIx::QuickORM::Test::quiet_db_guard($db);

    {
        my $dbh = $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1);
        $dbh->do('CREATE TABLE widgets (id INTEGER NOT NULL AUTO_INCREMENT PRIMARY KEY, name TEXT)');
        $dbh->do(q{INSERT INTO widgets (name) VALUES ('original')});
        $dbh->do('CREATE VIEW widget_view AS SELECT id, name FROM widgets');
        $dbh->disconnect;
    }

    my $con = DBIx::QuickORM->quick(
        connect => sub { $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1) },
    );

    ok(lives { $con->handle('widget_view')->update({name => 'written through the view'}) }, "MariaDB accepted an update through the view")
        or note $@;
    my @rows = $con->handle('widget_view')->data_only->all;
    is($rows[0]->{name}, 'written through the view', "the write is visible when read back through the view");
};

# The only view-column signal the engine invents is the default (MySQL and
# MariaDB report 0 for a NOT NULL column that has none), so that one alone is
# ignored. An ON UPDATE clause MySQL reports through a view is the engine's own
# report about the view, and the column must be re-read after a write.
subtest live_mysql_marks_an_on_update_column_through_a_view => sub {
    skip_all "DBD::mysql or DBD::MariaDB is required for the live MySQL-family leg"
        unless HAVE_DBD_MYSQL || HAVE_DBD_MARIADB;

    require DBIx::QuickORM::Dialect::MySQL;
    require DBIx::QuickORM::Test;

    # QuickDB boots whichever server binary PATH offers first; prefer a
    # MySQL Community install when one is available locally.
    my ($install) = grep { -x "$_/bin/mysqld" } reverse sort glob("$ENV{HOME}/dbs/mysql-*");
    local $ENV{PATH} = $install ? "$install/bin:$ENV{PATH}" : $ENV{PATH};

    my $db         = DBIx::QuickORM::Test::mysqlcom() or skip_all "Could not provision a MySQL Community database";
    my $db_cleanup = DBIx::QuickORM::Test::quiet_db_guard($db);
    my $connect    = sub { $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1) };

    my $view_extra;
    {
        my $dbh = $connect->();
        $dbh->do('CREATE TABLE stamps (id INTEGER NOT NULL AUTO_INCREMENT PRIMARY KEY, name VARCHAR(32), ts TIMESTAMP(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6) ON UPDATE CURRENT_TIMESTAMP(6))');
        $dbh->do('CREATE VIEW stamp_view AS SELECT id, name, ts FROM stamps');
        $dbh->do(q{INSERT INTO stamps (name) VALUES ('first')});
        ($view_extra) = $dbh->selectrow_array(
            'SELECT extra FROM information_schema.columns WHERE table_schema = ? AND table_name = ? AND column_name = ?',
            undef, 'quickdb', 'stamp_view', 'ts',
        );
        $dbh->disconnect;
    }

    skip_all "This server does not report a view column's ON UPDATE clause"
        unless ($view_extra // '') =~ m/\bon update\b/i;

    my $orm = DBIx::QuickORM::ORM->new(
        db       => DBIx::QuickORM::DB->new(dialect => 'DBIx::QuickORM::Dialect::MySQL', db_name => 'quickdb', connect => $connect),
        autofill => DBIx::QuickORM::Schema::Autofill->new(
            hooks => {
                # A view carries no key of its own, and a declared one is what
                # makes it Row-readable.
                post_table => [
                    sub {
                        my %args  = @_;
                        my $table = $args{table};
                        $table->{primary_key} = ['id'] if ($table->{name} // '') eq 'stamp_view';
                        return $table;
                    },
                ],
            },
        ),
    );

    my $con  = $orm->connection;
    my $view = $con->source('stamp_view');
    ok($con->source('stamps')->mutates_on_write, "the base table's on-update column makes its Table mutating");
    ok($view->mutates_on_write,                  'the view reports the same database-side on-update behavior');
    ok(!$view->column('id')->fills_on_insert,    'the default invented through the view does not imply insert filling');

    my $row    = $con->handle('stamp_view')->one({id => 1});
    my $before = $row->field('ts');
    $row->update({name => 'second'});

    my ($stored) = $connect->()->selectrow_array('SELECT ts FROM stamps WHERE id = 1');
    isnt($stored, $before, "the update really moved the timestamp");
    is($row->field('ts'), $stored, "and the next read through the view fetched the value the database stored");
};

done_testing;
