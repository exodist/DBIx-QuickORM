# Test origin: AI
use Test2::V0;
use DBI;
use File::Temp qw/tempdir/;

# Verify public deduplication and cache behavior. Each mutating subtest gets a
# separate database so row changes cannot bleed across tests.

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;

my $dir = tempdir(CLEANUP => 1);
my $seq = 0;

sub fresh_db {
    my $file = "$dir/caching_" . ($seq++) . ".sqlite";
    my $dsn  = "dbi:SQLite:dbname=$file";

    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE users (user_id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
    $dbh->do('INSERT INTO users (user_id, name) VALUES (1, ?)', undef, 'bob');
    $dbh->do('INSERT INTO users (user_id, name) VALUES (2, ?)', undef, 'alice');

    # A table with no primary key cannot be deduplicated.
    $dbh->do('CREATE TABLE logs (message TEXT NOT NULL)');
    $dbh->do('INSERT INTO logs (message) VALUES (?)', undef, 'hello');
    $dbh->do('INSERT INTO logs (message) VALUES (?)', undef, 'world');
    $dbh->disconnect;

    return $dsn;
}

sub connect_orm {
    my $dsn = shift // fresh_db();
    return DBIx::QuickORM->quick(credentials => {dsn => $dsn}, @_);
}

subtest default_policy => sub {
    my $con = connect_orm();
    ok($con->dedup, 'deduplication defaults on');
    ok($con->cache, 'caching defaults on');
};

subtest supported_policies => sub {
    for my $case (
        [1, 1, 1, 'dedup and cache reuse one Row identity without a second query'],
        [1, 0, 2, 'dedup without cache reuses one Row identity after a second query'],
        [0, 0, 2, 'no dedup and no cache queries and constructs each time'],
        )
    {
        my ($dedup, $cache, $queries, $name) = @$case;
        my $con = connect_orm(undef, dedup => $dedup, cache => $cache);
        my @sql;
        $con->dbh->sqlite_trace(sub { push @sql => $_[0] });
        my $first  = $con->handle('users')->by_id(1);
        my $second = $con->handle('users')->by_id(1);

        if ($dedup) { ref_is($second->row_identity, $first->row_identity, $name) }
        else        { ref_is_not($second->row_identity, $first->row_identity, $name) }
        is(scalar(grep { m/^SELECT\b/i } @sql), $queries, 'query count follows cache policy');
    }

    my $no_dedup = connect_orm(undef, dedup => 0);
    ok(!$no_dedup->cache, 'disabling dedup defaults cache off');
    like(
        dies { connect_orm(undef, dedup => 0, cache => 1) },
        qr/caching requires deduplication/,
        'cache without dedup is rejected',
    );
};

subtest identity_cell_is_shared => sub {
    my $con = connect_orm();

    my $a = $con->handle('users')->one(user_id => 1);
    my $b = $con->handle('users')->one(user_id => 1);

    ok($a, "fetched a row");
    ref_is(
        $a->row_identity,
        $b->row_identity,
        "fetching the same primary key twice returns facades over the same Row identity",
    );

    my $c = $con->handle('users')->one(user_id => 2);
    ref_is_not($a->row_identity, $c->row_identity, "different primary keys have different Row identities");
};

subtest identity_preserved_across_update => sub {
    my $con = connect_orm();

    my $a = $con->handle('users')->one(user_id => 1);
    $a->update(name => 'bobby');

    my $b = $con->handle('users')->one(user_id => 1);
    ref_is($a->row_identity, $b->row_identity, "row keeps identity after an update");
    is($b->field('name'), 'bobby', "the updated value is visible through shared Row state");
};

subtest cache_entry_moves_on_pk_change => sub {
    my $con = connect_orm();

    my $a = $con->handle('users')->one(user_id => 2);
    ok($a, "fetched row with user_id 2");

    $a->update(user_id => 200);
    is($a->field('user_id'), 200, "primary key changed on the row");

    my $by_new = $con->handle('users')->one(user_id => 200);
    ref_is($a->row_identity, $by_new->row_identity, "cache entry moved to the new primary key");

    my $by_old = $con->handle('users')->one(user_id => 2);
    ok(!$by_old, "no row remains under the old primary key in the database");

    ref_is(
        $con->handle('users')->by_id(200)->row_identity,
        $a->row_identity,
        'new primary key resolves to the retained Row identity',
    );
};

subtest delete_uncaches => sub {
    my $con = connect_orm();

    my $a = $con->handle('users')->one(user_id => 1);
    ok($a, "fetched row");

    $a->delete;
    ok(!$a->is_valid, 'the deleted facade is invalid');
    is($con->handle('users')->by_id(1), undef, 'deleted identity no longer resolves');
};

subtest no_pk_not_cached => sub {
    my $con = connect_orm();

    my @logs = $con->handle('logs')->all;
    is(scalar(@logs), 2, "fetched the pk-less rows");

    my @again = $con->handle('logs')->all;
    is(scalar(@again), 2, "fetched again");

    my $same = grep {
        my $l = $_;
        grep { $l == $_ } @again
    } @logs;
    is($same, 0, "pk-less rows are never returned as the same facade");

    ok($_->_detached, 'primary-key-less results are detached') for @logs, @again;
};

subtest per_connection_caches_are_independent => sub {
    my $dsn  = fresh_db();
    my $con1 = connect_orm($dsn);
    my $con2 = connect_orm($dsn);

    ref_is_not($con1, $con2, "two quick connections are distinct objects");

    my $r1 = $con1->handle('users')->one(user_id => 1);
    my $r2 = $con2->handle('users')->one(user_id => 1);

    ok($r1 && $r2, "both connections fetched the row");
    ref_is_not($r1, $r2, "each connection has its own cache, so its own row object");
};

done_testing;
