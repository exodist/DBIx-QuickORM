# Test origin: AI
use Test2::V0 '!meta', '!pass';

use DBI;
use File::Temp qw/tempdir/;

use constant HAVE_DBD_DUCKDB  => eval { require DBD::DuckDB;  1 };
use constant HAVE_DBD_MARIADB => eval { require DBD::MariaDB; 1 };
use constant HAVE_DBD_MYSQL   => eval { require DBD::mysql;   1 };
use constant HAVE_DBD_PG      => eval { require DBD::Pg;      1 };
use constant HAVE_DBD_SQLITE  => eval { require DBD::SQLite;  1 };

# Every dialect's relation catalog reports a normalized relation type ('table'
# or 'view'), which is what catalog-entry matching compares. When a flavor
# reported its own vocabulary instead, a vanished temporary relation's catalog
# fact was never forgotten on reconnect (breaking load_all for the life of the
# Connection and reporting the dead name as merely unloaded), and every unload
# appended a second catalog entry for the same relation.

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless HAVE_DBD_SQLITE;
}

use lib 't/lib';
use DBIx::QuickORM::DB;
use DBIx::QuickORM::Dialect::PostgreSQL;
use DBIx::QuickORM::Dialect::SQLite;
use DBIx::QuickORM::ORM;
use DBIx::QuickORM::Schema::Autofill;

my $dir = tempdir(CLEANUP => 1);

sub catalog_entries {
    my ($con, $db_name) = @_;
    return @{$con->schema->table_catalog->{$db_name} // []};
}

sub restricted_connection {
    my (%params) = @_;

    my $connects = 0;
    my $db       = DBIx::QuickORM::DB->new(
        dialect => $params{dialect},
        db_name => $params{db_name},
        connect => sub {
            my $dbh = $params{connect}->();

            # Only the first session creates the temporary relation, so it is
            # genuinely gone after a reconnect.
            $dbh->do($params{temp_ddl}) if $params{temp_ddl} && !$connects++;
            return $dbh;
        },
    );

    return DBIx::QuickORM::ORM->new(
        db          => $db,
        autofill    => DBIx::QuickORM::Schema::Autofill->new,
        only_tables => ['posts'],
    )->connection;
}

sub check_vanished_temporary_relation {
    my (%params) = @_;
    my $name     = $params{temp_name} // 'ephemeral';
    my $type     = $params{temp_type} // 'table';
    my $con      = restricted_connection(%params);

    ok($con->load_tables($name), "loaded the connect-time temporary relation '$name'");

    my @entries = catalog_entries($con, $name);
    is(scalar(@entries),    1,     "the temporary relation has exactly one catalog entry");
    is($entries[0]->{type}, $type, 'the catalog reports the normalized relation type');
    ok($entries[0]->{is_temp}, 'and marks it temporary');
    is($con->source($name)->is_view ? 'view' : 'table', $type, 'the schema builds the matching relation class');

    $con->reconnect;

    is(scalar(catalog_entries($con, $name)), 0, 'reconnect forgot the vanished temporary relation');
    ok(!$con->schema->table_is_deferred($name), 'the dead name is not reported as known-but-unloaded');
    like(
        dies { $con->source($name) },
        qr/Could not find the '\Q$name\E' table in the schema/,
        'the dead name is reported as genuinely unknown',
    );
    ok(lives { $con->load_all }, 'load_all still completes after reconnect') or note $@;
}

# A temporary relation that was never loaded exists only as a catalog fact. When
# a stale fact survives the reconnect the dead name is reported as merely
# unloaded, and the load that diagnostic recommends then denies the relation
# exists -- permanently, since unloading never forgets a catalog fact.
sub check_never_loaded_temporary_relation {
    my (%params) = @_;
    my $name     = $params{temp_name} // 'ephemeral';
    my $con      = restricted_connection(%params);

    is(scalar(catalog_entries($con, $name)), 1, 'the never-loaded temporary relation is cataloged');

    $con->reconnect;

    is(scalar(catalog_entries($con, $name)), 0, 'reconnect forgot the never-loaded temporary relation');
    ok(!$con->schema->table_is_deferred($name), 'the dead name is not reported as known-but-unloaded');
    ok(lives { $con->load_all },                'load_all still completes after reconnect') or note $@;
}

sub check_unload_does_not_grow_the_catalog {
    my (%params) = @_;
    my $con = restricted_connection(%params);

    for my $case (['users', 'table'], ['user_view', 'view']) {
        my ($name, $type) = @$case;

        my @before = catalog_entries($con, $name);
        is(scalar(@before),    1,     "$name has one catalog entry before loading");
        is($before[0]->{type}, $type, "$name is cataloged as a '$type'");

        $con->load_tables($name);
        $con->unload_tables($name);
        is(scalar(catalog_entries($con, $name)), 1, "unloading $name did not append a duplicate catalog entry");
    }
}

subtest sqlite => sub {
    my $file    = "$dir/catalog.sqlite";
    my $dsn     = "dbi:SQLite:dbname=$file";
    my $connect = sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) };

    {
        my $dbh = $connect->();
        $dbh->do('CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT)');
        $dbh->do('CREATE TABLE posts (id INTEGER PRIMARY KEY, body TEXT)');
        $dbh->do('CREATE VIEW user_view AS SELECT id, name FROM users');
        $dbh->disconnect;
    }

    my %params = (
        dialect  => 'DBIx::QuickORM::Dialect::SQLite',
        db_name  => $file,
        connect  => $connect,
        temp_ddl => 'CREATE TEMP TABLE ephemeral (id INTEGER PRIMARY KEY)',
    );

    check_vanished_temporary_relation(%params);
    check_unload_does_not_grow_the_catalog(%params);

    my %view = (%params, temp_name => 'ephemeral_view', temp_type => 'view', temp_ddl => 'CREATE TEMP VIEW ephemeral_view AS SELECT id FROM posts');
    check_vanished_temporary_relation(%view);
    check_never_loaded_temporary_relation(%view);
};

