# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
    skip_all 'Atomic::Pipe is required for these tests'
        unless eval { require Atomic::Pipe; 1 };
}

use DBIx::QuickORM::DB;
use DBIx::QuickORM::Dialect::SQLite;
use DBIx::QuickORM::ORM;
use DBIx::QuickORM::Schema::Autofill;

{

    package Local::UnstringifiableConnectError;
    use overload (
        'bool'   => sub { 0 },
        '""'     => sub { die "stringify exploded\n" },
        fallback => 1,
    );
}

my $dir  = tempdir(CLEANUP => 1);
my $file = "$dir/fork_errors.sqlite";
my $dsn  = "dbi:SQLite:dbname=$file";

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
    $dbh->do(q{INSERT INTO items (id, name) VALUES (1, 'one')});
    $dbh->disconnect;
}

my $parent_pid = $$;
my $con        = DBIx::QuickORM::ORM->new(
    db => DBIx::QuickORM::DB->new(
        dialect => 'DBIx::QuickORM::Dialect::SQLite',
        db_name => $file,
        connect => sub {
            die bless({}, 'Local::UnstringifiableConnectError') if $$ != $parent_pid;
            return DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
        },
    ),
    autofill => DBIx::QuickORM::Schema::Autofill->new,
)->connection;

my $pending = $con->handle('items')->where({id => 1})->forked->one;

my $error;
my $warnings = warnings {
    $error = dies { $pending->field('name') }
};

like(
    $error,
    qr/Exception could not be stringified: stringify exploded/,
    'the child transports an unstringifiable failure as contained diagnostic text',
);
unlike(
    $error,
    qr/produced no result before the child exited/,
    'the parent receives a terminal child-error frame rather than a lost-child diagnostic',
);
is($warnings, [], 'transporting the child error emits no separate warning');
ok($con->dbh->ping, 'the parent connection is unaffected by the failed child');

done_testing;
