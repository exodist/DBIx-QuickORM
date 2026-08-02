# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

# Two documented-but-wrong DSL behaviors:
#
#   * autoskip has always documented 'autoskip table => @names' but only
#     accepted exactly one name. The column form takes exactly (table, column)
#     and stays that way.
#   * A server definition is a container whose settings flow into the db
#     definitions nested inside it; there is nothing to compile. Asking for one
#     as a value died with an internal "Not sure how to compile 'SERVER'".

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;

my $dir  = tempdir(CLEANUP => 1);
my $file = "$dir/autoskip_multi.sqlite";

{
    my $dbh = DBI->connect("dbi:SQLite:dbname=$file", '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE widgets (id INTEGER PRIMARY KEY, name TEXT, hidden_col TEXT)');
    $dbh->do('CREATE TABLE secrets (id INTEGER PRIMARY KEY, payload TEXT)');
    $dbh->do('CREATE TABLE spares (id INTEGER PRIMARY KEY, payload TEXT)');
    $dbh->disconnect;
}

subtest autoskip_multiple_tables => sub {
    orm multiskip => sub {
        db multiskipdb => sub {
            dialect 'SQLite';
            db_name $file;
        };

        autofill sub {
            autoskip table  => qw/secrets spares/;
            autoskip column => ('widgets', 'hidden_col');
        };
    };

    my $schema = orm('multiskip')->connect->schema;

    ok(!$schema->maybe_table('secrets'), "the first autoskipped table was not introspected");
    ok(!$schema->maybe_table('spares'),  "the second autoskipped table was not introspected");
    is([sort $schema->table('widgets')->column_names], [qw/id name/], "the (table, column) pair still skips one column");
};

subtest autoskip_argument_counts => sub {
    my $error;

    orm skiperrors => sub {
        db skiperrorsdb => sub {
            dialect 'SQLite';
            db_name $file;
        };

        autofill sub {
            $error = dies { autoskip column => ('a', 'b', 'c') };
        };
    };

    like($error, qr/Incorrect number of arguments/, "the column form still rejects more than a (table, column) pair");
};

subtest server_is_void_only => sub {
    like(
        dies {
            my $server = server as_a_value => sub { host 'db.example.com' };
        },
        qr/definition is a container/,
        "asking for a server as a value reports what a server definition is",
    );

    server as_a_container => sub {
        host 'db.example.com';
        dialect 'SQLite';

        db 'nested';
    };

    like(
        db('as_a_container.nested'),
        {
            name => 'nested',
            host => 'db.example.com',
        },
        "a void server definition still feeds its settings to nested db definitions",
    );
};

done_testing;
