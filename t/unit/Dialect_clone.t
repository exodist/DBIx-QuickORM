# Test origin: AI
use strict;
use warnings;

use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;
use Scalar::Util qw/blessed refaddr/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM::Dialect::SQLite;
use DBIx::QuickORM::Dialect::PostgreSQL;

{

    package Local::CloneDBH;

    sub new {
        return bless {
            Active => 1,
            Driver => {Name => 'MariaDB'},
            probes => 0,
            },
            $_[0];
    }

    sub prepare {
        $_[0]->{probes}++;
        die "vendor detection must not run while cloning\n";
    }

    package Local::ClonePgDBH;

    sub new    { bless {queries => 0}, $_[0] }
    sub errstr { 'permission denied for table pg_trigger' }

    sub selectall_arrayref {
        $_[0]->{queries}++;
        die "DBD::Pg::db selectall_arrayref failed: permission denied for table pg_trigger\n";
    }

    package Local::ClonePgDialect;
    use parent 'DBIx::QuickORM::Dialect::PostgreSQL';

    sub _search_path_schemas { ['public'] }
}

my $dir = tempdir(CLEANUP => 1);

subtest sqlite_clone_rebinds_and_clears_session_state => sub {
    my $primary = DBI->connect("dbi:SQLite:dbname=$dir/primary.sqlite", '', '', {RaiseError => 1, PrintError => 0});
    my $private = DBI->connect("dbi:SQLite:dbname=$dir/private.sqlite", '', '', {RaiseError => 1, PrintError => 0});
    my $dialect = DBIx::QuickORM::Dialect::SQLite->new(dbh => $primary, db_name => 'main');
    $dialect->start_txn;
    ok($dialect->in_txn, 'the source dialect carries active per-session transaction state');

    my ($clone, $error);
    $error = dies { $clone = $dialect->clone_for_dbh($private) };
    ok(!$error, 'the exact dialect instance can be cloned for another handle');
    is(blessed($clone),      blessed($dialect), 'the clone retains the exact SQLite dialect class');
    is(refaddr($clone->dbh), refaddr($private), 'the clone is bound to the supplied private handle');
    ok(!$clone->in_txn, 'the clone does not inherit the primary handle transaction marker');
    is(refaddr($dialect->dbh), refaddr($primary), 'the source dialect remains bound to the primary handle');

    $dialect->rollback_txn;
    $private->disconnect;
    $primary->disconnect;
};

subtest duckdb_clone_clears_session_state => sub {
    skip_all 'DBD::DuckDB is required for this clone leg'
        unless eval { require DBIx::QuickORM::Dialect::DuckDB; 1 };

    my $primary = DBI->connect('dbi:DuckDB:dbname=:memory:', '', '', {RaiseError => 1, PrintError => 0});
    my $private = DBI->connect('dbi:DuckDB:dbname=:memory:', '', '', {RaiseError => 1, PrintError => 0});
    my $dialect = DBIx::QuickORM::Dialect::DuckDB->new(dbh => $primary, db_name => 'memory');
    $dialect->start_txn;
    ok($dialect->in_txn, 'the DuckDB source dialect carries its transaction marker');

    my $clone = $dialect->clone_for_dbh($private);
    ok(!$clone->in_txn, 'the DuckDB clone does not inherit the transaction marker');
    is(refaddr($clone->dbh), refaddr($private), 'the DuckDB clone uses the supplied handle');

    $dialect->rollback_txn;
    $private->disconnect;
    $primary->disconnect;
};

subtest sqlite_clone_clears_connection_local_trigger_cache => sub {
    my $primary = DBI->connect("dbi:SQLite:dbname=$dir/shared.sqlite", '', '', {RaiseError => 1, PrintError => 0});
    my $private = DBI->connect("dbi:SQLite:dbname=$dir/shared.sqlite", '', '', {RaiseError => 1, PrintError => 0});
    $primary->do('CREATE TABLE widgets (id INTEGER PRIMARY KEY, name TEXT)');
    $primary->do(q{
        CREATE TEMP TRIGGER widgets_update AFTER UPDATE ON widgets
        BEGIN SELECT 1; END
    });

    my $dialect = DBIx::QuickORM::Dialect::SQLite->new(dbh => $primary, db_name => 'main');
    is(scalar($dialect->triggers_for_table('widgets')),               1, 'trigger lookup without a catalog retains its union behavior');
    is(scalar($dialect->triggers_for_table('widgets', is_temp => 1)), 1, 'the primary dialect caches its temporary trigger');

    my $clone = $dialect->clone_for_dbh($private);
    is(scalar($clone->triggers_for_table('widgets', is_temp => 1)), 0, 'the clone reads the private handle instead of inheriting the primary trigger cache');

    $private->disconnect;
    $primary->disconnect;
};

subtest postgresql_clone_retries_connection_local_catalog_failure => sub {
    my $primary = Local::ClonePgDBH->new;
    my $private = Local::ClonePgDBH->new;
    my $dialect = Local::ClonePgDialect->new(dbh => $primary, db_name => 'test');

    my $primary_warnings = warnings { is([$dialect->triggers_for_table('widgets')], [], 'the primary catalog failure produces an empty cache') };
    is(scalar(@$primary_warnings), 1, 'the primary catalog failure warns');

    my $clone            = $dialect->clone_for_dbh($private);
    my $private_warnings = warnings { is([$clone->triggers_for_table('widgets')], [], 'the private catalog failure also produces an empty cache') };
    is(scalar(@$private_warnings), 1, 'the private handle receives its own catalog warning');
    is($private->{queries},        1, 'the clone queries the private handle instead of inheriting the primary cache and failure state');
};

subtest mysql_vendor_clone_does_not_probe => sub {
    skip_all 'A MySQL-family driver is required for this clone leg'
        unless eval { require DBIx::QuickORM::Dialect::MySQL::MariaDB; 1 };

    my $primary = Local::CloneDBH->new;
    my $private = Local::CloneDBH->new;
    my $dialect = DBIx::QuickORM::Dialect::MySQL::MariaDB->new(
        dbh        => $primary,
        db_name    => 'test',
        db_vendor  => 'MariaDB',
        dbi_driver => 'DBD::MariaDB',
    );
    is($primary->{probes}, 0, 'the cached vendor facts avoid a setup probe');

    my ($clone, $error);
    $error = dies { $clone = $dialect->clone_for_dbh($private) };
    ok(!$error, 'the detected vendor dialect clones without construction');
    is(blessed($clone),      'DBIx::QuickORM::Dialect::MySQL::MariaDB', 'the clone retains the detected vendor subclass');
    is($clone->dbi_driver,   'DBD::MariaDB',                            'the clone retains the detected driver');
    is(refaddr($clone->dbh), refaddr($private),                         'the vendor clone is rebound to the private handle');
    is($private->{probes},   0,                                         'cloning does not rerun the version-comment probe');
};

done_testing;
