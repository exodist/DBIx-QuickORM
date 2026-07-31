# Test origin: AI
use strict;
use warnings;

use Test2::V0 '!meta', '!pass';
use lib 't/lib';

use DBIx::QuickORM::Test qw/mysql psql quiet_db_guard/;

use constant HAVE_DBD_MARIADB => eval { require DBD::MariaDB; 1 };
use constant HAVE_DBD_MYSQL   => eval { require DBD::mysql;   1 };
use constant HAVE_DBD_PG      => eval { require DBD::Pg;      1 };

subtest postgresql_driver_metadata => sub {
    skip_all 'DBD::Pg is required for PostgreSQL exception tests'
        unless HAVE_DBD_PG;

    my $db         = psql() or skip_all 'Could not provision a PostgreSQL database';
    my $db_cleanup = quiet_db_guard($db);
    {
        my $dbh = $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1);
        $dbh->do('CREATE TABLE parents (id INTEGER PRIMARY KEY, label TEXT NOT NULL UNIQUE)');
        $dbh->do('CREATE TABLE children (id INTEGER PRIMARY KEY, parent_id INTEGER REFERENCES parents(id) DEFERRABLE INITIALLY DEFERRED)');
        $dbh->do(q{INSERT INTO parents (id, label) VALUES (1, 'existing')});
        $dbh->disconnect;
    }

    require DBIx::QuickORM;
    my $connection = DBIx::QuickORM->quick(
        connect => sub { $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1) },
    );

    my $error = dies {
        $connection->handle('parents')->insert({id => 2, label => 'existing'});
    };
    isa_ok($error, ['DBIx::QuickORM::Exception::DB']);
    ok($error->is_unique_violation, 'a live PostgreSQL unique failure is classified');
    is($error->sqlstate, '23505', 'the PostgreSQL driver SQLSTATE is retained');

    my ($txn, $warnings);
    $warnings = warnings {
        $error = dies {
            $connection->txn(
                action => sub {
                    $txn = shift;
                    $connection->handle('children')->insert({id => 1, parent_id => 99});
                },
            );
        };
    };
    isa_ok($error, ['DBIx::QuickORM::Exception::DB']);
    ok($error->is_foreign_key_violation, 'a deferred PostgreSQL constraint failure is classified');
    is($error->sqlstate,  '23503',  'the deferred constraint retains its SQLSTATE');
    is($error->operation, 'commit', 'the deferred constraint is attributed to commit');
    ok($txn->rolled_back, 'commit failure recovery confirms rollback');
    is(scalar(@$warnings), 1, 'the driver reports the expected already-ended transaction once');
    like($warnings->[0], qr/rollback ineffective with AutoCommit enabled/, 'the captured warning explains why recovery needed no additional rollback');

    my $division = q{1 / 0 AS quotient};
    my $iterator = $connection->handle('parents')->fields(\$division)->data_only->async->iterator;
    $error = dies { $iterator->next };
    isa_ok($error, ['DBIx::QuickORM::Exception::DB']);
    is($error->sqlstate,  '22012',        'an asynchronous result failure retains the PostgreSQL SQLSTATE');
    is($error->operation, 'async_result', 'the asynchronous failure records result collection');
};

subtest mysql_driver_metadata => sub {
    skip_all 'A MySQL-family DBI driver is required for MySQL exception tests'
        unless HAVE_DBD_MYSQL || HAVE_DBD_MARIADB;

    my $db         = mysql() or skip_all 'Could not provision a MySQL-family database';
    my $db_cleanup = quiet_db_guard($db);
    {
        my $dbh = $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1);
        $dbh->do('CREATE TABLE widgets (id INTEGER PRIMARY KEY AUTO_INCREMENT, email VARCHAR(255) NOT NULL UNIQUE)');
        $dbh->do(q{INSERT INTO widgets (email) VALUES ('existing@example.com')});
        $dbh->disconnect;
    }

    require DBIx::QuickORM;
    my $connection = DBIx::QuickORM->quick(
        connect => sub { $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1) },
    );
    my $error = dies {
        $connection->handle('widgets')->insert({email => 'existing@example.com'});
    };

    isa_ok($error, ['DBIx::QuickORM::Exception::DB']);
    ok($error->is_unique_violation, 'a live MySQL-family duplicate-key failure is classified');
    is($error->dberr, 1062, 'the MySQL-family driver error number is retained end to end');
};

done_testing;
