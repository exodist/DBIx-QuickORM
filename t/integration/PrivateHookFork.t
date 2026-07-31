# Test origin: AI
use strict;
use warnings;

use Test2::V0 '!meta', '!pass';
use Scalar::Util qw/refaddr/;

use lib 't/lib';
use DBIx::QuickORM::DB;
use DBIx::QuickORM::Dialect::PostgreSQL;
use DBIx::QuickORM::ORM;
use DBIx::QuickORM::Schema::Autofill;

use constant HAVE_ATOMIC_PIPE => eval { require Atomic::Pipe; 1 };
use constant HAVE_DBD_PG      => eval { require DBD::Pg;      1 };

subtest postgresql_fork_hook_uses_the_child_handle => sub {
    skip_all 'DBD::Pg is required for the live PostgreSQL fork leg'
        unless HAVE_DBD_PG;
    skip_all 'Atomic::Pipe is required for the live PostgreSQL fork leg'
        unless HAVE_ATOMIC_PIPE;

    require DBIx::QuickORM::Test;
    my $db = DBIx::QuickORM::Test::psql()
        or skip_all 'Could not provision a PostgreSQL database';
    my $db_cleanup = DBIx::QuickORM::Test::quiet_db_guard($db);

    my $connect = sub {
        return $db->connect('quickdb', RaiseError => 1, PrintError => 0, AutoCommit => 1);
    };

    {
        my $dbh = $connect->();
        $dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT)');
        $dbh->do(q{INSERT INTO items (id, name) VALUES (1, 'forked')});
        $dbh->disconnect;
    }

    my $parent_pid = $$;
    my ($primary_dbh_addr, $primary_dialect_addr);
    my $orm = DBIx::QuickORM::ORM->new(
        db => DBIx::QuickORM::DB->new(
            dialect    => 'DBIx::QuickORM::Dialect::PostgreSQL',
            db_name    => 'quickdb',
            connect    => $connect,
            on_connect => sub {
                my ($dbh, $context) = @_;
                return unless $context->{purpose} eq 'fork';

                die "fork hook did not run in the child\n" if $$ == $parent_pid;
                die "fork hook context pid is stale\n" unless $context->{pid} == $$;
                die "fork hook dialect does not use the child handle\n"
                    unless refaddr($context->{dialect}->dbh) == refaddr($dbh);
                die "fork hook received the inherited primary dialect\n"
                    if refaddr($context->{dialect}) == $primary_dialect_addr;
                die "fork hook dialect still reaches the parent's database handle\n"
                    if refaddr($context->{dialect}->dbh) == $primary_dbh_addr;
            },
        ),
        autofill => DBIx::QuickORM::Schema::Autofill->new,
    );

    my $connection = $orm->connection;
    $primary_dbh_addr     = refaddr($connection->dbh);
    $primary_dialect_addr = refaddr($connection->dialect);

    my $pending = $connection->handle('items')->where({id => 1})->forked->one;
    my ($name, $error);
    $error = dies { $name = $pending->field('name') };

    ok(!$error, 'the fork-child lifecycle hook accepts its private dialect context');
    is($name,                              'forked',          'the child query completes through the private handle');
    is(refaddr($connection->dialect->dbh), $primary_dbh_addr, 'the parent dialect remains bound to the primary handle');
};

done_testing;
