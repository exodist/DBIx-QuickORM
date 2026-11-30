# Test origin: AI
# This test runs copies of the code examples in lib/DBIx/QuickORM/Manual/Dialects.pm. Whenever an
# example there changes, change its copy here to match: t/acceptance/Examples.t fails while any
# example has no copy in an example test.
use Test2::V0 '!check';    # the DSL's :temp has a check keyword
use lib 't/lib';

use DBI;
use DBIx::QuickORM;
use DBIx::QuickORM::Dialect;
use DBIx::QuickORM::Value();
use DBIx::QuickORM::Test qw/do_for_all_dbs db_sets/;
use DBIx::QuickORM::Test::Examples;
use DBIx::QuickORM::Test::SQLite();

BEGIN {
    $INC{"My/ORM$_.pm"}   = 1 for '', '/Feelings';
    $INC{"My/Blobs$_.pm"} = 1 for '', '/Items', '/Flagged';
    $INC{"My/Temps.pm"}   = 1;
}

# An ORM class with a named enum, for temporary tables.
{

    package My::Temps;
    use DBIx::QuickORM::DSL qw/:orm enum/;

    enum mood => [qw/happy sad/];
    orm { tables [] };
}

# Turns a version string into the dialect's number: major * 1_000_000 + minor * 1_000 + patch.
sub version_of { my ($maj, $min, $pat) = $_[0] =~ m/(\d+)\.(\d+)(?:\.(\d+))?/; $maj * 1_000_000 + $min * 1_000 + ($pat // 0) }

# The examples that show no difference run on PostgreSQL alone, when a PostgreSQL set is selected.
do_for_pg {
    my ($db) = @_;
    $db->connect->do($SCHEMA);
    my ($dsn, $user, $pass) = ($db->connect_string, $db->username, $db->password);
    my $orm = DBIx::QuickORM->new(connect => sub { $db->connect });

    # ASKING THE DIALECT
    my $dialect = $orm->connection->dialect;
    # 'PostgreSQL', 'MySQL', 'MariaDB', 'SQLite', or 'DuckDB'
    my $name = $dialect->name;
    # 170004 for PostgreSQL 17.4 (its own number), and elsewhere
    # major * 1_000_000 + minor * 1_000 + patch: 8000036 for MySQL 8.0.36
    my $version = $dialect->server_version;

    # branch on a capability, not a name
    my $whole = $dialect->supports_returning_update ? 'the row' : 'its key';

    is($name,    'PostgreSQL',                               "the dialect's name");
    is($version, $orm->connection->dbh->{pg_server_version}, "PostgreSQL's own version number");
    my ($maj, $min, $pat) = $orm->connection->dbh->selectrow_array('SHOW server_version') =~ m/^(\d+)(?:\.(\d+))?(?:\.(\d+))?/;
    is($version, $maj >= 10 ? $maj * 10_000 + ($min // 0) : $maj * 10_000 + ($min // 0) * 100 + ($pat // 0), "from the server's version components");
    like($version, qr/^\d{5,6}\z/, "as one integer");
    is($whole, 'the row', "PostgreSQL returns updated rows");
    isa_ok($dialect, ['DBIx::QuickORM::Dialect::PostgreSQL', 'DBIx::QuickORM::Dialect']);

    unless (DBIx::QuickORM::Test::SQLite::too_old()) {
        # BACKGROUND QUERIES AND FORKING
        my $memory = DBIx::QuickORM->new(
            connect => sub { DBI->connect('dbi:SQLite:dbname=:memory:', '', '', {RaiseError => 1}) },
        );
        # croaks: no second connection can reach this SQLite database
        my $ok = eval { $memory->handle(\'SELECT 1 AS one')->forked->iter; 1 };

        ok(!$ok, "forked croaks on an in-memory SQLite database");
        like($@, qr/No second connection can reach this SQLite database, so forked\(\) cannot run/, "saying why");
        is($memory->connection->dialect->supports_second_connection($memory->connection->dbh), 0, "the dialect reports it");
        is($orm->connection->dialect->supports_second_connection($orm->connection->dbh),       1, "PostgreSQL allows one");
    }

    # TIME ZONES
    my $ny = DBIx::QuickORM->new(
        credentials => {
            dsn  => $dsn,
            user => $user,
            pass => $pass,
        },
        # a floating DateTime written to a timestamp with time zone is taken to be in it
        time_zone => 'America/New_York',
    );

    is($ny->connection->dbh->selectrow_array('SHOW TIME ZONE'),  'America/New_York', "time_zone sets the session zone");
    is($orm->connection->dbh->selectrow_array('SHOW TIME ZONE'), 'UTC',              "UTC by default");

    # JSON
    my $cy = $orm->insert(
        users => {
            name  => 'Cy',
            prefs => {theme => 'dark'},
        }
    );
    # undef: json has no = operator, so the database raises an error ($@)
    my $compared = eval { $cy->update({name => 'Cy B'}, cas => ['prefs']) };
    $cy->update({name => 'Cy B'}, cas => ['name']);    # compare a plain field instead

    ok(!$compared, "cas on a json column fails on PostgreSQL");
    like($@, qr/operator does not exist: json = unknown/, "as a database error");
    isa_ok($@, ['DBIx::QuickORM::Exception::DB']);
    is($@->kind,           undef,  "of no known kind");
    is($cy->field('name'), 'Cy B', "cas on a plain field works");

    my $maria_json = DBIx::QuickORM->new(
        credentials => {
            dsn  => $dsn,
            user => $user,
            pass => $pass,
        },
        # MariaDB: a JSON column is longtext to the scan
        types => {users => {prefs => 'JSON'}},
    );

    is($maria_json->db_map->field(users => 'prefs')->{orm_type}, 'DBIx::QuickORM::Type::JSON', "naming the type is harmless where autotype already chose it");

    # SQL YOU WRITE
    # "users", or `users` on MySQL and MariaDB
    my $q    = $orm->connection->dialect->quote_identifier('users');
    my @rows = $orm->handle(\"SELECT * FROM $q")->all;

    is($q,                                '"users"', "double quotes on PostgreSQL");
    is([map { $_->field('name') } @rows], ['Cy B'],  "and the SQL runs");
} if grep { $_->{family} eq 'PostgreSQL' } db_sets();

# The examples that show a difference run on every database.
my %AUTO_PK = (
    PostgreSQL => 'SERIAL PRIMARY KEY',
    MySQL      => 'INTEGER AUTO_INCREMENT PRIMARY KEY',
    MariaDB    => 'INTEGER AUTO_INCREMENT PRIMARY KEY',
    SQLite     => 'INTEGER PRIMARY KEY AUTOINCREMENT',
    DuckDB     => "INTEGER PRIMARY KEY DEFAULT nextval('users_seq')",
);

my %KEY_ONLY   = (MySQL      => 1, MariaDB => 1);
my %NO_INSERT  = (MySQL      => 1);
my %BIND_LIMIT = (PostgreSQL => 65535,     MySQL => 65535,     MariaDB => 65535,     SQLite => 999,       DuckDB => 7000);
my %STATE      = (PostgreSQL => '23505',   MySQL => '23000',   MariaDB => '23000',   SQLite => 'S1000',   DuckDB => 'S1000');
my %NATIVE     = (PostgreSQL => 7,         MySQL => 1062,      MariaDB => 1062,      SQLite => 2067,      DuckDB => 1);
my %QUOTED     = (PostgreSQL => '"users"', MySQL => '`users`', MariaDB => '`users`', SQLite => '"users"', DuckDB => '"users"');

do_for_all_dbs {
    my ($db, $set) = @_;
    my $family = $set->{family};
    my $mysql  = $family =~ m/^(?:MySQL|MariaDB)$/;

    # DuckDB sees only its own connection's writes, so the setup connection is closed before the ORM opens.
    my $setup = $db->connect;
    $setup->do("CREATE SEQUENCE users_seq") if $family eq 'DuckDB';
    $setup->do("CREATE TABLE users (id $AUTO_PK{$family}, name VARCHAR(40) NOT NULL, email VARCHAR(80) UNIQUE, prefs JSON)");
    $setup->do("CREATE TABLE flags (id INTEGER PRIMARY KEY, v BOOLEAN)");
    $setup->do("INSERT INTO flags (id, v) VALUES (1, TRUE), (2, FALSE)");

    # Temporary tables in transactions, natively: MySQL and MariaDB undo neither the create nor the drop. BEGIN and
    # ROLLBACK are sent as SQL, as the ORM sends them: DBD::DuckDB 0.16 refuses a begin_work after a rollback.
    $setup->do('BEGIN');
    $setup->do("CREATE TEMPORARY TABLE native_rolled (n INTEGER)");
    $setup->do('ROLLBACK');
    $setup->do("CREATE TEMPORARY TABLE native_kept (n INTEGER)");
    $setup->do("INSERT INTO native_kept (n) VALUES (1)");
    $setup->do('BEGIN');
    $setup->do("INSERT INTO native_kept (n) VALUES (2)");
    $setup->do('ROLLBACK');
    is($setup->selectrow_array("SELECT COUNT(*) FROM native_kept"), 1, "$family natively: a temporary table's rows roll back");
    $setup->do('BEGIN');
    $setup->do($mysql ? "DROP TEMPORARY TABLE native_kept" : "DROP TABLE native_kept");
    $setup->do('ROLLBACK');
    {
        local @{$setup}{qw/PrintError RaiseError/} = (0, 1);
        is(eval { $setup->do("SELECT * FROM native_kept");   1 } ? 1 : 0, $mysql ? 0 : 1, "$family natively: a rollback " . ($mysql ? 'does not undo' : 'undoes') . " dropping a temporary table");
        is(eval { $setup->do("SELECT * FROM native_rolled"); 1 } ? 1 : 0, $mysql ? 1 : 0, "$family natively: a rollback " . ($mysql ? 'does not undo' : 'undoes') . " creating one");
    }
    $setup->disconnect;

    my $orm     = DBIx::QuickORM->new(connect => sub { $db->connect });
    my $dialect = $orm->connection->dialect;
    is($dialect->name, $family, "the dialect is named for the server");
    my %version_sql = (PostgreSQL => 'SHOW server_version', SQLite => 'SELECT sqlite_version()');
    my $version_text = $orm->connection->dbh->selectrow_array($version_sql{$family} // 'SELECT version()');
    is($dialect->server_version, $family eq 'PostgreSQL' ? $orm->connection->dbh->{pg_server_version} : version_of($version_text), "$family: the version number, from '$version_text'");
    is(!!$dialect->supports_async,                                  $family eq 'SQLite' || $family eq 'DuckDB' ? '' : 1, "$family: async where the at-a-glance list says");
    is($dialect->supports_second_connection($orm->connection->dbh), $family eq 'DuckDB'                        ? 0  : 1, "$family: a second connection to a database file, except DuckDB");

    # RETURNING
    my $ann = $orm->insert(
        users => {
            name  => 'Ann',
            email => 'ann@example.com',
        }
    );
    $ann->update({name => 'Ann B'});
    # every field, but on MySQL, and on MariaDB after an update, only id
    my @have = sort keys %{$ann->row_data};
    # 'Ann B' everywhere: a field the row lacks is fetched when read
    my $name = $ann->field('name');

    is(\@have,                                                         $KEY_ONLY{$family} ? ['id'] : ['email', 'id', 'name', 'prefs'],  "$family: what the row holds after an update");
    is($name,                                                          'Ann B',                                                         "the field is there when read");
    is(!!$dialect->supports_returning_update,                          !$KEY_ONLY{$family},                                             "supports_returning_update says so");
    is(!!$dialect->supports_returning_delete, $family ne 'MySQL', "$family: RETURNING on DELETE everywhere but MySQL");
    is(!!$dialect->supports_returning_insert,                          !$NO_INSERT{$family},                                            "only MySQL cannot return inserted rows");
    is([sort keys %{$orm->insert(users => {name => 'Al'})->row_data}], $NO_INSERT{$family} ? ['id'] : ['email', 'id', 'name', 'prefs'], "$family: what a row holds after an insert");

    # SAVEPOINTS
    my $nested = eval {
        $orm->txn(sub {
            # a savepoint. DuckDB has none, so this croaks
            $orm->txn(sub { $orm->insert(users => {name => 'Bob'}) });
        });
        1;
    };

    if ($dialect->supports_savepoints) {
        isnt($family, 'DuckDB', "every database but DuckDB has savepoints");
        ok($nested,                                             "a nested transaction works");
        ok($orm->handle('users')->where({name => 'Bob'})->only, "and commits with the outer one");
    }
    else {
        is($family, 'DuckDB', "only DuckDB has none");
        ok(!$nested, "a nested transaction croaks");
        like($@, qr/The DuckDB dialect has no savepoints, so transactions cannot be nested/, "saying so");
        ok(!$orm->handle('users')->where({name => 'Bob'})->only, "and nothing was inserted");
        $orm->txn(sub { $orm->insert(users => {name => 'Bob'}) });
        ok($orm->handle('users')->where({name => 'Bob'})->only, "a transaction that does not nest works");
    }

    if ($family eq 'SQLite' || $family eq 'DuckDB') {
        like(
            dies {
                $orm->txn(sub { }, isolation => 'serializable')
            },
            qr/cannot set a transaction isolation level/,
            "$family: isolation croaks"
        );
    }
    else {
        ok(
            lives {
                $orm->txn(sub { $orm->handle('users')->count }, isolation => 'serializable')
            },
            "$family: isolation is accepted"
        );
    }

    # TIME ZONES: an offset, on the MySQL family
    if ($mysql) {
        my ($dsn, $user, $pass) = ($db->connect_string, $db->username, $db->password);

        my $maria = DBIx::QuickORM->new(
            credentials => {
                dsn  => $dsn,
                user => $user,
                pass => $pass,
            },
            # MySQL and MariaDB without time zone tables (DuckDB takes names only)
            time_zone => '+05:30',
        );

        is($maria->connection->dbh->selectrow_array('SELECT @@session.time_zone'), '+05:30', "an offset sets the session zone");
        is($orm->connection->dbh->selectrow_array('SELECT @@session.time_zone'),   '+00:00', "UTC is sent as +00:00");

        my $tables = $orm->connection->dbh->selectrow_array('SELECT COUNT(*) FROM mysql.time_zone_name');
        my $named  = eval { DBIx::QuickORM->new(credentials => {dsn => $dsn, user => $user, pass => $pass}, time_zone => 'America/New_York')->connection; 1 };
        if ($tables) {
            ok($named, "a named zone works with the time zone tables loaded");
        }
        else {
            ok(!$named, "a named zone fails without the time zone tables");
            like($@, qr/Unknown or incorrect time zone/, "with the server's error");
        }

        # JSON on the MySQL family
        my $maria_json = DBIx::QuickORM->new(
            credentials => {
                dsn  => $dsn,
                user => $user,
                pass => $pass,
            },
            # MariaDB: a JSON column is longtext to the scan
            types => {users => {prefs => 'JSON'}},
        );

        is($maria_json->db_map->field(users => 'prefs')->{orm_type}, 'DBIx::QuickORM::Type::JSON', "types gives the column the JSON type");
        if ($family eq 'MariaDB') {
            is($orm->db_map->field(users => 'prefs')->{db_type},  'longtext', "MariaDB reports a JSON column as longtext");
            is($orm->db_map->field(users => 'prefs')->{orm_type}, undef,      "so autotype does not claim it by type");
        }
        else {
            is($orm->db_map->field(users => 'prefs')->{db_type},  'json',                       "MySQL reports json");
            is($orm->db_map->field(users => 'prefs')->{orm_type}, 'DBIx::QuickORM::Type::JSON', "which autotype claims");
        }

        my $zoe = $maria_json->insert(users => {name => 'Zoe', prefs => {name => "Zo\x{eb}"}});
        $zoe->refresh;
        is($zoe->field('prefs'), {name => "Zo\x{eb}"}, "$family: non-ASCII JSON comes back as characters");
        if ($family eq 'MySQL') {
            my $raw = $zoe->raw_field('prefs');
            ok(!utf8::is_utf8($raw) && $raw =~ m/\xc3\xab/, "MySQL: the raw JSON is UTF-8 bytes");
        }
        else {
            like($zoe->raw_field('prefs'), qr/\x{eb}/, "MariaDB: the raw longtext is characters");
        }
        $zoe->delete;

        my $cy = $maria_json->insert(users => {name => 'Cy', prefs => {theme => 'dark'}});
        $cy->refresh;    # the insert returned only the key
        my $cas = $cy->update({name => 'Cy B'}, cas => ['prefs']);
        if ($family eq 'MySQL') {
            is($cas, undef, "MySQL: a JSON value never equals the text bind, so cas misses");
            $cy->refresh;
            is($cy->field('name'), 'Cy', "and nothing changed");
        }
        else {
            ok($cas, "MariaDB: longtext compares as text, so cas works");
        }
    }

    # ERRORS
    my $ok = eval {
        $orm->insert(
            users => {
                name  => 'Dup',
                email => 'ann@example.com',    # taken: Ann's, from RETURNING above
            }
        );
        1;
    };
    my $err  = $@;
    my $kind = $err->kind;    # 'unique_violation' on every database

    # '23505' on PostgreSQL, '23000' on MySQL and MariaDB, 'S1000' on SQLite and DuckDB
    my $state = $err->state;
    # 7 on PostgreSQL, 1062 on MySQL and MariaDB, 2067 on SQLite, 1 on DuckDB
    my $native = $err->native;

    ok(!$ok, "the duplicate fails");
    is($kind,           'unique_violation', "$family: the same kind everywhere");
    is($state,          $STATE{$family},    "$family: the database's SQLSTATE");
    is($native,         $NATIVE{$family},   "$family: the driver's native code");
    is($err->retriable, 0,                  "a constraint error is not retriable");

    # COLUMN TYPES: booleans
    is([map { $_->field('v') } $orm->handle('flags')->order_by('id')->all], [1, $family eq 'DuckDB' ? '' : 0], "$family: a BOOLEAN reads back as 1, and 0 (DuckDB: an empty string)");
    is($orm->db_map->field(flags => 'v')->{affinity}, $mysql ? 'numeric' : 'boolean', "$family: " . ($mysql ? 'tinyint(1), a number to the scan' : 'a boolean to the scan'));

    # OFFSET without LIMIT
    my @offset_sql;
    my $offset_guard = on_execute { push @offset_sql => $_[0] };
    # ... LIMIT 9223372036854775807 OFFSET 1, on every database
    my @rest = $orm->handle('users')->order_by('id')->offset(1)->all;
    undef $offset_guard;

    my @all = map { $_->field('name') } $orm->handle('users')->order_by('id')->all;
    is([map { $_->field('name') } @rest], [@all[1 .. $#all]], "$family: an offset alone skips the first row");
    like($offset_sql[0], qr/ LIMIT 9223372036854775807 OFFSET 1\z/, "$family: the ORM adds the largest LIMIT");

    # Temporary tables in transactions
    my @drops;
    my $drop_guard = on_execute { push @drops => $_[0] if $_[0] =~ m/^DROP/ };
    use DBIx::QuickORM::DSL ':temp';

    my $scratch = $orm->temp_table(sub { column 'n' => {db_type => 'integer'} });

    my $txn = $orm->txn;
    $scratch->drop;    # on MySQL and MariaDB the DROP waits for the commit
    $txn->rollback;

    my $live = $scratch->is_live;    # true on every database: the drop is undone
    undef $drop_guard;

    ok($live, "$family: the rollback undid the drop");
    $scratch->handle->insert({n => 1});
    is($scratch->handle->count, 1, "and the table is there to use");
    is(scalar(@drops), $mysql ? 0 : 1, "$family: " . ($mysql ? 'no DROP was sent' : 'the DROP was sent and rolled back'));
    $scratch->drop;

    # Enums in temporary tables
    {
        my @create;
        my $create_guard = on_execute { push @create => $_[0] if $_[0] =~ m/^CREATE/ };
        my $moods = $orm->temp_table(sub {
            column 'id'   => {db_type => 'integer', primary_key => 1};
            column 'mood' => sub { enum [qw/happy sad/] };
        });

        # PostgreSQL: "mood" text, ... CHECK ("mood" IN ('happy', 'sad'))
        $moods->handle->insert({id => 1, mood => 'sad'});

        # undef on every database (in strict mode on MySQL and MariaDB): 'meh' is not one of the values
        my $ok = eval { $moods->handle->insert({id => 2, mood => 'meh'}); 1 };
        undef $create_guard;
        my $strict = !$mysql || $orm->connection->dbh->selectrow_array('SELECT @@session.sql_mode') =~ m/STRICT_(?:TRANS|ALL)_TABLES/;

        is(scalar(@create), 1, "$family: one CREATE, no type");
        if ($mysql) {
            like($create[0], qr/`mood` ENUM\('happy', 'sad'\)/, "$family: an inline ENUM");
        }
        else {
            like($create[0], qr/"mood" text, .*CHECK \("mood" IN \('happy', 'sad'\)\)/, "$family: text with a CHECK");
        }
        if ($strict) {
            is($ok, undef, "$family: a value outside the enum is refused");
            is([map { $_->field('mood') } $moods->handle->all], ['sad'], "and never got in");
        }
        else {
            ok($ok, "$family: not in strict mode, a value outside the enum goes in");
            is([sort map { $_->field('mood') } $moods->handle->all], ['', 'sad'], "as an empty string");
        }
        $moods->drop;
    }

    # Temporary tables in transactions: what the ORM sends
    {
        my @drops;
        my $guard = on_execute { push @drops => $_[0] if $_[0] =~ m/^DROP/ };

        my $exists = sub {
            my ($name) = @_;
            my $dbh = $orm->connection->dbh;
            local @{$dbh}{qw/PrintError RaiseError HandleError/} = (0, 1, undef);
            eval { $dbh->selectall_arrayref('SELECT * FROM ' . $dialect->quote_identifier($name)); 1 } ? 1 : 0;
        };

        my $txn = $orm->txn;
        $orm->insert(users => {name => 'Sentinel'});
        my $t = $orm->temp_table(sub { column 'n' => {db_type => 'integer'} });
        $txn->rollback;
        ok(!$t->is_live, "$family: a temporary table created in a rolled-back transaction is gone");
        ok(!$orm->handle('users')->where({name => 'Sentinel'})->count, "$family: and the rows written before it rolled back too");
        is($exists->($t->name), 0, "$family: the table is gone from the database");
        is(\@drops, $mysql ? [match qr/^DROP TEMPORARY TABLE /] : [], "$family: " . ($mysql ? 'the ORM drops it with DROP TEMPORARY TABLE' : 'the rollback alone removes it'));

        @drops = ();
        my $kept = $orm->temp_table(sub { column 'n' => {db_type => 'integer'} });
        $txn = $orm->txn;
        $kept->drop;
        my @at_drop = @drops;
        $txn->commit;
        is(\@at_drop, $mysql ? [] : [match qr/^DROP TABLE /], "$family: " . ($mysql ? 'no DROP until the commit' : 'the DROP is sent at once'));
        is(scalar(@drops), 1, "$family: one DROP in all");
        ok(!$kept->is_live, "and the table is gone after the commit");
        is($exists->($kept->name), 0, "$family: from the database too");

        if ($dialect->supports_savepoints) {
            my $outer = $orm->txn;
            my $sp    = $orm->txn;
            my $in    = $orm->temp_table(sub { column 'n' => {db_type => 'integer'} });
            $sp->rollback;
            ok(!$in->is_live && !$exists->($in->name), "$family: a savepoint rollback removes the table it created");
            $outer->commit;
        }
    }

    # Enums in temporary tables: a named enum too
    {
        my @sql;
        my $guard = on_execute { push @sql => $_[0] if $_[0] =~ m/^CREATE/ };
        my $temps = My::Temps->new(dbh => $orm->connection->dbh);
        my $t     = $temps->temp_table(sub { column 'id' => {db_type => 'integer', primary_key => 1}; column 'mood' => sub { enum 'mood' } });
        $t->handle->insert({id => 1, mood => 'happy'});
        my $strict = !$mysql || $orm->connection->dbh->selectrow_array('SELECT @@session.sql_mode') =~ m/STRICT_(?:TRANS|ALL)_TABLES/;
        is(eval { $t->handle->insert({id => 2, mood => 'meh'}); 1 }, $strict ? undef : 1, "$family: a named enum in a temporary table " . ($strict ? 'refuses' : 'takes') . " other values");
        is(scalar(@sql), 1, "$family: no type is created for it");
        like($sql[0], $mysql ? qr/`mood` ENUM\('happy', 'sad'\)/ : qr/CHECK \("mood" IN \('happy', 'sad'\)\)/, "$family: the named enum's values, as for a one-off");
        $t->drop;
    }

    # Non-ASCII JSON (the MySQL family's is in its block above)
    unless ($mysql) {
        my $zoe = $orm->insert(users => {name => 'Zoe', prefs => {name => "Zo\x{eb}"}});
        $zoe->refresh;
        is($zoe->field('prefs'), {name => "Zo\x{eb}"}, "$family: non-ASCII JSON comes back as characters");
        $zoe->delete;
    }

    # DuckDB takes zone names only
    if ($family eq 'DuckDB') {
        my $memory = sub { DBI->connect('dbi:DuckDB:dbname=:memory:', '', '', {RaiseError => 1}) };
        ok(!eval { DBIx::QuickORM->new(connect => $memory, time_zone => '+05:30')->connection; 1 }, "DuckDB: an offset time zone fails");
        ok(DBIx::QuickORM->new(connect => $memory, time_zone => 'America/New_York')->connection, "DuckDB: a zone name works");
    }

    # Failed statements in a transaction
    {
        my $txn = $orm->txn;
        ok(!eval { $orm->insert(users => {name => 'Dup', email => 'ann@example.com'}); 1 }, "$family: a statement fails in a transaction");
        like(dies { $orm->handle('users')->count }, qr/failed, so the transaction can only be rolled back/, "$family: later statements croak");
        $txn->rollback;
    }

    # DuckDB matches quoted names without regard to case
    if ($family eq 'DuckDB') {
        ok(lives { $orm->handle(\'SELECT * FROM "USERS"')->all }, "DuckDB: a quoted name in another case still matches");
    }

    # Text encoding
    is($orm->insert(users => {name => "Zo\x{eb}"})->field('name'), "Zo\x{eb}", "$family: text goes in and comes out as characters");
    is($orm->handle('users')->where({name => "Zo\x{eb}"})->only->field('name'), "Zo\x{eb}", "$family: and reads back so");

    # SQL YOU WRITE, BULK INSERTS
    is($dialect->quote_identifier('users'),                                                                                               $QUOTED{$family},     "$family: identifier quoting");
    is($dialect->bind_limit,                                                                                                              $BIND_LIMIT{$family}, "$family: the bind limit");
    is([map { $_->field('name') } $orm->handle(\('SELECT * FROM ' . $dialect->quote_identifier('users') . ' WHERE name = \'Al\''))->all], ['Al'],               "the quoted name runs");
};

# Enums in schema building, column types, and binary literals: no database needed.
{

    package My::ORM::Feelings;
    use DBIx::QuickORM::DSL qw/:table :schema/;

    table { name 'feelings' };

    schema {
        column 'id'    => sub { db_type 'integer'; primary_key };
        column 'mood'  => sub { enum 'mood'; not_null };
        column 'level' => sub { enum [qw/low high/] };
        column 'token' => sub { type 'UUID' };
    };

    package My::ORM;
    use DBIx::QuickORM::DSL qw/:orm enum/;

    enum mood => [qw/happy sad/];
    orm { tables ['My::ORM::Feelings'] };

    package main;

    # CREATE TYPE "mood" AS ENUM ('happy', 'sad') before the tables,
    # CREATE TYPE "feelings_enum_1" AS ENUM ('low', 'high') just before feelings,
    # then "mood" "mood" NOT NULL and "level" "feelings_enum_1" (DuckDB the same)
    my $pg = My::ORM->build_sql(dialect => 'postgresql', pretty => 1);

    # no type: `mood` ENUM('happy', 'sad') NOT NULL and `level` ENUM('low', 'high')
    my $mysql = My::ORM->build_sql(dialect => 'mysql', pretty => 1);

    # "mood" text NOT NULL and "level" text, with
    # CHECK ("mood" IN ('happy', 'sad')) and CHECK ("level" IN ('low', 'high'))
    my $sqlite = My::ORM->build_sql(dialect => 'sqlite', pretty => 1);

    my $pg_sql = <<'    SQL' =~ s/^    //gmr;
    CREATE TYPE "mood" AS ENUM ('happy', 'sad');

    CREATE TYPE "feelings_enum_1" AS ENUM ('low', 'high');
    CREATE TABLE "feelings" (
        "id"       integer,

        "mood"     "mood"               NOT NULL,
        "level"    "feelings_enum_1",
        "token"    uuid,

        PRIMARY KEY ("id")
    );
    SQL

    my $mysql_sql = <<'    SQL' =~ s/^    //gmr;
    CREATE TABLE `feelings` (
        `id`       integer,

        `mood`     ENUM('happy', 'sad')    NOT NULL,
        `level`    ENUM('low', 'high'),
        `token`    binary(16),

        PRIMARY KEY (`id`)
    );
    SQL

    is($pg,    $pg_sql,    "PostgreSQL: the named enum's type first, the column's own just before its table");
    is($mysql, $mysql_sql, "MySQL: each column holds its enum's values");
    like($sqlite, qr/"mood"\s+text\s+NOT NULL,\n\s+"level"\s+text,.*CHECK \("mood" IN \('happy', 'sad'\)\),\n\s+CHECK \("level" IN \('low', 'high'\)\)/s, "SQLite: text with a check");
    is(scalar(My::ORM->build_sql(dialect => 'duckdb', pretty => 1)), $pg_sql, "DuckDB: the same types as PostgreSQL");

    # COLUMN TYPES
    # `token` uuid
    my $new = My::ORM->build_sql(dialect => 'mariadb');

    # `token` binary(16): MariaDB 10.6 has no uuid type
    my $old = My::ORM->build_sql(dialect => 'mariadb', version => '10.6');

    like($new, qr/`token` uuid/,       "the newest MariaDB has uuid");
    like($old, qr/`token` binary\(16\)/, "MariaDB 10.6 does not");
    is(scalar(My::ORM->build_sql(dialect => 'mariadb', version => '10.6', pretty => 1)), $mysql_sql, "and otherwise writes what MySQL gets");
}

# SCHEMA BUILDING: a binary value cannot be written into SQL on the MySQL family.
like(dies { DBIx::QuickORM::Dialect->for_name($_)->quote_binary(undef, "\x01") }, qr/cannot write a binary value into SQL/, "$_: no binary literal") for qw/mysql mariadb/;
is(DBIx::QuickORM::Dialect->for_name('postgresql')->quote_binary(undef, "\xab\xcd"), q{'\xabcd'::bytea},       "PostgreSQL's binary literal");
is(DBIx::QuickORM::Dialect->for_name('sqlite')->quote_binary(undef, "\xab\xcd"),     q{X'abcd'},             "SQLite's");
is(DBIx::QuickORM::Dialect->for_name('duckdb')->quote_binary(undef, "\xab\xcd"),     q{'\xAB\xCD'::BLOB},  "DuckDB's");

# A view built from a handle with a binary bind: no binary literal on the MySQL family.
{

    package My::Blobs::Items;
    use DBIx::QuickORM::DSL qw/:table :schema/;
    table { name 'items' };
    schema {
        column 'id'   => sub { db_type 'integer'; primary_key };
        column 'data' => {db_type => {postgresql => 'bytea', any => 'blob'}};
    };

    package My::Blobs::Flagged;
    use DBIx::QuickORM::DSL qw/:view :schema/;
    view { name 'flagged' };
    schema { view_sql any => sub { $_[0]->handle('items')->where({data => DBIx::QuickORM::Value::binary("\x01")})->fields(['id']) }, depends => ['items'] };

    package My::Blobs;
    use DBIx::QuickORM::DSL qw/:orm/;
    orm { tables [qw/My::Blobs::Items My::Blobs::Flagged/] };

    package main;

    my %literal = (postgresql => q{'\x01'::bytea}, sqlite => q{X'01'}, duckdb => q{'\x01'::BLOB});
    for my $d (sort keys %literal) {
        my @sql = My::Blobs->build_sql(dialect => $d);
        like($sql[-1], qr/= \Q$literal{$d}\E/, "$d: the view writes the bytes as a literal");
    }
    like(dies { My::Blobs->build_sql(dialect => $_) }, qr/cannot write a binary value into SQL/, "$_: a binary bind in a view croaks") for qw/mysql mariadb/;
}

done_testing;
