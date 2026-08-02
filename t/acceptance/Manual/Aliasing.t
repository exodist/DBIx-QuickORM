# Test origin: AI
use Test2::V0 '!meta', '!pass';
use lib 't/lib';
use DBIx::QuickORM::Test::SQLite;

use DBIx::QuickORM;

my $dsn = make_sqlite_db(
    aliasing => sub {
        my ($dbh) = @_;
        $dbh->do('CREATE TABLE populace (id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
    }
);

db manual_alias_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { sqlite_dbh($dsn) };
};

orm manual_alias_orm => sub {
    db 'manual_alias_db';
    schema manual_alias_schema => sub {
        table people => sub {
            db_name 'populace';
            primary_key 'people_id';
            column people_id => sub { db_name 'id';   affinity 'numeric' };
            column fullname  => sub { db_name 'name'; affinity 'string' };
        };
    };
};

my $con = orm('manual_alias_orm')->connect;

# Acceptance contract: DBIx::QuickORM::Manual::Aliasing / WHAT CAN BE ALIASED / TABLES and COLUMNS
my $row = $con->handle('people')->insert({fullname => 'Bob'});
ok($row->field('people_id'), 'the ORM-facing primary-key name is populated');
is($row->field('fullname'), 'Bob', 'the ORM-facing column name reads the inserted value');

my $physical = $con->dbh->selectrow_hashref('SELECT id, name FROM populace');
is($physical->{name}, 'Bob', 'generated SQL wrote the physical table and column names');

# Acceptance contract: DBIx::QuickORM::Manual::Aliasing / HOW IT BEHAVES
my $bob = $con->handle('people')->one({fullname => 'Bob'});
is($bob->fields, {fullname => 'Bob', people_id => $row->field('people_id')}, 'fetched row keys remain ORM names');

done_testing;
