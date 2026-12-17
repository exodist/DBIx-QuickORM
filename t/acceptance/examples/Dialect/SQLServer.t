# Test origin: AI
use Test2::Require::AuthorTesting;
# This test runs copies of the code examples in lib/DBIx/QuickORM/Dialect/SQLServer.pm. Whenever an
# example there changes, change its copy here to match: t/acceptance/Examples.t fails while any
# example has no copy in an example test.
use Test2::V0;
use utf8;

use lib 't/lib';

use DBI;
use DBIx::QuickORM::Dialect;
use DBIx::QuickORM::Test::Docker;

my $db = docker_db('sqlserver');    # skips the test when the server cannot run

# The examples that need no database.
{
    my $sqlserver = DBIx::QuickORM::Dialect->for_name('sqlserver');

    # driver_transactions
    {
        my $driver = $sqlserver->driver_transactions;    # 1

        is($driver, 1, "transactions through the driver");
    }

    # begin_sql, after_txn_sql, supports_isolation
    {
        my @sql   = $sqlserver->begin_sql('SERIALIZABLE');                         # ('SET TRANSACTION ISOLATION LEVEL SERIALIZABLE')
        my @after = $sqlserver->after_txn_sql('SERIALIZABLE', 'READ COMMITTED');
        # ('SET TRANSACTION ISOLATION LEVEL READ COMMITTED')
        my $levels = $sqlserver->supports_isolation;                               # 1

        is([\@sql, \@after, $levels], [['SET TRANSACTION ISOLATION LEVEL SERIALIZABLE'], ['SET TRANSACTION ISOLATION LEVEL READ COMMITTED'], 1], "the level, back to the baseline after, and levels");
    }

    # savepoint_sql, rollback_to_savepoint_sql
    {
        my $open = $sqlserver->savepoint_sql('qorm_txn_2');                        # 'SAVE TRANSACTION qorm_txn_2'
        my $undo = $sqlserver->rollback_to_savepoint_sql('qorm_txn_2');            # 'ROLLBACK TRANSACTION qorm_txn_2'

        is([$open, $undo], ['SAVE TRANSACTION qorm_txn_2', 'ROLLBACK TRANSACTION qorm_txn_2'], "the savepoint statements");
    }

    # supports_returning_insert, returning_sql
    {
        my $returning = $sqlserver->supports_returning_insert;                     # 1
        my ($before, $after) = $sqlserver->returning_sql(delete => ['id']);
        # (' OUTPUT deleted."id"', '')

        is([$returning, $before, $after], [1, ' OUTPUT deleted."id"', ''], "writes return rows with OUTPUT");
    }

    # lock_hint_sql
    {
        my $hint = $sqlserver->lock_hint_sql;                                      # 'WITH (UPDLOCK, ROWLOCK)'

        is($hint, 'WITH (UPDLOCK, ROWLOCK)', "the lock hint");
    }

    # generated_key_sql
    {
        my $sql = $sqlserver->generated_key_sql('users', 'id');

        like($sql, qr/SCOPE_IDENTITY\(\)/, "SCOPE_IDENTITY()");
    }

    # insert_selects_key
    {
        my $own = $sqlserver->insert_selects_key;    # 1

        is($own, 1, "the insert's own statement selects the key");
    }

    # write_count_sql
    {
        my $sql = $sqlserver->write_count_sql({triggers => 1});    # '@@ROWCOUNT'

        is($sql, '@@ROWCOUNT', "the row count for a table with a trigger");
    }

    # uuid_case
    {
        my $case = $sqlserver->uuid_case;                          # 'upper'

        is($case, 'upper', "UUIDs in upper case");
    }

    # bind_limit, insert_rows_limit
    {
        my $binds = $sqlserver->bind_limit;                        # 2000
        my $rows  = $sqlserver->insert_rows_limit;                 # 1000

        is([$binds, $rows], [2000, 1000], "the limits");
    }

    # limit_sql
    {
        my $page = $sqlserver->limit_sql(10, 20,    1);            # 'OFFSET 20 ROWS FETCH NEXT 10 ROWS ONLY'
        my $any  = $sqlserver->limit_sql(10, undef, 0);
        # 'ORDER BY (SELECT NULL) OFFSET 0 ROWS FETCH NEXT 10 ROWS ONLY'

        is($page, 'OFFSET 20 ROWS FETCH NEXT 10 ROWS ONLY',                       "a page");
        is($any,  'ORDER BY (SELECT NULL) OFFSET 0 ROWS FETCH NEXT 10 ROWS ONLY', "an order that keeps the database's");
    }

    # error_kind
    {
        my $pre  = '[Microsoft][ODBC Driver 18 for SQL Server][SQL Server]';
        my $kind = $sqlserver->error_kind(1, '01000', "${pre}Cannot insert the value NULL into column 'name'");
        # 'not_null_violation'

        is($kind, 'not_null_violation', "the kind from the message");
    }

    # datetime_format
    {
        my ($parser, $formatter, $instants) = $sqlserver->datetime_format;
        # 'DateTime::Format::Pg', undef, {datetimeoffset => 1}

        is([$parser, $formatter, $instants], ['DateTime::Format::Pg', undef, {datetimeoffset => 1}], "the parser, no formatter, and the instant type");
    }

    # bind_attrs
    {
        my $attrs = $sqlserver->bind_attrs({type => 'datetimeoffset'});    # {TYPE => SQL_WVARCHAR}

        is($attrs, {TYPE => DBI::SQL_WVARCHAR()}, "datetimeoffset binds as text");
    }

    # binary_bind_attrs
    {
        my $attrs = $sqlserver->binary_bind_attrs;                         # undef

        is($attrs, undef, "no type for binary binds");
    }

    # affinity
    {
        my $flag = $sqlserver->affinity('bit');                            # 'boolean'
        my $raw  = $sqlserver->affinity('rowversion');                     # 'binary'

        is([$flag, $raw], ['boolean', 'binary'], "SQL Server's types");
    }

    # field_facts
    {
        my $id = $sqlserver->field_facts('int', undef, 1, undef, undef, 1);
        # db_fills 1, db_refuses_value 1

        is([@{$id}{qw/db_fills db_refuses_value/}], [1, 1], "an identity column refuses a value");
    }

    # identity_sql
    {
        my $sql = $sqlserver->identity_sql('posts', {name => 'id'}, 0);    # IDENTITY(1,1)

        is($sql, 'IDENTITY(1,1)', "identity");
    }

    # generated_sql
    {
        my $sql = $sqlserver->generated_sql('views * 2');                  # AS (views * 2) PERSISTED

        is($sql, 'AS (views * 2) PERSISTED', "a computed column");
    }

    # quote_binary
    {
        my $literal = $sqlserver->quote_binary(undef, "\xDE\xAD");         # 0xdead

        is($literal, '0xdead', "a binary literal");
    }

    # quote_literal
    {
        my $text = $sqlserver->quote_literal("caf\x{e9}");                 # N'café'

        is($text, "N'café'", "the N prefix");
    }

    # fk_action_sql
    {
        my $sql = $sqlserver->fk_action_sql('restrict');                   # NO ACTION

        is($sql, 'NO ACTION', "restrict is written as NO ACTION");
    }

    # setting_sql
    {
        my $sql = $sqlserver->setting_sql(LOCK_TIMEOUT => 5000);           # SET LOCK_TIMEOUT 5000

        is($sql, 'SET LOCK_TIMEOUT 5000', "SET with no =");
    }

    # enum_column
    {
        my ($type, $check) = $sqlserver->enum_column('mood', 'mood', ['happy', 'sad']);
        # 'nvarchar(5)' and q{"mood" IN ('happy', 'sad')}

        is([$type, $check], ['nvarchar(5)', q{"mood" IN ('happy', 'sad')}], "a string with a check");
    }

    # supports_temp_views
    {
        my $views = $sqlserver->supports_temp_views;    # 0

        is($views, 0, "no temporary views");
    }

    # create_table_as_sql
    {
        my $ok = eval { $sqlserver->create_table_as_sql(busy => 'SELECT 1', temp => 1); 1 };    # croaks

        ok(!$ok, "no temporary tables");
    }
}

