# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

# The dialect derives direct write effects during introspection. Generated
# columns both fill on insert and make their Table mutating; identity and
# server-default columns only fill on insert.

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/vol.sqlite";
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do(<<'    SQL');
        CREATE TABLE widgets (
            id         INTEGER PRIMARY KEY AUTOINCREMENT,
            name       TEXT NOT NULL,
            status     TEXT NOT NULL DEFAULT 'new',
            full_label TEXT GENERATED ALWAYS AS (name || ':' || status) VIRTUAL
        )
    SQL
    $dbh->disconnect;
}

my $con   = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $table = $con->schema->table('widgets');

ok($table->mutates_on_write,                      'the generated column makes the Table mutating');
ok($table->column('id')->fills_on_insert,         'AUTOINCREMENT identity fills on insert');
ok($table->column('full_label')->fills_on_insert, 'the generated column fills on insert');
ok($table->column('status')->fills_on_insert,     'the server-default column fills on insert');
ok(!$table->column('name')->fills_on_insert,      'a plain NOT NULL column does not fill on insert');

# The MySQL 'NULL'-string quirk: a nullable column with no default must not be
# mistaken for having one. SQLite reports SQL NULL here, but assert the shape
# directly against the helper so the intent is explicit and engine-independent.
require DBIx::QuickORM::Dialect;
my $dia = $con->dialect;
ok(!$dia->_has_real_default(undef),  "undef default is not a real default");
ok(!$dia->_has_real_default('NULL'), "a bare 'NULL' string default is not a real default (MySQL quirk)");
ok($dia->_has_real_default(q{'x'}),  "a quoted literal default is a real default");
ok($dia->_has_real_default('5'),     "a numeric default is a real default");

done_testing;
