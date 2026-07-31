# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;
use lib 't/lib';

use constant HAVE_DBD_PG     => eval { require DBD::Pg;     1 };
use constant HAVE_DBD_SQLITE => eval { require DBD::SQLite; 1 };

# A relation or column literally named "0" is legal quoted DDL in every
# supported flavor, and a Schema key of "0" is legal, so introspection,
# declaration, and the SQL producers must all test names for defined-ness
# rather than truth.

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless HAVE_DBD_SQLITE;
}

use DBIx::QuickORM;

sub sqlite_dsn {
    my $dir = tempdir(CLEANUP => 1);
    my $dsn = "dbi:SQLite:dbname=$dir/zero.sqlite";
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE "0" (id INTEGER PRIMARY KEY, v TEXT)');
    $dbh->do('CREATE TABLE csv (id INTEGER PRIMARY KEY, "0" TEXT, other TEXT)');
    $dbh->do(q{INSERT INTO "0" (id, v) VALUES (1, 'zero-table')});
    $dbh->do(q{INSERT INTO csv (id, "0", other) VALUES (1, 'zero-column', 'plain')});
    $dbh->disconnect;
    return $dsn;
}

subtest introspection => sub {
    my $con = DBIx::QuickORM->quick(credentials => {dsn => sqlite_dsn()});

    is([sort map { $_->name } $con->schema->tables], ['0', 'csv'], "the relation named '0' is a Schema key");

    my $table = $con->source('0');
    is($table->name,    '0', "source('0') resolves the falsey Schema key");
    is($table->db_name, '0', "the physical relation name survives introspection");

    my $row = $con->one(source => '0', where => {id => 1});
    is($row->field('v'), 'zero-table', "rows read from the relation named '0'");

    my $csv = $con->one(csv => {id => 1});
    is($csv->field('0'), 'zero-column', "a column named '0' is introspected and readable");

    $csv->field('0' => 'updated');
    $csv->save;
    is($con->one(csv => {id => 1})->field('0'), 'updated', "a column named '0' is writable");

    my $inserted = $con->insert(csv => {id => 2, '0' => 'inserted'});
    is($inserted->field('0'), 'inserted', "a column named '0' round-trips through insert");
};

subtest restricted_and_explicit_loading => sub {
    my $dsn = sqlite_dsn();

    my $only = DBIx::QuickORM->quick(credentials => {dsn => $dsn}, only_tables => ['0']);
    is([map { $_->name } $only->schema->tables],                  ['0'],        "only_tables selects the relation named '0'");
    is($only->one(source => '0', where => {id => 1})->field('v'), 'zero-table', "the restricted schema can read it");

    my $con    = DBIx::QuickORM->quick(credentials => {dsn => $dsn}, only_tables => ['csv']);
    my @loaded = $con->load_tables('0');
    is([map { $_->name } @loaded], ['0'], "load_tables('0') loads the relation by its exact name");
    ok($con->schema->maybe_table('0'), "the loaded relation is installed under Schema key '0'");
};

subtest autorow => sub {
    my $con = DBIx::QuickORM->quick(credentials => {dsn => sqlite_dsn()}, autorow => 'DBIx::QuickORM::Test::Zero');

    my $row = $con->one(source => '0', where => {id => 1});
    is(ref($row), 'DBIx::QuickORM::Test::Zero::0', "autorow derives a usable class for the relation named '0'");
    is($row->v,   'zero-table',                    "generated accessors work on that class");

    my $csv = $con->one(csv => {id => 1});
    is($csv->field('0'), 'zero-column', "a column named '0' remains readable through field()");
    ok(!$csv->can('0'), "no accessor is generated for a column whose name is not a legal method name");
};

subtest declaration => sub {
    schema falsey_names => sub {
        table '0' => sub {
            column id => sub { primary_key; affinity 'numeric'; type \'INTEGER'; };
            column '0' => sub { affinity 'string'; type \'TEXT'; };
        };
    };

    my $schema = schema('falsey_names');
    my $table  = $schema->table('0');
    ok($table, "a table named '0' can be declared") or return;
    is($table->name,                '0',         "the declared table keeps its name");
    is([sort $table->column_names], ['0', 'id'], "a column named '0' can be declared");
};

subtest dsl_variant_named_zero => sub {
    my $id_column  = sub { primary_key; affinity 'numeric' };
    my $one_table  = sub { column id => $id_column };
    my $one_schema = sub { table t   => $one_table };

    orm zero_variant => sub {
        db zero_variant_db => sub { dialect 'SQLite'; db_name 'main'; };
        schema zero_variant_base => $one_schema;
        on_connect 'PRAGMA base_entry = 1';

        alt 0 => sub {
            schema zero_variant_alt => $one_schema;
            on_connect 'PRAGMA zero_entry = 1';
        };

        alt other => sub {
            schema zero_variant_other => $one_schema;
        };
    };

    is(orm('zero_variant')->schema->name,       'zero_variant_base',  "the base definition compiles without a variant");
    is(orm('zero_variant:other')->schema->name, 'zero_variant_other', "a truthy variant is selected by name");
    is(orm('zero_variant:0')->schema->name,     'zero_variant_alt',   "the variant named '0' is selected instead of the base");

    is(
        orm('zero_variant:0')->on_connect,
        ['PRAGMA base_entry = 1', 'PRAGMA zero_entry = 1'],
        "the variant named '0' concatenates its ordered hooks onto the base's",
    );

    like(
        dies { orm('zero_variant:nope') },
        qr/'nope' is not a defined ORM variant for 'zero_variant'/,
        "an unknown truthy variant is still rejected",
    );

    db no_zero_variant => sub { dialect 'SQLite'; db_name 'main'; };
    like(
        dies { db('no_zero_variant:0') },
        qr/'0' is not a defined DB variant for 'no_zero_variant'/,
        "selecting an undeclared variant named '0' is rejected instead of silently returning the base",
    );
};