my $dbh = $db->connect;
$dbh->do($_) for 'CREATE TABLE users (id int IDENTITY PRIMARY KEY, name nvarchar(50))', 'CREATE TABLE posts (id int PRIMARY KEY, user_id int REFERENCES users (id))';

# SYNOPSIS
my $dialect = DBIx::QuickORM::Dialect->for_dbh($dbh);    # this class for DBD::ODBC on SQL Server

my $sqlserver = DBIx::QuickORM::Dialect->for_name('sqlserver');

isa_ok($dialect, ['DBIx::QuickORM::Dialect::SQLServer'], "the dialect for DBD::ODBC on SQL Server");

# init_session
{
    $dialect->init_session($dbh, 'UTC');

    my $long = $dbh->{LongReadLen};    # 67108864

    is($long, 67108864, "LongReadLen is raised");
}

# namespace
{
    my $ns = $dialect->namespace($dbh);    # 'dbo'

    is($ns, 'dbo', "the default schema");
}

# scan_cache_key
{
    my $key = $dialect->scan_cache_key($dbh, $dialect->namespace($dbh));

    like($key, qr/\0dbo\0qorm\z/, "the key ends with the schema and the database");
}

# write_count
{
    my $sqlserver = $dialect;
    my $table     = {triggers => 1};
    my $sth       = $dbh->prepare(q{INSERT INTO users (name) VALUES ('Ann'); SELECT @@ROWCOUNT, SCOPE_IDENTITY()});
    $sth->execute;

    my $count = $sqlserver->write_count($sth, $table);

    is($count, 1, "the row count the write selected");
    ok($sqlserver->last_insert_id($dbh, 'users', 'id', $sth), "and the key, kept for last_insert_id()");
}

# last_insert_id
{
    my $sqlserver = $dialect;
    my $id        = $sqlserver->last_insert_id($dbh, 'users', 'id');    # undef

    is($id, undef, "no key after the insert's own statement");
}

# pk_sql
{
    my $rows = $dbh->selectall_arrayref($dialect->pk_sql($dbh, undef));    # [['posts', 'id'], ['users', 'id']]

    is([sort { $a->[0] cmp $b->[0] } @$rows], [['posts', 'id'], ['users', 'id']], "the primary keys");
}

# CONNECTING: the DSN is built as shown, then the docker server's DSN takes its place.
{
    require DBIx::QuickORM;

    my $driver = 'ODBC Driver 18 for SQL Server';
    my $dsn    = "dbi:ODBC:DRIVER={$driver};Server=sql.example.com,1433;Database=app;Encrypt=yes";
    my $user   = 'app_user';
    my $pass   = 'app_password';

    is($dsn, 'dbi:ODBC:DRIVER={ODBC Driver 18 for SQL Server};Server=sql.example.com,1433;Database=app;Encrypt=yes', "the DSN");
    ($dsn, $user, $pass) = $db->{spec}->{dsn}->($db->{port}, $db->{lib}, 1);

    my $orm = DBIx::QuickORM->new(
        connect => sub { DBI->connect($dsn, $user, $pass, {RaiseError => 1, AutoCommit => 1}) },
    );

    my $count = $orm->handle('users')->count;

    ok($count >= 0, "connected and queried");
}

done_testing;
