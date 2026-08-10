# Test origin: AI
use Test2::V0 '!meta', '!pass';
use lib 't/lib';
use DBIx::QuickORM::Test::SQLite;

use DBIx::QuickORM;

my $dsn = make_sqlite_db(
    schema => sub {
        my ($dbh) = @_;
        $dbh->do('CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
        $dbh->do('CREATE TABLE audit_log (id INTEGER PRIMARY KEY, message TEXT NOT NULL)');
        $dbh->do('CREATE TABLE safe_settings (name TEXT PRIMARY KEY, value TEXT NOT NULL)');
        $dbh->do(q{INSERT INTO users (id, name) VALUES (1, 'Ada')});
        $dbh->do(q{INSERT INTO audit_log (id, message) VALUES (1, 'created')});
    }
);

# Acceptance contract: DBIx::QuickORM::Manual::Schema / AUTOMAGIC SCHEMA and RESTRICT INITIAL INTROSPECTION
my $con = DBIx::QuickORM->quick(credentials => {dsn => $dsn}, only_tables => ['users']);
is($con->one(users => {id => 1})->field('name'), 'Ada', 'the selected table is introspected and queryable');
like(
    dies { $con->handle('audit_log') },
    qr/known but is not loaded|not.*found|unknown|does not exist/i,
    'an unselected relation is initially unavailable',
);

$con->load_tables('audit_log');
is($con->one(audit_log => {id => 1})->field('message'), 'created', 'load_tables adds exact connection-local metadata');
$con->load_tables('safe_settings');

my $empty = DBIx::QuickORM->quick(credentials => {dsn => $dsn}, only_tables => []);
like(
    dies { $empty->handle('users') },
    qr/known but is not loaded|not.*found|unknown|does not exist/i,
    'an empty selector begins with no loaded tables',
);
$empty->load_all;
is($empty->count('users'), 1, 'load_all adds every remaining initial relation');

# Acceptance contract: DBIx::QuickORM::Manual::Schema / DATABASE WRITE EFFECTS
ok($con->schema->table('users')->column('id')->fills_on_insert, 'an INTEGER identity is recognized as database-filled');
ok(!$con->schema->table('users')->mutates_on_write,             'insert-only identity generation does not make the Table mutating');

done_testing;