subtest producers_returning_a_falsey_field => sub {
    my $con = DBIx::QuickORM->quick(credentials => {dsn => sqlite_dsn()});

    for my $name (qw/Internal SQLAbstractPlus SQLAbstract/) {
        my $handle  = $con->handle('csv')->sql_builder($name);
        my $builder = $handle->sql_builder;

        my $insert = $builder->qorm_insert(source => $handle->source, insert => {id => 3}, returning => '0');
        like($insert->{statement}, qr/RETURNING\s+"0"/, "$name renders RETURNING for a field named '0' on insert");

        my $update = $builder->qorm_update(source => $handle->source, update => {'0' => 'x'}, where => {id => 1}, returning => '0');
        like($update->{statement}, qr/RETURNING\s+"0"/, "$name renders RETURNING for a field named '0' on update");

        my $delete = $builder->qorm_delete(source => $handle->source, where => {id => 1}, returning => '0');
        like($delete->{statement}, qr/RETURNING\s+"0"/, "$name renders RETURNING for a field named '0' on delete");

        my $select = $builder->qorm_select(source => $handle->source, fields => '0', where => {id => 1});
        like($select->{statement}, qr/SELECT\s+"0"\s+FROM/, "$name selects a lone field named '0' given as a string");

        like(
            dies { $builder->qorm_select(source => $handle->source, fields => '', where => {id => 1}) },
            qr/'fields' is required/,
            "$name still rejects an empty field specification",
        );
    }
};

subtest producers_naming_a_falsey_relation => sub {
    my $con = DBIx::QuickORM->quick(credentials => {dsn => sqlite_dsn()});

    for my $name (qw/Internal SQLAbstractPlus SQLAbstract LiteralSQL/) {
        my $handle  = $con->handle(source => '0')->sql_builder($name);
        my $builder = $handle->sql_builder;
        my $where   = $name eq 'LiteralSQL' ? ['id = ?', 1] : {id => 1};

        my $select = $builder->qorm_select(source => $handle->source, fields => ['id'], where => $where);
        like($select->{statement}, qr/FROM\s+"0"/, "$name selects from the relation named '0'");

        my $insert = $builder->qorm_insert(source => $handle->source, insert => {id => 5});
        like($insert->{statement}, qr/INTO\s+"0"/, "$name inserts into the relation named '0'");

        my $update = $builder->qorm_update(source => $handle->source, update => {v => 'x'}, where => $where);
        like($update->{statement}, qr/UPDATE\s+"0"\s+SET/, "$name names the relation in an UPDATE");

        my $delete = $builder->qorm_delete(source => $handle->source, where => $where);
        like($delete->{statement}, qr/FROM\s+"0"/, "$name deletes from the relation named '0'");
    }
};

subtest omitting_a_column_named_zero => sub {
    my $con = DBIx::QuickORM->quick(credentials => {dsn => sqlite_dsn()});

    my $selected = sub {
        my ($handle) = @_;
        return join(',', sort keys %{$handle->where({id => 1})->one->stored_data});
    };

    is($selected->($con->handle('csv')),                     '0,id,other', "every column is selected by default");
    is($selected->($con->handle('csv', omit => '0')),        'id,other',   "a plain-string 'omit' omits the column named '0'");
    is($selected->($con->handle('csv', omit => 0)),          'id,other',   "the number zero names the same column");
    is($selected->($con->handle('csv', omit => ['0'])),      'id,other',   "the arrayref form agrees");
    is($selected->($con->handle('csv', omit => {'0' => 1})), 'id,other',   "the hashref form agrees");
    is($selected->($con->handle('csv')->omit('0')),          'id,other',   "the accumulating form agrees");

    my $handle = $con->handle('csv', omit => '0');
    is($handle->omit,                       {'0' => 1}, "the constructor stores a canonical instruction hash, not the raw scalar");
    is($selected->($handle->omit('other')), 'id',       "a later omit accumulates onto it instead of failing internally");

    like(
        dies { $con->handle('csv', omit => '') },
        qr/empty string is not a valid 'omit' field name/,
        "an empty-string omit name is rejected instead of silently doing nothing",
    );
    like(
        dies { my $clone = $con->handle('csv')->omit('') },
        qr/empty string is not a valid 'omit' field name/,
        "the accumulating form rejects it as well",
    );
};

subtest live_postgresql => sub {
    skip_all "DBD::Pg is required for the live server leg"
        unless HAVE_DBD_PG;

    require DBIx::QuickORM::Test;
    my $db         = DBIx::QuickORM::Test::psql() or skip_all "Could not provision a PostgreSQL database";
    my $db_cleanup = DBIx::QuickORM::Test::quiet_db_guard($db);

    {
        my $dbh = $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1);
        $dbh->do('CREATE TABLE "0" (id SERIAL PRIMARY KEY, "0" TEXT)');
        $dbh->do(q{INSERT INTO "0" ("0") VALUES ('zero')});
        $dbh->disconnect;
    }

    my $con = DBIx::QuickORM->quick(
        connect => sub { $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1) },
    );

    my $table = $con->source('0');
    ok($table, "PostgreSQL introspected the relation named '0'") or return;
    is([sort $table->column_names], ['0', 'id'], "its column named '0' was introspected");

    my $row = $con->one(source => '0', where => {'0' => 'zero'});
    is($row->field('0'), 'zero', "a live PostgreSQL row reads through the column named '0'");

    $row->field('0' => 'updated');
    $row->save;
    is($con->one(source => '0', where => {id => $row->field('id')})->field('0'), 'updated', "and writes through it");
};

done_testing;