subtest postgresql => sub {
    skip_all 'DBD::Pg is required for the live PostgreSQL leg'
        unless HAVE_DBD_PG;

    require DBIx::QuickORM::Test;
    my $db         = DBIx::QuickORM::Test::psql() or skip_all 'Could not provision a PostgreSQL database';
    my $db_cleanup = DBIx::QuickORM::Test::quiet_db_guard($db);

    my $connect = sub { $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1) };

    {
        my $dbh = $connect->();
        $dbh->do('CREATE TABLE users (id SERIAL PRIMARY KEY, name TEXT)');
        $dbh->do('CREATE TABLE posts (id SERIAL PRIMARY KEY, body TEXT)');
        $dbh->do('CREATE VIEW user_view AS SELECT id, name FROM users');
        $dbh->disconnect;
    }

    my %params = (
        dialect  => 'DBIx::QuickORM::Dialect::PostgreSQL',
        db_name  => 'quickdb',
        connect  => $connect,
        temp_ddl => 'CREATE TEMP TABLE ephemeral (id SERIAL PRIMARY KEY)',
    );

    check_vanished_temporary_relation(%params);
    check_unload_does_not_grow_the_catalog(%params);

    my %view = (%params, temp_name => 'ephemeral_view', temp_type => 'view', temp_ddl => 'CREATE TEMP VIEW ephemeral_view AS SELECT id FROM posts');
    check_vanished_temporary_relation(%view);
    check_never_loaded_temporary_relation(%view);
};

subtest duckdb => sub {
    skip_all 'DBD::DuckDB is required for the live DuckDB leg'
        unless HAVE_DBD_DUCKDB;

    require DBIx::QuickORM::Dialect::DuckDB;
    require DBIx::QuickORM::Test;
    my $db         = DBIx::QuickORM::Test::duckdb() or skip_all 'Could not provision a DuckDB database';
    my $db_cleanup = DBIx::QuickORM::Test::quiet_db_guard($db);

    my $connect = sub { $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1) };

    {
        my $dbh = $connect->();
        $dbh->do('CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT)');
        $dbh->do('CREATE TABLE posts (id INTEGER PRIMARY KEY, body TEXT)');
        $dbh->do('CREATE VIEW user_view AS SELECT id, name FROM users');
        $dbh->disconnect;
    }

    my %params = (
        dialect  => 'DBIx::QuickORM::Dialect::DuckDB',
        db_name  => 'quickdb',
        connect  => $connect,
        temp_ddl => 'CREATE TEMP TABLE ephemeral (id INTEGER PRIMARY KEY)',
    );

    check_vanished_temporary_relation(%params);
    check_unload_does_not_grow_the_catalog(%params);

    # DuckDB spells a temporary table 'LOCAL TEMPORARY' but a temporary view
    # plain 'VIEW', keeping its temporariness in the catalog it lives in.
    my %view = (%params, temp_name => 'ephemeral_view', temp_type => 'view', temp_ddl => 'CREATE TEMP VIEW ephemeral_view AS SELECT id FROM posts');
    check_vanished_temporary_relation(%view);
    check_never_loaded_temporary_relation(%view);
};

subtest mysql => sub {
    skip_all 'DBD::mysql or DBD::MariaDB is required for the live MySQL-family leg'
        unless HAVE_DBD_MYSQL || HAVE_DBD_MARIADB;

    require DBIx::QuickORM::Dialect::MySQL;
    require DBIx::QuickORM::Test;
    my $db         = DBIx::QuickORM::Test::mysql() or skip_all 'Could not provision a MySQL-family database';
    my $db_cleanup = DBIx::QuickORM::Test::quiet_db_guard($db);

    my $connect = sub { $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1) };

    {
        my $dbh = $connect->();
        $dbh->do('CREATE TABLE users (id INTEGER NOT NULL AUTO_INCREMENT PRIMARY KEY, name TEXT)');
        $dbh->do('CREATE TABLE posts (id INTEGER NOT NULL AUTO_INCREMENT PRIMARY KEY, body TEXT)');
        $dbh->do('CREATE VIEW user_view AS SELECT id, name FROM users');
        $dbh->disconnect;
    }

    # The MySQL family has no temporary views, and information_schema never
    # lists a temporary table, so only the permanent vocabulary is observable.
    check_unload_does_not_grow_the_catalog(
        dialect => 'DBIx::QuickORM::Dialect::MySQL',
        db_name => 'quickdb',
        connect => $connect,
    );
};

done_testing;
