# Test origin: AI
use Test2::V0;

use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/join-source-guard.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT)');
$dbh->do('CREATE TABLE posts (id INTEGER PRIMARY KEY, user_id INTEGER REFERENCES users(id), title TEXT)');
$dbh->do(q{INSERT INTO users VALUES (1, 'one')});
$dbh->do(q{INSERT INTO posts VALUES (10, 1, 'first')});
$dbh->disconnect;

my $con  = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $join = $con->handle('users')->left_join('posts');
my $lit  = $con->source(\"SELECT * FROM users");

subtest join_rejects_non_table_sources => sub {
    like(
        dies { my $x = $con->handle($lit)->join('whatever') },
        qr/joins require table sources/,
        'join() on a literal-source handle croaks early',
    );

    like(
        dies { my $x = $con->handle('users')->cross_join(table => $lit) },
        qr/must be a table source/,
        'cross_join() with a literal-source table croaks early',
    );
};

ok(!$join->source->is_writable, 'a Join source declares itself non-writable');

for my $case (
    [insert => sub { $join->insert({'a.id' => 2}) }],
    [delete => sub { $join->where({'a.id' => 1})->delete }],
    [update => sub { $join->where({'a.id' => 1})->update({'a.name' => 'changed'}) }],
    [cas    => sub { $join->where({'a.id' => 1})->cas({}, {}) }],
    )
{
    my ($operation, $code) = @$case;
    like(
        dies { $code->() },
        qr/Cannot use \Q$operation\E\(\) through a non-writable source/,
        "$operation rejects a Join source before SQL construction",
    );
}

is($con->handle('users')->by_id(1)->field('name'), 'one', 'rejected Join writes leave component rows unchanged');

done_testing;
