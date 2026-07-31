# Test origin: AI
use Test2::V0 '!meta', '!pass';
use lib 't/lib';
use DBIx::QuickORM::Test::SQLite;

use DBIx::QuickORM;
use DBIx::QuickORM::SQLBuilder::LiteralSQL;

my $dsn = make_sqlite_db(
    'sql-builder' => sub {
        my ($dbh) = @_;
        $dbh->do('CREATE TABLE events (id INTEGER PRIMARY KEY, status TEXT NOT NULL, payload TEXT)');
        $dbh->do(q{INSERT INTO events (id, status, payload) VALUES (1, 'open', 'a'), (2, 'closed', 'b')});
    }
);

my $con = DBIx::QuickORM->quick(credentials => {dsn => $dsn});

# Acceptance contract: DBIx::QuickORM::Manual::SQLBuilder / SELECTING A BUILDER and SHIPPED BUILDERS / LiteralSQL
my $literal = DBIx::QuickORM::SQLBuilder::LiteralSQL->new;
my $row     = $con->handle('events')->sql_builder($literal)->where(['status = ?', 'closed'])->one;
is($row->field('id'), 2, 'LiteralSQL accepts a trusted fragment with compact binds');
ref_is($row->connection->default_sql_builder, $con->default_sql_builder, 'per-Handle selection does not replace the connection default');

# Acceptance contract: DBIx::QuickORM::Manual::SQLBuilder / STRUCTURED WRITE EXPRESSIONS
my $owned = $con->handle('events')->sql_builder('LiteralSQL')->sql_builder;
my $expr  = $owned->literal(sql => q{upper(?)}, binds => ['mixed']);
$con->handle('events')->sql_builder($owned)->where(['id = ?', 1])->update({payload => $expr});
is($con->by_id(events => 1)->refresh->field('payload'), 'MIXED', 'a builder-owned structured expression executes in an update');

ok($owned->qorm_supports('select'), 'the selected producer advertises its supported operation');

done_testing;
